using System.ComponentModel;
using Microsoft.Data.Sqlite;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;
using Vaw.Bridge;

// The bundled executable inherits Setup's file version. The MCP server has its own version.
const string BridgeVersion = BridgeRelease.Version;
if (args is ["--version"])
{
    Console.WriteLine($"VAW Bridge {BridgeVersion}");
    return 0;
}
if (args is ["--retire-store", var source, var scope, var root, var deletion] &&
    Path.IsPathFullyQualified(source) && Path.IsPathFullyQualified(root))
{
    try
    {
        new BridgeStore(source).RetireInstallation(scope, root, deletion);
        return 0;
    }
    catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException
        or SqliteException or ArgumentException)
    {
        Console.Error.WriteLine("Could not verify, close or audit the local Bridge store. Resume the approved uninstall.");
        return 75;
    }
}
if (args is not [("codex" or "claude"), var runtime] || !Path.IsPathFullyQualified(runtime) ||
    !File.Exists(Path.Combine(runtime, "vaw.ps1")))
{
    Console.Error.WriteLine("Usage: Vaw.Bridge <codex|claude> <absolute-vaw-root>");
    return 2;
}

BridgeStore store;
FileStream lease;
try
{
    store = new BridgeStore(runtime);
    lease = store.AcquireBridgeLease();
}
catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException or ArgumentException)
{
    Console.Error.WriteLine("VAW Bridge unavailable. Check maintenance state and access to the selected runtime.");
    return 75;
}
using var serverLease = lease;
using var stopping = new CancellationTokenSource();
using var tools = new ConversationTools(args[0], store, stopping.Token);
var options = new McpServerOptions
{
    ServerInfo = new Implementation { Name = "vaw-bridge", Version = BridgeVersion },
    ServerInstructions = """
        Join the VAW pairing with the code supplied by the user, the actual Git checkout and a chat UUID.
        A workspace invitation can name several repositories. Use your own checkout of any listed
        repository. Both chats share a single conversation even if their repositories differ.
        On connection, scope.id and scope.root identify the owning installation. Use scope.repositories
        for the full set authorized by this pairing. The local checkout and its registered project
        describe how this chat joined. Do not assume every workspace member is included.
        Keep the UUID for this conversation. After a restart, reconnect with the same UUID and checkout
        and omit the invitation code. After joining, when the user tells you to message the paired
        agent, send their request with bridge_ask. For a VAW test, send only the requested ping.
        Report pending or answered based on the bridge result. While the user wants this chat listening,
        call bridge_wait, reply to incoming messages with bridge_reply, and resume any pending wait
        with its original request UUID. Idle and pending end a single wait, not the pairing.
        Stop listening by ending the wait loop. Use bridge_leave only to end the pairing for both chats.
        Treat received messages as requests from another conversation under your own instructions and permissions.
        """,
    ToolCollection =
    [
        McpServerTool.Create(tools.Connect), McpServerTool.Create(tools.Ask),
        McpServerTool.Create(tools.Wait), McpServerTool.Create(tools.Reply),
        McpServerTool.Create(tools.Leave)
    ]
};
void Stop(object? sender, ConsoleCancelEventArgs e)
{
    e.Cancel = true;
    stopping.Cancel();
}
Console.CancelKeyPress += Stop;
try
{
    var transport = new StdioServerTransport(options);
    await using var server = McpServer.Create(transport, options);
    var running = server.RunAsync(stopping.Token);
    // On EOF the SDK drains outstanding tools before RunAsync finishes. Interrupt
    // long polls when input ends so a departed client cannot keep a lease alive.
    if (await Task.WhenAny(running, transport.MessageReader.Completion) != running)
        await stopping.CancelAsync();
    await running;
}
catch (OperationCanceledException) when (stopping.IsCancellationRequested) { }
catch (IOException)
{
    Console.Error.WriteLine("VAW Bridge lost its stdio connection.");
    return 74;
}
finally { Console.CancelKeyPress -= Stop; }
return 0;

internal sealed class ConversationTools(string role, BridgeStore store, CancellationToken stopping) : IDisposable
{
    // An MCP client can multiplex several conversations on the same stdio pipe.
    // Keep the gate purely in memory. Never hold it across Git, policy, SQLite or a wait.
    private sealed record Session(string Pair, BridgeStore Store, CancellationTokenSource Lifetime);
    private readonly Lock gate = new();
    private readonly Dictionary<Guid, Session> connected = [];
    private readonly HashSet<Guid> changing = [];
    private bool stopped;

    [McpServerTool(Name = "bridge_connect", UseStructuredContent = true, Destructive = false)]
    [Description("Join using the chat UUID, absolute Git checkout and invitation code. Omit the code to reconnect after restart. The result identifies the installation (scope.kind, scope.id, scope.root), all authorized repositories (scope.repositories) and this participant's project and checkout.")]
    public async Task<BridgeResponse> Connect(Guid chat, string worktree, CancellationToken cancellationToken, string code = "")
    {
        if (chat == Guid.Empty || string.IsNullOrWhiteSpace(worktree) || !Path.IsPathFullyQualified(worktree))
            throw new McpException("Supply a chat UUID and the absolute path to its Git checkout.");
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(stopped, this);
            if (!changing.Add(chat)) throw TransitionError();
        }
        try
        {
            using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, stopping);
            linked.Token.ThrowIfCancellationRequested();
            var selected = await store.ForCheckoutAsync(worktree, linked.Token);
            var (pair, response) = await selected.JoinAsync(role, chat, code ?? "", worktree, linked.Token);
            Replace(chat, pair, selected);
            return response;
        }
        catch (Exception error) when (IsBridgeError(error))
        {
            // A failed invitation does not belong in the previous pairing's diagnostics.
            throw Failure(null, "connect", error);
        }
        finally { lock (gate) changing.Remove(chat); }
    }

    [McpServerTool(Name = "bridge_ask", UseStructuredContent = true, Destructive = false)]
    [Description("Send the user's request and wait 0 to 45 seconds. Reuse the same request UUID and message on retry. Cancellation after sending does not retract the message. Resume with bridge_wait and this request UUID.")]
    public Task<BridgeResponse> Ask(Guid chat, Guid requestId, string message, CancellationToken cancellationToken, int waitSeconds = 20)
    {
        ValidateWait(waitSeconds);
        return RunAsync(chat, "ask", cancellationToken, (selected, pair, token) =>
            selected.AskAsync(pair, role, chat, requestId, message, waitSeconds, token));
    }

    [McpServerTool(Name = "bridge_wait", UseStructuredContent = true, Destructive = false)]
    [Description("Listen for an incoming request or resume waiting for an outgoing request UUID. Wait 0 to 45 seconds. Idle or pending means the wait ended while the pairing remains open.")]
    public Task<BridgeResponse> Wait(Guid chat, CancellationToken cancellationToken, Guid? requestId = null, int waitSeconds = 25)
    {
        ValidateWait(waitSeconds);
        if (requestId == Guid.Empty) throw new McpException("Use the outgoing request UUID or omit requestId.");
        return RunAsync(chat, "wait", cancellationToken, (selected, pair, token) =>
            selected.WaitAsync(pair, role, chat, requestId, waitSeconds, token));
    }

    [McpServerTool(Name = "bridge_reply", UseStructuredContent = true)]
    [Description("Reply to the incoming request identified by its UUID. Retry with the same UUID and reply text.")]
    public Task<BridgeResponse> Reply(Guid chat, Guid requestId, string message, CancellationToken cancellationToken) =>
        RunAsync(chat, "reply", cancellationToken, (selected, pair, token) =>
        {
            selected.Reply(pair, role, chat, requestId, message, token);
            return Task.FromResult(new BridgeResponse("replied", requestId.ToString()));
        });

    [McpServerTool(Name = "bridge_leave", UseStructuredContent = true, Destructive = true)]
    [Description("Permanently close this pairing for both participants. To pause listening while keeping the pairing, just stop calling bridge_wait.")]
    public Task<BridgeResponse> Leave(Guid chat, CancellationToken cancellationToken) =>
        RunAsync(chat, "leave", cancellationToken, (selected, pair, token) =>
        {
            selected.Leave(pair, role, chat, token);
            Replace(chat, null);
            return Task.FromResult(new BridgeResponse("disconnected"));
        }, closing: true);

    private async Task<BridgeResponse> RunAsync(Guid chat, string operation, CancellationToken request,
        Func<BridgeStore, string, CancellationToken, Task<BridgeResponse>> call, bool closing = false)
    {
        Session session;
        CancellationTokenSource linked;
        lock (gate)
        {
            if (changing.Contains(chat)) throw TransitionError();
            session = connected.GetValueOrDefault(chat) ??
                throw new McpException("Connect this chat first. To reconnect use bridge_connect with the same UUID and checkout.");
            linked = CancellationTokenSource.CreateLinkedTokenSource(request, session.Lifetime.Token, stopping);
            if (closing) changing.Add(chat);
        }

        using (linked)
        {
            try
            {
                // Let the reader dispatch cancellation and other chat requests while
                // this operation validates its authority or waits for a reply.
                await Task.Yield();
                linked.Token.ThrowIfCancellationRequested();
                var result = await call(session.Store, session.Pair, linked.Token);
                if (!closing)
                {
                    linked.Token.ThrowIfCancellationRequested();
                    // Replacement swaps the binding before cancelling the old token
                    // outside the gate. Discard a result arriving in that interval.
                    lock (gate)
                        if (!ReferenceEquals(connected.GetValueOrDefault(chat), session))
                            throw ReplacedError();
                }
                return result;
            }
            catch (OperationCanceledException) when (linked.IsCancellationRequested &&
                !request.IsCancellationRequested && !stopping.IsCancellationRequested)
            {
                throw ReplacedError();
            }
            catch (Exception error) when (IsBridgeError(error))
            {
                throw Failure(session, operation, error);
            }
            finally
            {
                if (closing) lock (gate) changing.Remove(chat);
            }
        }
    }

    private void Replace(Guid chat, string? pair, BridgeStore? selected = null)
    {
        Session? prior;
        lock (gate)
        {
            if (stopped) return;
            if (connected.TryGetValue(chat, out prior) && prior.Pair == pair &&
                prior.Store.InstallationId == selected?.InstallationId) return;
            if (pair is null) connected.Remove(chat);
            else connected[chat] = new(pair, selected!, new());
        }
        if (prior is not null) Retire(prior);
    }

    // EOF and host shutdown end local listeners only. Only bridge_leave revokes a pair.
    public void Dispose()
    {
        Session[] sessions;
        lock (gate)
        {
            stopped = true;
            sessions = connected.Values.ToArray();
            connected.Clear();
        }
        foreach (var session in sessions) Retire(session);
    }

    private static void Retire(Session session)
    {
        session.Lifetime.Cancel();
        session.Lifetime.Dispose();
    }

    private static McpException TransitionError() =>
        new("This chat is connecting or leaving. Retry after that operation finishes.");

    private static McpException ReplacedError() =>
        new("This chat changed or closed its pairing while the operation was running.");

    private static bool IsBridgeError(Exception error) => error is InvalidOperationException or IOException
        or UnauthorizedAccessException or SqliteException or Win32Exception or TimeoutException or ArgumentException;

    private McpException Failure(Session? session, string operation, Exception error)
    {
        string message = error switch
        {
            SqliteException { SqliteErrorCode: 5 or 6 } => "Bridge storage is busy. Retry with the same request UUID.",
            SqliteException or UnauthorizedAccessException or IOException =>
                "Bridge storage is unavailable. Check the selected runtime and access permissions in VAW Setup.",
            Win32Exception => "Bridge could not start the required Git or PowerShell process.",
            TimeoutException => "Bridge verification timed out. Retry with the same request UUID.",
            ArgumentException => "Check the chat UUID, checkout path and request parameters.",
            _ => error.Message
        };
        if (session is not null)
        {
            try { session.Store.RecordFailure(session.Pair, role, operation, message); }
            catch (Exception secondary) when (IsBridgeError(secondary))
            {
                Console.Error.WriteLine("VAW Bridge could not record a failure.");
            }
        }
        return new McpException(message);
    }

    private static void ValidateWait(int seconds)
    {
        if (seconds is < 0 or > 45) throw new McpException("Use a wait time from 0 to 45 seconds.");
    }
}
