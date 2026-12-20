using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Vaw.Bridge;

namespace Vaw.Setup;

internal static class McpStdio
{
    internal static async Task<JsonObject> QueryAsync(string executable, string[] arguments, object initialization,
        string initialized, string method, object? parameters = null)
    {
        var start = new ProcessStartInfo(executable)
        {
            WorkingDirectory = Path.GetTempPath(), UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8
        };
        foreach (var argument in arguments) start.ArgumentList.Add(argument);
        using var process = Process.Start(start) ?? throw new InvalidOperationException("Could not start the local client.");
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        Task errors = process.StandardError.BaseStream.CopyToAsync(Stream.Null);
        try
        {
            await SendAsync(new { id = 1, jsonrpc = "2.0", method = "initialize", @params = initialization });
            var hello = await ReadAsync(1);
            if (method == "tools/list" && (hello.Str("protocolVersion") != "2025-06-18" ||
                hello["capabilities"]?["tools"] is not JsonObject || hello["serverInfo"]?.Str("name") != "vaw-bridge" ||
                hello["serverInfo"]?.Str("version") != BridgeRelease.Version))
                throw new InvalidOperationException("Unexpected MCP server version or capabilities. Verify the installed Bridge.");
            await SendAsync(new { jsonrpc = "2.0", method = initialized });
            await SendAsync(new { id = 2, jsonrpc = "2.0", method, @params = parameters });
            return await ReadAsync(2);
        }
        catch (OperationCanceledException)
        {
            throw new TimeoutException("The local client did not respond in time.");
        }
        finally
        {
            try { process.StandardInput.Close(); }
            catch (IOException) { }
            using var grace = new CancellationTokenSource(TimeSpan.FromSeconds(1));
            try { await process.WaitForExitAsync(grace.Token); }
            catch (OperationCanceledException)
            {
                try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
                catch (InvalidOperationException) when (process.HasExited) { }
                await process.WaitForExitAsync();
            }
            try { await errors.WaitAsync(TimeSpan.FromSeconds(1)); }
            catch (TimeoutException) { }
        }

        async Task SendAsync(object request)
        {
            await process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(request).AsMemory(), timeout.Token);
            await process.StandardInput.FlushAsync(timeout.Token);
        }

        async Task<JsonObject> ReadAsync(int id)
        {
            while (await process.StandardOutput.ReadLineAsync(timeout.Token) is { } line)
            {
                JsonNode? reply = JsonNode.Parse(line, documentOptions: new JsonDocumentOptions { AllowDuplicateProperties = false });
                if (reply?["id"] is not JsonValue key || !key.TryGetValue<int>(out int received) || received != id) continue;
                if (reply["error"] is null && reply["result"] is JsonObject result) return result;
                throw new InvalidOperationException("The local client declined the status request.");
            }
            throw new InvalidOperationException("The local client exited before returning a response.");
        }
    }
}
