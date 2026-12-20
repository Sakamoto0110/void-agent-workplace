using System.Collections.Concurrent;
using System.IO;
using System.Text.Json.Nodes;

namespace Vaw.Setup;

internal static class CodexPairedChat
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;
    private sealed record PendingThread(string Executable, string Directory, CancellationToken Lifetime);
    private static readonly ConcurrentDictionary<Guid, PendingThread> Pending = new();

    // Release in the launcher's finally block. A completed launch must never
    // remain eligible for cleanup, even when its cancellation token fires later.
    internal static void Release(Guid thread) => Pending.TryRemove(thread, out _);

    internal static async Task<bool> DeleteCanceledAsync(string codexExe, string cwd, Guid thread)
    {
        // Only the start receipt produced by this process can authorize a single
        // cleanup. Never resolve a name, a recent chat or a saved pairing.
        if (!Pending.TryGetValue(thread, out var attempt) || !attempt.Lifetime.IsCancellationRequested ||
            !Paths.Equals(attempt.Executable, codexExe) || !Paths.Equals(attempt.Directory, Absolute(cwd)) ||
            !Pending.TryRemove(new KeyValuePair<Guid, PendingThread>(thread, attempt))) return false;
        try
        {
            var result = await VawClient.RunAsync(attempt.Executable, ["delete", "--force", thread.ToString("D")],
                attempt.Directory, timeout: TimeSpan.FromSeconds(10));
            return result.ExitCode == 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException or
            System.ComponentModel.Win32Exception or TimeoutException or ArgumentException or NotSupportedException)
        {
            return false;
        }
    }

    private static string? Absolute(string? path)
    {
        if (string.IsNullOrWhiteSpace(path) || !Path.IsPathFullyQualified(path)) return null;
        try { return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path)); }
        catch (Exception e) when (e is ArgumentException or IOException or NotSupportedException) { return null; }
    }

    private static bool SameRoots(JsonNode? roots, HashSet<string> expected)
    {
        if (roots is not JsonArray array || array.Count != expected.Count) return false;
        var remaining = new HashSet<string>(expected, Paths);
        foreach (var item in array)
            if (item is not JsonValue value || !value.TryGetValue<string>(out var path) ||
                Absolute(path) is not { } full || !remaining.Remove(full))
                return false;
        return true;
    }

    // A desktop project groups the chat. It never defines the runtime roots.
    // Check the entire inventory before trusting a unique path match. Missing
    // or ambiguous inventory leaves the chat ungrouped.
    private static async Task<string?> ProjectAsync(Func<int, string, object, Task<JsonObject>> request,
        HashSet<string> selected, string? fullWorkspaceRoot, bool startAtWorkspace)
    {
        var exact = new List<string>();
        var grouped = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var cursors = new HashSet<string>(StringComparer.Ordinal);
        string? cursor = null;
        int page = 10;
        do
        {
            var result = await request(page++, "project/list", new { limit = 100, cursor });
            if (result["data"] is not JsonArray projects || !result.ContainsKey("nextCursor")) return null;
            foreach (var project in projects)
            {
                string id = project.Str("id");
                if (string.IsNullOrWhiteSpace(id) || !seen.Add(id) || project?["roots"] is not JsonArray roots)
                    return null;
                var paths = new HashSet<string>(Paths);
                foreach (var entry in roots)
                    if (Absolute(entry.Str("path")) is not { } path || !paths.Add(path)) return null;
                if (paths.SetEquals(selected)) exact.Add(id);
                else if (fullWorkspaceRoot != null && paths.Count == 1 && paths.Contains(fullWorkspaceRoot))
                    grouped.Add(id);
            }
            if (result["nextCursor"] == null) break;
            cursor = result.Str("nextCursor");
            if (cursor.Length == 0 || !cursors.Add(cursor)) return null;
        }
        while (true);
        var preferred = startAtWorkspace ? grouped : exact;
        var fallback = startAtWorkspace ? exact : grouped;
        return preferred.Count switch
        {
            1 => preferred[0],
            0 when fallback.Count == 1 => fallback[0],
            _ => null
        };
    }

    internal static async Task<Guid> CreateAsync(string executable, string root, string[] roots,
        string? fullWorkspaceRoot, string title, string code, CancellationToken token, string? workspaceStart = null,
        Action<Guid>? created = null)
    {
        if (string.IsNullOrWhiteSpace(code) || string.IsNullOrWhiteSpace(title) || title.Any(char.IsControl) ||
            Absolute(root) is not { } checkout || roots is not { Length: > 0 })
            throw new InvalidOperationException("Invalid Codex pairing request.");
        var runtimeRoots = roots.Select(path => Absolute(path) ??
            throw new InvalidOperationException("Use absolute Codex workspace roots.")).ToArray();
        var selected = new HashSet<string>(runtimeRoots, Paths);
        if (selected.Count != runtimeRoots.Length || !selected.Contains(checkout))
            throw new InvalidOperationException("Select the Codex checkout and each workspace member exactly once.");

        // Codex can start at the workspace folder while the Bridge joins through
        // a selected Git checkout. Keep the folder out of the runtime root set.
        string cwd = checkout;
        string? workspace = Absolute(fullWorkspaceRoot);
        if (workspaceStart != null)
        {
            if (workspace == null || !Paths.Equals(workspace, Absolute(workspaceStart)) || selected.Contains(workspace))
                throw new InvalidOperationException("Start at the registered workspace folder only with its full member selection.");
            cwd = workspace;
        }

        string stage = "initialize the app server";
        try
        {
            token.ThrowIfCancellationRequested();
            // Keep restrictions local to this process. A turn/start sandbox override
            // applies to subsequent turns too. Use the existing user registration.
            await using var session = new ChatProcess(executable, cwd, ["app-server", "--listen", "stdio://",
                "-c", "sandbox_mode=\"read-only\"", "-c", "web_search=\"disabled\"",
                "-c", "mcp_servers.vaw_bridge.enabled_tools=[\"bridge_connect\"]"], token);
            string threadId = "";
            string turnId = "";
            JsonObject? arguments = null;
            bool callStarted = false, connecting = false, approved = false;
            JsonObject? completed = null;
            JsonValue? pendingApproval = null;

            void ObserveTurn(JsonObject turn)
            {
                var id = turn.Str("id");
                if (!Guid.TryParseExact(id, "D", out var parsed) || parsed == Guid.Empty ||
                    (turnId.Length != 0 && turnId != id) || turn["error"] != null ||
                    turn.Str("status") is not ("inProgress" or "completed"))
                    throw new InvalidDataException();
                turnId = id;
                if (turn.Str("status") == "completed") completed = turn;
            }

            async Task ApproveAsync(JsonValue request)
            {
                if (!connecting || approved || completed != null) throw new InvalidDataException();
                approved = true;
                await session.SendAsync(new { jsonrpc = "2.0", id = request,
                    result = new { action = "accept", content = new { }, _meta = (object?)null } }, token);
            }

            // A click on Create authorizes exactly one bridge_connect with the
            // generated arguments. Never persist a decision or answer other forms.
            async Task<JsonObject?> ReceiveAsync(int expected, bool projectList = false)
            {
                var frame = await session.ReceiveAsync(token);
                string method = frame.Str("method");
                var data = frame["params"] as JsonObject;
                if (method == "mcpServer/elicitation/request")
                {
                    if (!connecting || approved || pendingApproval != null || completed != null || frame["id"] is not JsonValue request ||
                        data == null || data.Str("threadId") != threadId || data.Str("turnId") != turnId ||
                        data.Str("mode") != "form" || data.Str("serverName") != "vaw_bridge" ||
                        data["requestedSchema"]?["properties"] is not JsonObject { Count: 0 } ||
                        data["_meta"] is not JsonObject meta || meta.Str("codex_approval_kind") != "mcp_tool_call" ||
                        meta.Str("tool_name") != "bridge_connect" || !JsonNode.DeepEquals(arguments, meta["tool_params"]))
                        throw new InvalidDataException();
                    // Do not accept an early form on a notification alone. First
                    // match the turn ID against the actual turn/start response.
                    if (expected == 3) pendingApproval = request;
                    else if (expected == 0) await ApproveAsync(request);
                    else throw new InvalidDataException();
                    return null;
                }
                if (frame["id"] is not null)
                {
                    if (expected == 0 || method.Length != 0 || frame["id"]!.GetValue<int>() != expected)
                        throw new InvalidDataException();
                    if (projectList && frame["error"] is JsonObject && frame["result"] == null)
                        return new JsonObject();
                    if (frame["error"] != null || frame["result"] is not JsonObject result)
                        throw new InvalidDataException();
                    return result;
                }
                if (method.Length == 0) throw new InvalidDataException();
                if (data is null || data.Str("threadId") != threadId) return null;
                switch (method)
                {
                    // A quick turn can announce its ID before the RPC reply, or
                    // finish in the reply without a second completion notice.
                    case "turn/started" when arguments != null:
                        ObserveTurn(data["turn"] as JsonObject ?? throw new InvalidDataException());
                        break;
                    case "turn/completed":
                        if (arguments == null || data["turn"].Str("status") != "completed")
                            throw new InvalidDataException();
                        ObserveTurn(data["turn"]!.AsObject());
                        break;
                    case "error" when !data.Flag("willRetry"):
                    case "thread/closed":
                        throw new InvalidDataException();
                    case "item/started" when data["item"] is JsonObject item:
                        if (item.Str("type") is "commandExecution" or "fileChange" or "webSearch" or "collabAgentToolCall")
                            throw new InvalidDataException();
                        if (item.Str("type") == "mcpToolCall")
                        {
                            if (callStarted || completed != null || turnId.Length == 0 || data.Str("turnId") != turnId ||
                                item.Str("server") != "vaw_bridge" || item.Str("tool") != "bridge_connect" ||
                                !JsonNode.DeepEquals(arguments, item["arguments"])) throw new InvalidDataException();
                            callStarted = connecting = true;
                        }
                        break;
                    case "item/completed" when data["item"].Str("type") == "mcpToolCall":
                        connecting = false;
                        break;
                }
                return null;
            }

            async Task<JsonObject> RequestAsync(int id, string method, object fields)
            {
                await session.SendAsync(new { jsonrpc = "2.0", id, method, @params = fields }, token);
                while (true)
                    if (await ReceiveAsync(id, method == "project/list") is { } result) return result;
            }

            await RequestAsync(1, "initialize", new
            {
                clientInfo = new { name = "vaw_setup", title = "VAW Setup", version = "1.0.0" },
                capabilities = new { experimentalApi = true, requestAttestation = false, explicitGatewayOauth = true }
            });
            await session.SendAsync(new { jsonrpc = "2.0", method = "initialized" }, token);

            stage = "look up a matching Codex project";
            var projectId = await ProjectAsync(RequestAsync, selected, workspace, workspaceStart != null);
            bool AtRoot(string path) => Paths.Equals(Absolute(path), cwd);
            bool MatchesThread(JsonNode? value) =>
                value is JsonObject item && item["ephemeral"]?.GetValue<bool>() == false &&
                AtRoot(item.Str("cwd")) && item["projectId"]?.GetValue<string>() == projectId &&
                item["environments"] is JsonArray { Count: 1 } environments &&
                environments[0] is JsonObject environment && environment.Str("environmentId") == "local" &&
                AtRoot(environment.Str("cwd")) && SameRoots(environment["runtimeWorkspaceRoots"], selected);

            stage = "start a persistent read-only conversation";
            var fields = new Dictionary<string, object>
            {
                ["cwd"] = cwd, ["ephemeral"] = false, ["runtimeWorkspaceRoots"] = runtimeRoots
            };
            if (projectId != null) fields["projectId"] = projectId;
            var start = await RequestAsync(2, "thread/start", fields);
            var thread = start["thread"];
            threadId = thread.Str("id");
            if (!Guid.TryParseExact(threadId, "D", out var chat) || chat == Guid.Empty ||
                !MatchesThread(thread) || !AtRoot(start.Str("cwd")) || !SameRoots(start["runtimeWorkspaceRoots"], selected) ||
                thread?["turns"] is not null and not JsonArray { Count: 0 } ||
                start["sandbox"].Str("type") != "readOnly" || start["sandbox"]?["networkAccess"]?.GetValue<bool>() != false)
                throw new InvalidDataException();
            if (created != null)
            {
                if (!Pending.TryAdd(chat, new(executable, cwd, token))) throw new InvalidDataException();
                try { created(chat); }
                catch { Release(chat); throw; }
            }

            stage = "finish the pairing turn";
            arguments = PairedChatLauncher.ConnectionArgs(threadId, root, code);
            var started = await RequestAsync(3, "turn/start", new
            {
                threadId,
                input = new[] { new { type = "text", text = PairedChatLauncher.Prompt(arguments), text_elements = Array.Empty<object>() } }
            });
            ObserveTurn(started["turn"] as JsonObject ?? throw new InvalidDataException());
            if (pendingApproval != null) await ApproveAsync(pendingApproval);
            while (completed == null) await ReceiveAsync(0);

            // The first turn materializes the rollout and may generate a title.
            // Name it afterwards and verify the actual metadata before handing off.
            stage = "verify the saved conversation and title";
            await RequestAsync(4, "thread/name/set", new { threadId, name = title });
            var saved = (await RequestAsync(5, "thread/read", new { threadId, includeTurns = false }))["thread"];
            if (saved.Str("id") != threadId || saved.Str("name") != title || !MatchesThread(saved))
                throw new InvalidDataException();
            return chat;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
        catch (Exception)
        {
            // An RPC or JSON error can contain the invitation or model output.
            throw new InvalidOperationException($"Codex could not {stage}. Check the chat list before trying again.");
        }
    }
}
