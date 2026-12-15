using System.Diagnostics;
using System.IO;

namespace Vaw.Bridge;

internal sealed partial class BridgeStore
{
    private static bool StateExists(string path)
    {
        try
        {
            if ((File.GetAttributes(path) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
                throw new InvalidOperationException("Bridge state must be a regular file.");
            return true;
        }
        catch (FileNotFoundException) { return false; }
        catch (DirectoryNotFoundException) { return false; }
    }

    public string Database
    {
        get
        {
            string current = Path.Combine(Runtime, "mcp", "bridge.sqlite");
            string previous = Path.Combine(Runtime, ".local", "setup-bridge", "bridge.sqlite");
            foreach (string path in new[] { current, previous })
            {
                for (var parent = Directory.GetParent(path); parent is not null; parent = parent.Parent)
                    if (parent.Exists && parent.Attributes.HasFlag(FileAttributes.ReparsePoint))
                        throw new InvalidOperationException("Linked Bridge state directories are unsupported.");
                if (!StateExists(path) && (StateExists(path + "-wal") || StateExists(path + "-shm") || StateExists(path + "-journal")))
                    throw new InvalidOperationException("Bridge sidecars exist without the database. Recover the original first.");
            }
            if (!StateExists(previous)) return current;
            if (StateExists(current)) throw new InvalidOperationException("Two Bridge databases exist. Reconcile storage before continuing.");
            return previous;
        }
    }

    // Ask the runtime to re-evaluate its registry, project identity, Git binding
    // and ancestor restrictions. Never reuse a grant across requests.
    internal void EnsureAllowed(string scope, string root, string project)
    {
        string guard = Path.Combine(Runtime, "scripts", "bridge-scope.ps1");
        if (!File.Exists(guard)) throw new InvalidOperationException("This VAW runtime cannot verify project membership.");
        string shell = new[] { AppContext.BaseDirectory, Path.Combine(AppContext.BaseDirectory, "..") }
            .Select(folder => Path.Combine(folder, "powershell", "pwsh.exe")).FirstOrDefault(File.Exists) ?? "pwsh";
        var start = new ProcessStartInfo(shell)
        {
            WorkingDirectory = Runtime, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            ArgumentList = { "-NoProfile", "-NonInteractive", "-File", guard, "-ScopeId", scope,
                "-ScopeRoot", root, "-ProjectRoot", project }
        };
        foreach (var key in start.Environment.Keys.Where(key => key.StartsWith("GIT_", StringComparison.OrdinalIgnoreCase)).ToArray())
            start.Environment.Remove(key);
        start.Environment["GIT_OPTIONAL_LOCKS"] = "0";
        start.Environment["GIT_NO_LAZY_FETCH"] = "1";
        start.Environment["GIT_TERMINAL_PROMPT"] = "0";
        start.Environment["GIT_ALLOW_PROTOCOL"] = "";
        try
        {
            using var process = Process.Start(start) ?? throw new InvalidOperationException("No VAW scope verifier.");
            process.StandardInput.Close();
            var output = process.StandardOutput.ReadToEndAsync();
            var error = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(30000))
            {
                process.Kill(entireProcessTree: true);
                throw new InvalidOperationException("VAW scope verification timed out.");
            }
            if (process.ExitCode != 0 || output.GetAwaiter().GetResult().Trim() != "allowed" ||
                !string.IsNullOrWhiteSpace(error.GetAwaiter().GetResult()))
                throw new InvalidOperationException("VAW could not confirm the package owner, binding or policies for this project.");
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            throw new InvalidOperationException("PowerShell 7 is required for Bridge authorization.", ex);
        }
    }
}
