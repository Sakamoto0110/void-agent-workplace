using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;

namespace Vaw.Deployment;

public sealed partial class AgentInstallation
{
    internal static string TrustedShell(string path, string runtime)
    {
        Wire.Require(OperatingSystem.IsWindows() && Path.IsPathFullyQualified(path) &&
            Path.GetFullPath(path) == path && Path.GetFileName(path).Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase),
            "The installation requires a trusted PowerShell 7 host.");
        var runtimeRoot = new Store(runtime);
        Wire.Require(runtimeRoot.Root == runtime && !path.StartsWith(@"\\", StringComparison.Ordinal) &&
            !path.StartsWith("//", StringComparison.Ordinal) && !path.AsSpan(2).Contains(':'),
            "Expected canonical local PowerShell and VAW paths.");
        Store.Relative(path[3..].Replace('\\', '/'));
        var directory = new Store(Path.GetDirectoryName(path)!);
        directory.Resolve("pwsh.exe");
        var portable = runtimeRoot.Resolve("tools/vaw/windows-x64");
        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var relative = Path.GetRelativePath(portable, path).Split(Path.DirectorySeparatorChar);
        Wire.Require(File.Exists(path) && (programFiles.Length > 0 &&
            path.StartsWith(programFiles + @"\", StringComparison.OrdinalIgnoreCase) ||
            InstalledSetupShell.Matches(runtime, path) ||
            relative is [var version, "powershell", "pwsh.exe"] &&
            version.StartsWith("VAW-Setup-", StringComparison.Ordinal) && version == version.Trim() && !version.EndsWith('.')),
            "The shell must come from Program Files or the selected runtime's Setup package.");
        return path;
    }

    ProcessStartInfo StartInfo(string recipe)
    {
        var start = new ProcessStartInfo(shell)
        {
            WorkingDirectory = Path.GetDirectoryName(recipe)!,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        foreach (var item in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-File", recipe })
            start.ArgumentList.Add(item);

        // Do not pass the agent's environment, GitHub session or arbitrary PATH
        // entries to a toolchain. This is a trusted hook, not a code sandbox.
        var env = start.Environment;
        env.Clear();
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        var programs = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var home = Path.GetDirectoryName(shell)!;
        env["SystemRoot"] = env["WINDIR"] = windows;
        // Windows expands machine folder paths such as %SystemDrive%\ProgramData
        // inside the hook. Derive the drive without inheriting caller overrides.
        env["SystemDrive"] = Path.GetPathRoot(windows)!.TrimEnd(Path.DirectorySeparatorChar);
        env["ProgramFiles"] = programs;
        env["COMSPEC"] = Path.Combine(windows, "System32", "cmd.exe");
        env["PATHEXT"] = ".COM;.EXE;.BAT;.CMD";
        env["PATH"] = string.Join(';', home, Path.Combine(windows, "System32"),
            Path.Combine(programs, "Git", "cmd"), Path.Combine(programs, "dotnet"));
        env["PSModulePath"] = Path.Combine(home, "Modules");
        env["POWERSHELL_TELEMETRY_OPTOUT"] = env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1";
        env["GIT_CONFIG_GLOBAL"] = "NUL";
        env["GIT_CONFIG_NOSYSTEM"] = env["GIT_NO_REPLACE_OBJECTS"] = env["GIT_NO_LAZY_FETCH"] = "1";
        env["GIT_TERMINAL_PROMPT"] = env["GIT_OPTIONAL_LOCKS"] = "0";
        env["GIT_ALLOW_PROTOCOL"] = "none";
        env["GH_PROMPT_DISABLED"] = "1";
        return start;
    }

    sealed record Reply<T>(string Nonce, T Result);
    sealed record BuildWait(string Nonce, string Status, string Attempt, string RequestSha256,
        string Member, string Commit, string Tree);

    T Invoke<T>(string verb, object input)
    {
        Recheck();
        var path = files.Resolve(RecipePath(governance));
        using var pin = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        Wire.Require(Convert.ToHexStringLower(SHA256.HashData(pin)) == installationSha256,
            "Installation recipe changed.");
        var nonce = Guid.NewGuid().ToString("N");
        var message = Wire.Bytes(new
        {
            contract = "deployment/installation/1", nonce, verb, operation, root = files.Root, governance,
            scope = policy.Scope, attempt = request.Key, requestSha256 = approval.RequestSha256, input
        });

        using var process = new Process { StartInfo = StartInfo(path) };
        try { Wire.Require(process.Start(), "Cannot start installation hook."); }
        catch (System.ComponentModel.Win32Exception)
        {
            throw new InvalidOperationException("Cannot start trusted PowerShell.");
        }
        try
        {
            // A queued CI run has its own deadlines. Bound local hooks separately.
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(stop);
            deadline.CancelAfter(TimeSpan.FromMinutes(verb is "build" or "adopt" ? 360 : 10));
            var transfer = ExchangeAsync(process, message, deadline.Token);
            while (!transfer.IsCompleted && !process.WaitForExit(5000))
            {
                deadline.Token.ThrowIfCancellationRequested();
                Recheck();
            }
            byte[] response = transfer.WaitAsync(deadline.Token).GetAwaiter().GetResult();
            // Exit 75 alone is never evidence of a clean wait. Check the full request
            // and the selected merge identity before releasing a local build intent.
            if (verb == "build" && process.ExitCode == 75)
            {
                Recheck();
                var wait = Wire.Parse<BuildWait>(response);
                using var envelope = JsonDocument.Parse(message);
                var job = envelope.RootElement.GetProperty("input");
                var plan = job.GetProperty("plan");
                Wire.Require(wait.Nonce == nonce && wait.Status == "BUILD_PENDING" &&
                    wait.Attempt == request.Key && wait.RequestSha256 == approval.RequestSha256 &&
                    job.GetProperty("phase").GetString() == "integrated" &&
                    wait.Member == job.GetProperty("member").GetProperty("id").GetString() &&
                    operation == "qualify-integrated/" + wait.Member &&
                    wait.Commit == job.GetProperty("commit").GetString() &&
                    wait.Commit == plan.GetProperty("integratedSha").GetString() &&
                    wait.Tree == plan.GetProperty("treeSha").GetString(), "Unbound integrated build reply.");
                throw new IntegratedBuildPending(wait.Member, wait.Commit, wait.Tree);
            }
            Wire.Require(process.ExitCode == 0, $"Installation hook failed during {verb}.");
            Recheck();
            var reply = Wire.Parse<Reply<T>>(response);
            Wire.Require(reply.Nonce == nonce && reply.Result != null, "Stale installation reply.");
            return reply.Result!;
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested)
        {
            throw new TimeoutException($"Installation {verb} timed out.");
        }
        catch (JsonException) { throw new InvalidDataException($"Invalid installation reply for {verb}."); }
        finally
        {
            if (!process.HasExited) process.Kill(entireProcessTree: true);
        }
    }

    static async Task<byte[]> ExchangeAsync(Process process, byte[] input, CancellationToken token)
    {
        // Never copy raw hook diagnostics to the deployment journal.
        var discard = process.StandardError.BaseStream.CopyToAsync(Stream.Null, token);
        var output = ReadBoundedAsync(process.StandardOutput.BaseStream, token);
        await process.StandardInput.BaseStream.WriteAsync(input, token).ConfigureAwait(false);
        process.StandardInput.Close();
        var bytes = await output.ConfigureAwait(false);
        await process.WaitForExitAsync(token).ConfigureAwait(false);
        await discard.ConfigureAwait(false);
        return bytes;
    }

    static async Task<byte[]> ReadBoundedAsync(Stream stream, CancellationToken token)
    {
        using var output = new MemoryStream();
        var buffer = new byte[81920];
        while (await stream.ReadAsync(buffer.AsMemory(), token).ConfigureAwait(false) is > 0 and var n)
        {
            Wire.Require(output.Length + n <= 16 * 1024 * 1024, "Installation reply is too large.");
            output.Write(buffer, 0, n);
        }
        return output.ToArray();
    }
}
