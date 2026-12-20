using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Vaw.Setup;

internal sealed class VawClient(string runtime, string powershell)
{
    public string Runtime { get; } = Path.GetFullPath(runtime);
    public string PowerShell { get; } = powershell;

    public async Task<JsonObject> RequestAsync(string operation, object? properties = null)
    {
        var request = properties is null ? new JsonObject() : JsonSerializer.SerializeToNode(properties)!.AsObject();
        request["operation"] = operation;
        // Refresh is a pure read. Polling the deployment journal must not create
        // new activity entries or rewrite local settings.
        if (operation == "deployment-view") return await ExecuteAsync(request);
        string label = operation switch
        {
            "lifecycle" => request.Str("verb"),
            "policy" => request.Flag("apply") ? "Save policy" : "Review policy",
            "removal" => (request.Flag("apply") ? "" : "Preview ") + (request.Flag("purge") ? "permanent uninstall" : "uninstall"),
            "update" => request.Flag("apply") ? "Update installation" : "Review update",
            _ => operation.Replace('-', ' ')
        };
        var target = request.Str("path");
        if (target.Length == 0) target = request.Str("id");
        var activity = ActivityJournal.Start(Runtime, label, target.Length == 0 ? Runtime : target);
        try
        {
            var answer = await ExecuteAsync(request);
            ActivityJournal.Finish(activity, answer.Str("status") is { Length: > 0 } status ? status : "Completed");
            return answer;
        }
        catch
        {
            ActivityJournal.Finish(activity, "Failed");
            throw;
        }
    }

    private async Task<JsonObject> ExecuteAsync(JsonObject request)
    {
        string script = Path.Combine(AppContext.BaseDirectory, "Support", "setup-backend.ps1");
        var result = await RunAsync(PowerShell,
            ["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script, "-RuntimeRoot", Runtime],
            Runtime, request.ToJsonString(), prependPath: Path.GetDirectoryName(PowerShell));
        JsonObject answer;
        try
        {
            answer = JsonNode.Parse(result.Output)?.AsObject()
                ?? throw new InvalidDataException("VAW returned an empty response.");
        }
        catch (JsonException e)
        {
            throw new InvalidOperationException(
                string.IsNullOrWhiteSpace(result.Error) ? result.Output.Trim() : result.Error.Trim(), e);
        }
        if (answer.Str("status") == "error")
            throw new InvalidOperationException(answer.Str("message"));
        if (result.ExitCode != 0)
            throw new InvalidOperationException(result.Error.Trim());
        return answer;
    }

    internal static async Task<CommandResult> RunAsync(string command, IEnumerable<string> args,
        string? workingDirectory = null, string? input = null, TimeSpan? timeout = null, string? prependPath = null)
    {
        var start = new ProcessStartInfo(command)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardError = true,
            RedirectStandardOutput = true,
            RedirectStandardInput = input is not null,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };
        if (input is not null)
            start.StandardInputEncoding = new UTF8Encoding(false);
        if (workingDirectory is not null)
            start.WorkingDirectory = workingDirectory;
        if (prependPath is not null)
            start.Environment["PATH"] = prependPath + Path.PathSeparator + start.Environment["PATH"];
        foreach (string value in args)
            start.ArgumentList.Add(value);

        using var process = Process.Start(start) ?? throw new InvalidOperationException("Unable to start " + command);
        Task<string> output = process.StandardOutput.ReadToEndAsync();
        Task<string> error = process.StandardError.ReadToEndAsync();
        if (input is not null)
        {
            await process.StandardInput.WriteAsync(input);
            process.StandardInput.Close();
        }
        if (timeout is null)
            await process.WaitForExitAsync();
        else
        {
            using var limit = new CancellationTokenSource(timeout.Value);
            try
            {
                await process.WaitForExitAsync(limit.Token);
            }
            catch (OperationCanceledException)
            {
                if (!process.HasExited)
                    process.Kill(entireProcessTree: true);
                throw new TimeoutException(Path.GetFileName(command) + " did not respond.");
            }
        }
        return new(process.ExitCode, await output, await error);
    }

    internal static bool IsVawRoot(string? path) =>
        !string.IsNullOrWhiteSpace(path) && Path.IsPathFullyQualified(path) &&
        File.Exists(Path.Combine(path, "version.json")) && File.Exists(Path.Combine(path, "vaw.ps1")) &&
        File.Exists(Path.Combine(path, "Activate.ps1"));

    internal static string? FindVawRoot()
    {
        foreach (string start in new[] { Environment.CurrentDirectory, AppContext.BaseDirectory })
        {
            for (var candidate = new DirectoryInfo(start); candidate is not null; candidate = candidate.Parent)
                if (IsVawRoot(candidate.FullName)) return candidate.FullName;
        }
        string portable = Path.Combine(AppContext.BaseDirectory, "runtime");
        return IsVawRoot(portable) ? portable : null;
    }

    internal static IEnumerable<string> PowerShellCandidates(string configured) =>
        new[] { configured, Path.Combine(AppContext.BaseDirectory, "powershell", "pwsh.exe") }
            .Concat(PortablePowerShell.RepairedExecutables())
            .Concat(ExecutableCandidates("pwsh.exe",
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "PowerShell", "7")));

    internal static IEnumerable<string> ExecutableCandidates(string filename, params string[] additional)
    {
        return additional.Concat((Environment.GetEnvironmentVariable("PATH") ?? "")
                .Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            .Select(path => Path.Combine(path.Trim('"'), filename))
            .Where(Path.IsPathFullyQualified)
            .Distinct(StringComparer.OrdinalIgnoreCase);
    }

    internal static async Task<string?> FindPowerShellAsync(string configured)
    {
        foreach (string path in PowerShellCandidates(configured).Where(File.Exists).Distinct(StringComparer.OrdinalIgnoreCase))
        {
            try
            {
                var result = await RunAsync(path, ["-NoProfile", "-NonInteractive", "-Command", "$PSVersionTable.PSVersion.ToString()"],
                    timeout: TimeSpan.FromSeconds(10));
                if (result.ExitCode == 0 && Version.TryParse(result.Output.Trim(), out var version) && version >= new Version(7, 5))
                    return path;
            }
            catch (Exception e) when (e is IOException or System.ComponentModel.Win32Exception or TimeoutException)
            {
                // Another candidate or the host selection UI can recover.
            }
        }
        return null;
    }
}

internal sealed record CommandResult(int ExitCode, string Output, string Error);

internal static class JsonFields
{
    public static string Str(this JsonNode? node, string name) =>
        node is JsonObject && node[name] is JsonValue value && value.TryGetValue<string>(out string? text) ? text ?? "" : "";
    public static bool Flag(this JsonNode? node, string name) =>
        node is JsonObject && node[name] is JsonValue value && value.TryGetValue<bool>(out bool enabled) && enabled;
    public static IEnumerable<JsonNode> Items(this JsonNode? node, string name) =>
        node is JsonObject && node[name] is JsonArray array ? array.OfType<JsonNode>() : [];
    public static string[] Strings(this JsonNode? node, string name) =>
        node.Items(name).Select(entry => entry.GetValue<string>()).ToArray();
    public static string Format(this JsonNode? node) =>
        node?.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) ?? "";
}
