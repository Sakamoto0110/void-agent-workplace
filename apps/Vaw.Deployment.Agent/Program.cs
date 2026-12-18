using System.Text.Json;
using Vaw.Deployment;

using var stop = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) => { e.Cancel = true; stop.Cancel(); };
void Print(object value) => Console.WriteLine(JsonSerializer.Serialize(value, Wire.Format));
try
{
    if (args is ["--version"]) { Console.WriteLine("VAW deployment/1 GitHub CLI"); return 0; }
    if (args.Length != 0) throw new InvalidDataException("Use the VAW installation entrypoint.");
    var line = Console.ReadLine();
    if (line == null || line.Length > 32768) throw new InvalidDataException("Invalid invocation.");
    var call = JsonSerializer.Deserialize<Invocation>(line, Wire.Format)!;
    Wire.Require(call.Command is "auth" or "prepare" or "execute", "Unknown command.");
    var session = await GitHubCliSession.CheckAsync(stop.Token);
    if (call.Command == "auth")
    {
        Print(new { session.Status, session.Login, session.AccountId, provider = "github_cli", canMutate = false });
        return 0;
    }
    if (session.Status != "authenticated" || session.AccountId == null)
    {
        Print(new { status = session.Status, message = session.Status switch {
            "missing" => "Install GitHub CLI for Windows.",
            "unauthenticated" => "Sign in with gh auth login --hostname github.com --web.",
            _ => "Unable to verify the active GitHub identity. Check connectivity and retry."
        }});
        return 1;
    }
    var source = new Store(call.Runtime);
    var current = source.Read<HostPin>("registry/deployment-host/current.json");
    Wire.Require(current.SchemaVersion == 2 && Wire.Commit(current.Revision) && current.Revision.Length == 40 &&
        Environment.ProcessPath == source.Resolve("tools/vaw/deployment/win-x64/Vaw.Deployment.Agent.exe") &&
        System.Diagnostics.FileVersionInfo.GetVersionInfo(Environment.ProcessPath)
            .ProductVersion?.EndsWith("+" + current.Revision, StringComparison.Ordinal) == true &&
        Wire.FileHash(Environment.ProcessPath) == current.Sha256, "The registered agent host changed.");
    var shell = AgentInstallation.TrustedShell(call.Shell, source.Root);
    var dispatch = new Dispatch(call.Runtime, call.Owner, call.Selected, call.Operation,
        session.AccountId.Value, call.PolicyPath, call.RequestPath);
    await VerifyRegistration(source, call, shell, stop.Token);
    if (call.Command == "prepare") Print(dispatch.Preview());
    else
    {
        var result = await dispatch.Execute(call.Digest, call.Shell, stop.Token);
        Print(result);
        return result.Status is "COMPLETED" or "ROLLED_BACK" or "ABORTED" or "SUPERSEDED" ? 0 : 2;
    }
    return 0;
}
catch (OperationCanceledException)
{
    Print(new { status = "interrupted", message = "Inspect the recorded attempt before resuming. Remote work may continue." });
    return 130;
}
catch (Exception ex)
{
    // Never forward process output, HTTP payloads or an exception dump.
    var message = ex is InvalidDataException or UnauthorizedAccessException or FileNotFoundException
        ? ex.Message : "Deployment stopped. Check the installation inputs and inspect the journal.";
    Print(new { status = "error", message });
    return 1;
}

static async Task VerifyRegistration(Store source, Invocation call, string shell, CancellationToken stop)
{
    // Repeat the native resolver even for direct executable invocations.
    var info = new System.Diagnostics.ProcessStartInfo(shell)
    {
        WorkingDirectory = source.Root, UseShellExecute = false, CreateNoWindow = true,
        RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true
    };
    info.Environment.Clear();
    foreach (var name in new[] { "SystemRoot", "WINDIR", "USERPROFILE", "ProgramFiles", "LOCALAPPDATA", "APPDATA", "TMP", "TEMP" })
        info.Environment[name] = Environment.GetEnvironmentVariable(name);
    info.Environment["PATH"] = string.Join(';', Environment.SystemDirectory, Path.GetDirectoryName(shell),
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd"));
    // The registration reader calls bare "git". A clean PowerShell process can
    // otherwise miss git.exe and report every workspace member as stale.
    info.Environment["PATHEXT"] = ".EXE";
    foreach (var item in new[] { "-NoProfile", "-NonInteractive", "-File", source.Resolve("vaw.ps1"),
        "deployment", "status", "-RepositoryPath", call.Selected })
        info.ArgumentList.Add(item);
    using var process = System.Diagnostics.Process.Start(info) ?? throw new InvalidDataException("Missing installation reader.");
    process.StandardInput.Close();
    using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop);
    timeout.CancelAfter(TimeSpan.FromMinutes(3));
    var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
    var errors = process.StandardError.ReadToEndAsync(timeout.Token);
    try { await process.WaitForExitAsync(timeout.Token); }
    finally { if (!process.HasExited) process.Kill(true); }
    await errors;
    Wire.Require(process.ExitCode == 0, "Review the registration and deployment history.");
    using var doc = JsonDocument.Parse(await output);
    var report = doc.RootElement;
    Wire.Require(report.GetProperty("held").ValueKind == JsonValueKind.False &&
        report.GetProperty("hostedExecution").GetString() == "github_cli" &&
        report.GetProperty("reconciliationRequired").ValueKind == JsonValueKind.False &&
        report.GetProperty("localBinding").GetProperty("state").GetString() == "bound" &&
        report.GetProperty("localBinding").GetProperty("ownerId").GetString() == call.Owner,
        "Review the installation hold, membership and outstanding historical deployment effects.");
}

internal sealed record HostPin(int SchemaVersion, string Revision, string Sha256);
internal sealed record Invocation(string Command, string Runtime, string Owner, string Selected, string Operation,
    string PolicyPath, string RequestPath, string Digest, string Shell);
