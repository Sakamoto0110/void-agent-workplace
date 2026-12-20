using System.Diagnostics;
using System.IO;
using System.Text.Json.Nodes;
using Microsoft.Win32;
using Vaw.Bridge;

namespace Vaw.Setup;

internal static class PairedChatLauncher
{
    internal static async Task<(string Codex, string Claude)> CheckClientsAsync(string bridge, string runtime, string codexRoot,
        CancellationToken token = default)
    {
        token.ThrowIfCancellationRequested();
        if (!File.Exists(bridge)) throw new InvalidOperationException("The packaged VAW Bridge is missing.");
        foreach (string scheme in new[] { "codex", "claude" })
        {
            using var key = Registry.ClassesRoot.OpenSubKey(scheme);
            if (key?.GetValue("URL Protocol") is null)
                throw new InvalidOperationException($"Install the {scheme} desktop app and enable its links first.");
        }

        async Task<string> RequireAsync(string role)
        {
            token.ThrowIfCancellationRequested();
            var control = new McpClientControl(role, bridge, runtime);
            string exe = control.FindCli() ?? throw new InvalidOperationException($"Install the {role} CLI first.");
            var status = await (role == "codex" ? control.ReadCodexAsync(exe, codexRoot) : control.ReadAsync()).WaitAsync(token);
            if (status != McpClientStatus.Registered)
                throw new InvalidOperationException($"Check {role} in MCP clients before creating chats ({status}).");
            if (control.RegisteredLauncher is not { } registered ||
                !Path.GetFullPath(registered).Equals(Path.GetFullPath(bridge), StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException($"Update the {role} registration to the current VAW Bridge before opening chats.");
            return exe;
        }

        return (await RequireAsync("codex"), await RequireAsync("claude"));
    }

    internal static string ChatTitle(string title, string fallback)
    {
        title = string.IsNullOrWhiteSpace(title) ? fallback : title.Trim();
        if (title.Length is 0 or > 100 || title.Any(char.IsControl) || title.StartsWith('-'))
            throw new InvalidOperationException("Use a single line of up to 100 characters without a leading dash.");
        return title;
    }

    // A registered server only describes the transport. Check both accounts
    // before issuing a shared invitation or spending the first model turn.
    internal static async Task CheckSignInAsync(string codex, string claude, CancellationToken token = default)
    {
        token.ThrowIfCancellationRequested();
        var limit = TimeSpan.FromSeconds(15);
        var folder = Path.GetTempPath();
        var status = await VawClient.RunAsync(claude, ["auth", "status", "--json"], folder, timeout: limit).WaitAsync(token);
        bool signedIn = false;
        try
        {
            signedIn = status.ExitCode == 0 && JsonNode.Parse(status.Output) is JsonObject report &&
                report["loggedIn"] is JsonValue value && value.TryGetValue<bool>(out var ok) && ok;
        }
        catch (System.Text.Json.JsonException) { }
        if (!signedIn)
            throw new InvalidOperationException("Check Claude Code sign-in. Run claude auth login in a terminal, then try again. No chats were created.");
        token.ThrowIfCancellationRequested();
        var codexStatus = await VawClient.RunAsync(codex, ["login", "status"], folder, timeout: limit).WaitAsync(token);
        if (codexStatus.ExitCode != 0)
            throw new InvalidOperationException("Check Codex sign-in. Run codex login in a terminal, then try again. No chats were created.");
    }

    internal static Task<PairedChatResult> LaunchAsync(string runtime, string scope, string scopeRoot, string[] roots,
        string codexRoot, string claudeRoot, string title, bool keepText, int days, string codexExe, string claudeExe,
        string bridgeExe, CancellationToken token, bool fullWorkspace, bool startAtWorkspaceRoot, ClaudeWorkspace? prepared)
    {
        token.ThrowIfCancellationRequested();
        if (startAtWorkspaceRoot != (prepared != null))
            throw new InvalidOperationException("Verify the workspace environment before creating chats.");
        if (prepared != null) ClaudeDesktop.VerifyEnvironment(prepared, scopeRoot, roots);
        return LaunchCoreAsync(runtime, scope, scopeRoot, roots, codexRoot, claudeRoot, title, keepText,
            days, codexExe, claudeExe, bridgeExe, token, fullWorkspace, startAtWorkspaceRoot, prepared);
    }

    private static async Task<PairedChatResult> LaunchCoreAsync(string runtime, string scope, string scopeRoot, string[] roots,
        string codexRoot, string claudeRoot, string title, bool keepText, int days, string codexExe, string claudeExe,
        string bridgeExe, CancellationToken token, bool fullWorkspace, bool startAtWorkspaceRoot, ClaudeWorkspace? prepared)
    {
        title = ChatTitle(title, scope);
        roots = roots.ToArray();
        if (!roots.Contains(codexRoot, StringComparer.OrdinalIgnoreCase) || !roots.Contains(claudeRoot, StringComparer.OrdinalIgnoreCase))
            throw new InvalidOperationException("Select a repository from this pairing for each chat.");
        if (startAtWorkspaceRoot && (!fullWorkspace || roots.Contains(scopeRoot, StringComparer.OrdinalIgnoreCase) ||
            !Path.IsPathFullyQualified(scopeRoot) || !Directory.Exists(scopeRoot)))
            throw new InvalidOperationException("Starting at the workspace root requires every registered repository.");
        string? workspace = startAtWorkspaceRoot ? scopeRoot : null;
        token.ThrowIfCancellationRequested();
        var store = new BridgeStore(runtime);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromMinutes(4));
        var invitation = await store.LaunchInvitationAsync(scope, scopeRoot, roots, keepText, days, timeout.Token);
        string stage = "Codex";
        Guid created = Guid.Empty;
        try
        {
            timeout.Token.ThrowIfCancellationRequested();
            Guid thread = await CodexPairedChat.CreateAsync(codexExe, codexRoot, roots,
                fullWorkspace ? scopeRoot : null, title, invitation.Code, timeout.Token, workspace, id => created = id);
            if (thread == Guid.Empty) throw new InvalidOperationException();
            stage = "Codex Bridge connection";
            store.CheckFirstJoin(scope, scopeRoot, invitation.Id, thread, codexRoot, timeout.Token);

            timeout.Token.ThrowIfCancellationRequested();
            stage = "Claude Code";
            Guid session = Guid.NewGuid();
            string prompt = Prompt(ConnectionArgs(session.ToString(), claudeRoot, invitation.Code));
            NativeClaudeSession? native = null;
            if (prepared == null)
                await ClaudePairedChat.CreateAsync(claudeExe, workspace ?? claudeRoot, roots, title, session,
                    prompt, bridgeExe, runtime, timeout.Token);
            else
            {
                stage = "Claude Desktop environment and folder verification";
                native = await ClaudeDesktop.StartInEnvironmentAsync(prepared, prompt,
                    () => store.HasClaudeJoin(invitation.Id, session, claudeRoot), timeout.Token);
            }
            timeout.Token.ThrowIfCancellationRequested();
            stage = "Bridge verification";
            var launch = new PairedChatResult(invitation.Id, thread, session, title, codexRoot, claudeRoot)
            {
                WorkspaceRoot = workspace, NativeClaude = native
            };
            store.ConfirmLaunch(scope, scopeRoot, roots, launch, timeout.Token);
            return launch;
        }
        catch (Exception)
        {
            bool canceled = token.IsCancellationRequested;
            string cleanup = "";
            bool revoked = false;
            try { store.Revoke(scope, invitation.Id); revoked = true; }
            catch (Exception) { /* Still clean up this attempt's new thread on explicit cancellation. */ }
            if (canceled && created != Guid.Empty)
            {
                timeout.Cancel();
                cleanup = await CodexPairedChat.DeleteCanceledAsync(codexExe, workspace ?? codexRoot, created)
                    ? " The new Codex chat was deleted." : $" Could not confirm deletion of Codex chat {created:D}.";
            }
            if (!revoked)
                throw new InvalidOperationException($"Could not confirm revocation. Check pairing {invitation.Id[..8]} in Bridge." + cleanup);
            if (canceled)
                throw new InvalidOperationException("Canceled. The new pairing was revoked." + cleanup);
            string reason = timeout.IsCancellationRequested ? "Timed out" : "Failed";
            throw new InvalidOperationException($"{reason} during {stage}. The new pairing was revoked. " +
                "Created chats may remain in history. Check client sign-in, project trust and MCP access before trying again.");
        }
        finally { if (created != Guid.Empty) CodexPairedChat.Release(created); }
    }

    internal static JsonObject ConnectionArgs(string chat, string worktree, string code) =>
        new() { ["chat"] = chat, ["worktree"] = worktree, ["code"] = code };

    internal static string Prompt(JsonObject arguments) =>
        $"""
        Initialize this new VAW chat. Call only the vaw_bridge MCP tool bridge_connect once, with these exact JSON arguments:
        {arguments.ToJsonString()}
        Stop after the call. Report connected or the error briefly. Do not repeat the code, inspect files, run commands or start work.
        In the desktop app, reconnect only when needed with the same chat UUID and worktree and an empty code.
        Use scope.id for the shared project or workspace, and scope.repositories for the authorized set.
        The worktree identifies your Git checkout for the Bridge. Your chat can start in the parent workspace instead.
        A wait timeout does not close the pairing. For a pending request use bridge_wait with the original requestId.
        Keep listening only while the user requests it. Use bridge_leave when the user asks to end the pairing for both chats.
        """;

    internal sealed record OpenResult(string Chats, ClaudeFolderReport Folders);

    private static string[] SessionFolders(PairedChatResult launch, string[] roots) =>
        launch.WorkspaceRoot is { } workspace ? [workspace, .. roots] : roots;

    internal static ClaudeFolderReport CheckFolders(BridgeStore store, string scope, string scopeRoot,
        PairedChatResult launch, CancellationToken token)
    {
        var roots = store.CheckReopen(scope, scopeRoot, launch, token);
        token.ThrowIfCancellationRequested();
        if (launch.NativeClaude is { } native)
            return ClaudeSessionFolders.InspectNative(native.DesktopId, native.CliId, launch.ClaudeDirectory, roots, native.EnvironmentId);
        return ClaudeSessionFolders.Inspect(launch.ClaudeSession, launch.ClaudeDirectory, SessionFolders(launch, roots));
    }

    internal static async Task<OpenResult> OpenAsync(string runtime, string scope, string scopeRoot, PairedChatResult launch,
        string claudeExe, CancellationToken token = default)
    {
        token.ThrowIfCancellationRequested();
        var store = new BridgeStore(runtime);
        store.RequireAvailable(scope, scopeRoot, launch.PairId);
        var roots = store.CheckReopen(scope, scopeRoot, launch, token);
        void CheckAccess()
        {
            if (!roots.ToHashSet(StringComparer.OrdinalIgnoreCase).SetEquals(store.CheckReopen(scope, scopeRoot, launch, token)))
                throw new InvalidOperationException("The pairing changed during handoff.");
        }
        token.ThrowIfCancellationRequested();
        var failures = new List<string>();
        try
        {
            using var opened = Process.Start(new ProcessStartInfo($"codex://threads/{launch.CodexThread:D}") { UseShellExecute = true });
        }
        catch (Exception) { failures.Add("Codex"); }
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(TimeSpan.FromSeconds(30));
            if (launch.NativeClaude is { } native)
            {
                CheckAccess();
                if (ClaudeSessionFolders.VerifyNative(native.DesktopId, launch.ClaudeDirectory, roots, native.EnvironmentId) != native.CliId)
                    throw new InvalidOperationException("The saved Claude session or its folders changed.");
                if (ClaudeDesktop.FindSession(native.DesktopId) == null)
                {
                    await ClaudePairedChat.OpenAsync(claudeExe, launch.ClaudeDirectory, native.CliId, timeout.Token);
                    // Desktop can assign a different ID to a CLI handoff. Never
                    // treat a second session as the originally paired one.
                    while (ClaudeDesktop.FindSession(native.DesktopId) == null)
                        await Task.Delay(400, timeout.Token);
                }
            }
            else if (ClaudeDesktop.FindSession(launch.ClaudeSession) == null)
                await ClaudePairedChat.OpenAsync(claudeExe, launch.ClaudeDirectory, launch.ClaudeSession, timeout.Token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
        catch (Exception) { failures.Add("Claude"); }
        ClaudeFolderReport report;
        if (launch.NativeClaude is { } identity)
            report = ClaudeSessionFolders.InspectNative(identity.DesktopId, identity.CliId, launch.ClaudeDirectory, roots, identity.EnvironmentId);
        else if (failures.Contains("Claude"))
            report = new("Check skipped", "Claude Desktop did not confirm the handoff. Use Check folders to inspect the saved session.", true);
        else
        {
            var folders = SessionFolders(launch, roots);
            try
            {
                report = await ClaudeDesktop.EnsureFoldersAsync(launch.ClaudeSession, launch.ClaudeDirectory, folders, CheckAccess, token);
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
            catch (Exception)
            {
                report = new("Folder check incomplete", "Check Claude Desktop for open dialogs or a busy chat, then use Check folders.", true);
            }
        }
        string message = failures.Count == 0 ? "Sent both chats to the desktop apps."
            : $"Could not confirm opening {string.Join(" and ", failures)}. Check the apps and use Reopen chats.";
        return new(message, report);
    }
}
