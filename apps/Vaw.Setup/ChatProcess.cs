using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Vaw.Setup;

// Each launch owns its CLI and pipes. Invitation-bearing input and model output
// must stay out of process arguments, the activity journal and error dialogs.
internal sealed class ChatProcess : IAsyncDisposable
{
    private readonly Process process;
    private readonly Task errors;
    private readonly CancellationToken lifetime;

    internal ChatProcess(string executable, string root, string[] arguments, CancellationToken lifetime)
    {
        this.lifetime = lifetime;
        lifetime.ThrowIfCancellationRequested();
        if (!Path.IsPathFullyQualified(executable) || !File.Exists(executable))
            throw new InvalidOperationException("The requested chat client is unavailable.");
        var info = new ProcessStartInfo(executable)
        {
            WorkingDirectory = root, CreateNoWindow = true, UseShellExecute = false,
            RedirectStandardError = true, RedirectStandardInput = true, RedirectStandardOutput = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8
        };
        foreach (string argument in arguments) info.ArgumentList.Add(argument);
        process = Process.Start(info) ?? throw new InvalidOperationException("Could not start the chat client.");
        errors = process.StandardError.BaseStream.CopyToAsync(Stream.Null);
    }

    internal async Task SendAsync(object message, CancellationToken token)
    {
        await process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(message).AsMemory(), token);
        await process.StandardInput.FlushAsync(token);
    }

    internal async Task<JsonObject> ReceiveAsync(CancellationToken token)
    {
        string? line = await process.StandardOutput.ReadLineAsync(token);
        if (line is null) throw new InvalidOperationException("The client closed before confirming the chat.");
        return JsonNode.Parse(line, documentOptions: new JsonDocumentOptions { AllowDuplicateProperties = false })
            as JsonObject ?? throw new InvalidOperationException("Invalid chat client response.");
    }

    internal async Task<string> CompleteAsync(string input, CancellationToken token)
    {
        var output = process.StandardOutput.ReadToEndAsync(token);
        await process.StandardInput.WriteAsync(input.AsMemory(), token);
        process.StandardInput.Close();
        await process.WaitForExitAsync(token);
        if (process.ExitCode != 0) throw new InvalidOperationException("The chat client could not finish the request.");
        return await output;
    }

    public async ValueTask DisposeAsync()
    {
        using (process)
        {
            // On cancellation, stop our bootstrap worker and its MCP children
            // before closing the pipe can let the parent exit on its own.
            if (lifetime.IsCancellationRequested) Stop();
            try { process.StandardInput.Close(); } catch (IOException) { }
            try { await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(3)); }
            catch (TimeoutException)
            {
                Stop();
                await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(3));
            }
            try { await errors.WaitAsync(TimeSpan.FromSeconds(1)); }
            catch (TimeoutException) { }
        }
    }

    private void Stop()
    {
        try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
        catch (InvalidOperationException) when (process.HasExited) { }
    }
}
