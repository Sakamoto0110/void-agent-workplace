using System.IO;
using System.Text.Json.Nodes;

namespace Vaw.Setup;

internal static class CodexPairedChat
{
    internal static async Task<Guid> CreateAsync(string executable, string root, string title, string code,
        CancellationToken token)
    {
        if (string.IsNullOrWhiteSpace(code) ||
            string.IsNullOrWhiteSpace(title) || title.Any(char.IsControl) || !Path.IsPathFullyQualified(root))
            throw new InvalidOperationException("Invalid Codex pairing request.");

        string stage = "initialize the app server";
        try
        {
            token.ThrowIfCancellationRequested();
            // Keep restrictions local to this process. A turn/start sandbox override
            // applies to subsequent turns too. Use the existing user registration.
            await using var session = new ChatProcess(executable, root, ["app-server", "--listen", "stdio://",
                "-c", "sandbox_mode=\"read-only\"", "-c", "web_search=\"disabled\"",
                "-c", "mcp_servers.vaw_bridge.enabled_tools=[\"bridge_connect\"]"]);
            string threadId = "";
            string turnId = "";
            JsonObject? arguments = null;
            bool connecting = false, approved = false;
            JsonObject? completed = null;

            // A click on Create authorizes exactly one bridge_connect with the
            // generated arguments. Never persist a decision or answer other forms.
            async Task<JsonObject?> ReceiveAsync(int expected)
            {
                var frame = await session.ReceiveAsync(token);
                string method = frame.Str("method");
                var data = frame["params"] as JsonObject;
                if (method == "mcpServer/elicitation/request")
                {
                    if (!connecting || approved || completed != null || frame["id"] is not JsonValue request ||
                        data == null || data.Str("threadId") != threadId || data.Str("turnId") != turnId ||
                        data.Str("mode") != "form" || data.Str("serverName") != "vaw_bridge" ||
                        data["requestedSchema"]?["properties"] is not JsonObject { Count: 0 } ||
                        data["_meta"] is not JsonObject meta || meta.Str("codex_approval_kind") != "mcp_tool_call" ||
                        meta.Str("tool_name") != "bridge_connect" || !JsonNode.DeepEquals(arguments, meta["tool_params"]))
                        throw new InvalidDataException();
                    approved = true;
                    await session.SendAsync(new { jsonrpc = "2.0", id = request,
                        result = new { action = "accept", content = new { }, _meta = (object?)null } }, token);
                    return null;
                }
                if (frame["id"] is not null)
                {
                    if (expected == 0 || method.Length != 0 || frame["id"]!.GetValue<int>() != expected ||
                        frame["error"] != null || frame["result"] is not JsonObject result)
                        throw new InvalidDataException();
                    return result;
                }
                if (method.Length == 0) throw new InvalidDataException();
                if (data is null || data.Str("threadId") != threadId) return null;
                switch (method)
                {
                    case "turn/completed":
                        if (completed != null) throw new InvalidDataException();
                        completed = data["turn"] as JsonObject ?? throw new InvalidDataException();
                        break;
                    case "error" when !data.Flag("willRetry"):
                    case "thread/closed":
                        throw new InvalidDataException();
                    case "item/started" when data["item"] is JsonObject item:
                        if (item.Str("type") is "commandExecution" or "fileChange" or "webSearch" or "collabAgentToolCall")
                            throw new InvalidDataException();
                        if (item.Str("type") == "mcpToolCall")
                        {
                            if (connecting || turnId.Length == 0 || data.Str("turnId") != turnId ||
                                item.Str("server") != "vaw_bridge" || item.Str("tool") != "bridge_connect" ||
                                !JsonNode.DeepEquals(arguments, item["arguments"])) throw new InvalidDataException();
                            connecting = true;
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
                    if (await ReceiveAsync(id) is { } result) return result;
            }

            await RequestAsync(1, "initialize", new
            {
                clientInfo = new { name = "vaw_setup", title = "VAW Setup", version = "1.0.0" },
                capabilities = new { experimentalApi = false, requestAttestation = false, explicitGatewayOauth = true }
            });
            await session.SendAsync(new { jsonrpc = "2.0", method = "initialized" }, token);

            bool AtRoot(string path) => Path.IsPathFullyQualified(path) &&
                Path.TrimEndingDirectorySeparator(Path.GetFullPath(path)).Equals(
                    Path.TrimEndingDirectorySeparator(Path.GetFullPath(root)), StringComparison.OrdinalIgnoreCase);

            stage = "start a persistent read-only conversation";
            var start = await RequestAsync(2, "thread/start", new { cwd = root, ephemeral = false });
            var thread = start["thread"];
            threadId = thread.Str("id");
            if (!Guid.TryParseExact(threadId, "D", out var chat) || chat == Guid.Empty ||
                thread?["ephemeral"]?.GetValue<bool>() != false || !AtRoot(thread.Str("cwd")) || !AtRoot(start.Str("cwd")) ||
                start["sandbox"].Str("type") != "readOnly" || start["sandbox"]?["networkAccess"]?.GetValue<bool>() == true)
                throw new InvalidDataException();

            stage = "finish the pairing turn";
            arguments = PairedChatLauncher.ConnectionArgs(threadId, root, code);
            var started = await RequestAsync(3, "turn/start", new
            {
                threadId,
                input = new[] { new { type = "text", text = PairedChatLauncher.Prompt(arguments), text_elements = Array.Empty<object>() } }
            });
            var turn = started["turn"];
            turnId = turn.Str("id");
            if (!Guid.TryParseExact(turnId, "D", out var id) || id == Guid.Empty ||
                turn.Str("status") is not ("inProgress" or "completed") || turn?["error"] != null)
                throw new InvalidDataException();
            while (completed == null) await ReceiveAsync(0);
            if (completed.Str("id") != turnId || completed.Str("status") != "completed" || completed["error"] != null)
                throw new InvalidDataException();

            // The first turn materializes the rollout and may generate a title.
            // Name it afterwards and verify the actual metadata before handing off.
            stage = "verify the saved conversation and title";
            await RequestAsync(4, "thread/name/set", new { threadId, name = title });
            var saved = (await RequestAsync(5, "thread/read", new { threadId, includeTurns = false }))["thread"];
            if (saved.Str("id") != threadId || saved.Str("name") != title ||
                saved?["ephemeral"]?.GetValue<bool>() != false || !AtRoot(saved.Str("cwd")))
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
