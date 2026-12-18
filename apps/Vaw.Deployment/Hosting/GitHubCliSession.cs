using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace Vaw.Deployment;

public sealed record GitHubCliStatus(string Status, string? Login = null, long? AccountId = null);

// Shared with Setup. The status probe requests only the active user identity.
// No token, request-selected executable, custom server or shell is used here.
public static class GitHubCliSession
{
    static string? Executable()
    {
        if (!OperatingSystem.IsWindows()) return null;
        var root = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        if (!Path.IsPathFullyQualified(root)) return null;
        var folder = Path.Combine(root, "GitHub CLI");
        var exe = Path.Combine(folder, "gh.exe");
        if (!File.Exists(exe)) return null;
        foreach (string path in new[] { root, folder, exe })
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) return null;
        return exe;
    }

    internal static ProcessStartInfo? StartInfo(bool interactive, params string[] arguments)
    {
        var exe = Executable();
        if (exe == null) return null;
        var info = new ProcessStartInfo(exe)
        {
            WorkingDirectory = Path.GetDirectoryName(exe)!,
            UseShellExecute = false, CreateNoWindow = !interactive,
            RedirectStandardOutput = !interactive, RedirectStandardError = !interactive,
            RedirectStandardInput = !interactive
        };
        // Do not inherit GH_TOKEN, GITHUB_TOKEN, GH_CONFIG_DIR, host, proxy,
        // toolchain or browser overrides from the agent or a product shell.
        var env = info.Environment;
        env.Clear();
        var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        env["SystemRoot"] = env["WINDIR"] = windows;
        env["USERPROFILE"] = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        env["APPDATA"] = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        env["LOCALAPPDATA"] = local;
        env["TEMP"] = env["TMP"] = Path.Combine(local, "Temp");
        env["PATH"] = string.Join(';', Environment.SystemDirectory, windows, info.WorkingDirectory,
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd"));
        env["GH_NO_UPDATE_NOTIFIER"] = env["GH_NO_EXTENSION_UPDATE_NOTIFIER"] = "1";
        if (!interactive)
        {
            env["GH_PROMPT_DISABLED"] = "1";
            env["GIT_TERMINAL_PROMPT"] = "0";
            env["NO_COLOR"] = "1";
        }
        foreach (var argument in arguments) info.ArgumentList.Add(argument);
        return info;
    }

    internal static ProcessStartInfo? LoginStartInfo() =>
        StartInfo(true, "auth", "login", "--web", "--hostname", "github.com");

    internal static async Task<(int Code, string Output, bool Rejected)> ReadAsync(
        ProcessStartInfo info, CancellationToken stop)
    {
        stop.ThrowIfCancellationRequested();
        using var process = Process.Start(info) ?? throw new IOException("GitHub CLI unavailable.");
        process.StandardInput.Close();
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(stop);
        deadline.CancelAfter(TimeSpan.FromSeconds(60));
        try
        {
            var output = process.StandardOutput.ReadToEndAsync(deadline.Token);
            var errors = process.StandardError.ReadToEndAsync(deadline.Token);
            await process.WaitForExitAsync(deadline.Token).ConfigureAwait(false);
            var error = await errors.ConfigureAwait(false);
            return (process.ExitCode, await output.ConfigureAwait(false), process.ExitCode == 4 ||
                error.Contains("HTTP 401", StringComparison.Ordinal) ||
                error.Contains("gh auth login", StringComparison.Ordinal));
        }
        catch (OperationCanceledException)
        {
            try { if (!process.HasExited) process.Kill(); }
            catch (Exception ex) when (ex is Win32Exception or InvalidOperationException) { }
            stop.ThrowIfCancellationRequested();
            throw new TimeoutException("GitHub CLI timed out.");
        }
    }

    internal static GitHubCliStatus Status(int code, string output, bool rejected)
    {
        if (code != 0) return new(rejected ? "unauthenticated" : "unavailable");
        try
        {
            if (output.Length > 1024) return new("unavailable");
            using var doc = JsonDocument.Parse(output);
            var user = doc.RootElement;
            if (user.ValueKind == JsonValueKind.Array && user.GetArrayLength() == 3 &&
                user[0].ValueKind == JsonValueKind.Number && user[0].TryGetInt64(out var id) && id > 0 &&
                user[1].ValueKind == JsonValueKind.String && user[1].GetString() is { } login &&
                Regex.IsMatch(login, @"\A[A-Za-z0-9][A-Za-z0-9_-]{0,99}\z") &&
                user[2].ValueEquals("User"))
                return new("authenticated", login, id);
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException) { }
        return new("unavailable");
    }

    public static async Task<GitHubCliStatus> CheckAsync(CancellationToken stop = default)
    {
        stop.ThrowIfCancellationRequested();
        try
        {
            var info = StartInfo(false, "api", "--hostname", "github.com", "user", "--jq", "[.id,.login,.type]");
            if (info == null) return new("missing");
            // Closing Setup may stop the wait while gh is refreshing a credential.
            // Let the bounded child finish instead of interrupting that refresh.
            var (code, output, rejected) = await ReadAsync(info, CancellationToken.None)
                .WaitAsync(stop).ConfigureAwait(false);
            return Status(code, output, rejected);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or TimeoutException or
            UnauthorizedAccessException or InvalidOperationException)
        {
            return new("unavailable");
        }
    }
}
