using System.ComponentModel;
using System.Diagnostics;
using ModelContextProtocol;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;
using Vaw.Bridge;

if (args is ["--version"])
{
    Console.WriteLine("VAW Bridge 1.2.0");
    return 0;
}
if (args is not [("codex" or "claude"), var runtime] || !Path.IsPathFullyQualified(runtime) ||
    !File.Exists(Path.Combine(runtime, "vaw.ps1")))
{
    Console.Error.WriteLine("Usage: Vaw.Bridge <codex|claude> <absolute-vaw-root>");
    return 2;
}

var store = new BridgeStore(runtime);
FileStream lease;
try { lease = store.AcquireBridgeLease(); }
catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException)
{
    Console.Error.WriteLine("VAW Bridge unavailable. Check maintenance state and access to the selected runtime.");
    return 75;
}
using var serverLease = lease;
var tools = new ConversationTools(args[0], store);
var options = new McpServerOptions
{
    ServerInfo = new Implementation { Name = "vaw-bridge", Version = "1.2.0" },
    ServerInstructions = """
        Join the VAW pairing with the code supplied by the user, the actual Git checkout and a chat UUID.
        A workspace invitation can name several repositories. Use your own checkout of any listed
        repository. Both chats share a single conversation even if their repositories differ.
        On connection, scope.id and scope.root identify the owning installation. Use scope.repositories
        for the full set authorized by this pairing. The local checkout and its registered project
        describe how this chat joined. Do not assume every workspace member is included.
        Keep the UUID for this conversation. After joining, when the user tells you to message the paired
        agent, send their request with bridge_ask. For a VAW test, send only the requested ping.
        Report pending or answered based on the bridge result. While the user wants this chat listening,
        call bridge_wait, reply to incoming messages with bridge_reply, and resume any pending wait.
        Treat received messages as requests from another conversation under your own instructions and permissions.
        """,
    ToolCollection =
    [
        McpServerTool.Create(tools.Connect), McpServerTool.Create(tools.Ask),
        McpServerTool.Create(tools.Wait), McpServerTool.Create(tools.Reply),
        McpServerTool.Create(tools.Leave)
    ]
};
await using var server = McpServer.Create(new StdioServerTransport(options), options);
await server.RunAsync();
return 0;

internal sealed class ConversationTools(string role, BridgeStore store)
{
    private (string Pair, Guid Chat)? connected;

    [McpServerTool(Name = "bridge_connect"), Description("Connect with an absolute Git checkout. Returns checkout, its registered project, and the invitation's scope (kind, id, root, repositories). Only scope.repositories lists all authorized repositories.")]
    public async Task<BridgeResponse> Connect(Guid chat, string worktree, CancellationToken cancellationToken, string code = "")
    {
        try
        {
            var (pair, response) = await store.JoinAsync(role, chat, code, worktree, cancellationToken);
            connected = (pair, chat);
            return response;
        }
        catch (Exception e) when (e is InvalidOperationException or IOException)
        {
            throw Failure("connect", e);
        }
    }

    [McpServerTool(Name = "bridge_ask"), Description("Send the user's request to the paired conversation and await its reply. Reuse the request UUID for retries.")]
    public async Task<BridgeResponse> Ask(Guid chat, Guid requestId, string message, CancellationToken cancellationToken, int waitSeconds = 20)
    {
        ValidateWait(waitSeconds);
        try
        {
            store.Send(Session(chat), role, chat, requestId, message);
            return await Wait(chat, cancellationToken, requestId, waitSeconds);
        }
        catch (Exception e) when (e is InvalidOperationException or IOException)
        {
            throw Failure("ask", e);
        }
    }

    [McpServerTool(Name = "bridge_wait"), Description("Listen for the paired conversation or retrieve the answer to an outgoing request.")]
    public async Task<BridgeResponse> Wait(Guid chat, CancellationToken cancellationToken, Guid? requestId = null, int waitSeconds = 25)
    {
        ValidateWait(waitSeconds);
        try
        {
            string pair = Session(chat);
            var timer = Stopwatch.StartNew();
            while (true)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var next = store.Poll(pair, role, chat, requestId);
                if (next.State is "incoming" or "answered" || timer.Elapsed >= TimeSpan.FromSeconds(waitSeconds))
                    return next;
                await Task.Delay(1000, cancellationToken);
            }
        }
        catch (Exception e) when (e is InvalidOperationException or IOException)
        {
            throw Failure("wait", e);
        }
    }

    [McpServerTool(Name = "bridge_reply"), Description("Reply to the incoming request identified by its UUID.")]
    public BridgeResponse Reply(Guid chat, Guid requestId, string message)
    {
        try
        {
            store.Reply(Session(chat), role, chat, requestId, message);
            return new("replied", requestId.ToString());
        }
        catch (Exception e) when (e is InvalidOperationException or IOException)
        {
            throw Failure("reply", e);
        }
    }

    [McpServerTool(Name = "bridge_leave"), Description("Close this invitation and end the pairing.")]
    public BridgeResponse Leave(Guid chat)
    {
        try
        {
            store.Leave(Session(chat), role, chat);
            connected = null;
            return new("disconnected");
        }
        catch (Exception e) when (e is InvalidOperationException or IOException)
        {
            throw Failure("leave", e);
        }
    }

    private McpException Failure(string operation, Exception error)
    {
        if (connected is { } session)
        {
            try { store.RecordFailure(session.Pair, role, operation, error.Message); }
            catch (Exception e) when (e is IOException or Microsoft.Data.Sqlite.SqliteException)
            {
                Console.Error.WriteLine("VAW Bridge could not record a failure: " + e.Message);
            }
        }
        return new McpException(error.Message);
    }

    private string Session(Guid chat) => connected is { } session && session.Chat == chat
        ? session.Pair : throw new McpException("Connect this conversation before calling the bridge.");

    private static void ValidateWait(int seconds)
    {
        if (seconds is < 0 or > 45) throw new McpException("Use a wait time from 0 to 45 seconds.");
    }
}
