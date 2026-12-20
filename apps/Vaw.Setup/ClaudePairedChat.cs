using System.Diagnostics;
using System.IO;
using System.Text.Json;

namespace Vaw.Setup;

internal static class ClaudePairedChat
{
    internal static async Task CreateAsync(string executable, string root, string[] roots, string title, Guid sessionId,
        string prompt, string bridge, string runtime, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (sessionId == Guid.Empty || string.IsNullOrWhiteSpace(title) || string.IsNullOrWhiteSpace(prompt))
            throw new InvalidOperationException("A new Claude Code session needs a UUID, name and invitation.");
        var config = JsonSerializer.Serialize(new
        {
            mcpServers = new { vaw_bridge = new { type = "stdio", command = bridge, args = new[] { "claude", runtime } } }
        });
        var additional = roots.Where(path => !string.Equals(path, root, StringComparison.OrdinalIgnoreCase)).ToArray();
        string[] directories = additional.Length == 0 ? [] : ["--add-dir", .. additional];
        // --tools controls built-ins. Limit the MCP server separately to the initial handshake.
        await using var session = new ChatProcess(executable, root,
        [
            "-p", "--session-id", sessionId.ToString("D"), "--name", title, "--output-format", "json",
            .. directories,
            "--tools", "", "--disable-slash-commands", "--strict-mcp-config", "--mcp-config", config,
            "--allowedTools", "mcp__vaw_bridge__bridge_connect",
            "--disallowedTools", "mcp__vaw_bridge__bridge_ask", "mcp__vaw_bridge__bridge_wait",
            "mcp__vaw_bridge__bridge_reply", "mcp__vaw_bridge__bridge_leave"
        ], token);
        string output = await session.CompleteAsync(prompt, token);
        if (!Confirmed(output, sessionId))
            throw new InvalidOperationException("Claude Code did not confirm the requested session. Check the pairing before retrying.");
    }

    private static bool Confirmed(string output, Guid sessionId)
    {
        try
        {
            using var document = JsonDocument.Parse(output, new JsonDocumentOptions { AllowDuplicateProperties = false });
            var result = document.RootElement;
            return result.ValueKind == JsonValueKind.Object &&
                result.TryGetProperty("type", out var type) && type.ValueKind == JsonValueKind.String && type.ValueEquals("result") &&
                result.TryGetProperty("subtype", out var subtype) && subtype.ValueKind == JsonValueKind.String && subtype.ValueEquals("success") &&
                result.TryGetProperty("is_error", out var error) && error.ValueKind == JsonValueKind.False &&
                result.TryGetProperty("session_id", out var id) && id.ValueKind == JsonValueKind.String &&
                id.TryGetGuid(out var returned) && returned == sessionId;
        }
        catch (JsonException) { return false; } // Parser diagnostics can include model output.
    }

    internal static async Task OpenAsync(string executable, string root, Guid sessionId, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (sessionId == Guid.Empty || !Path.IsPathFullyQualified(executable) || !File.Exists(executable))
            throw new InvalidOperationException("Claude Code or the selected session is unavailable.");

        // --desktop refuses pipes. Ask Windows to start the exact CLI in a new
        // hidden console even when Setup inherited redirected standard handles.
        // Only the validated session UUID is passed to this interactive handoff.
        var start = new ProcessStartInfo(executable)
        {
            WorkingDirectory = root, UseShellExecute = true,
            WindowStyle = ProcessWindowStyle.Hidden,
            ArgumentList = { "--desktop", "--resume", sessionId.ToString("D") }
        };
        using var client = Process.Start(start) ?? throw new InvalidOperationException("Could not start Claude Code.");
        try { await client.WaitForExitAsync(token); }
        catch (OperationCanceledException)
        {
            try { client.Kill(); } // Desktop may already have accepted the handoff.
            catch (InvalidOperationException) when (client.HasExited) { }
            throw;
        }
        if (client.ExitCode != 0)
            throw new InvalidOperationException("Claude Desktop did not confirm the handoff. Resume the saved session in Claude Code.");
    }
}
