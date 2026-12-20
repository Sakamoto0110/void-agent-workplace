using System.Windows;
using System.Windows.Controls;
using System.Windows.Automation;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private readonly NewPairedChats newChats = new();
    private readonly TabItem newChatsTab = new() { Header = "New chats" };
    private CancellationTokenSource? launching;
    private bool closeAfterLaunch;
    private string? offeredWorkspace;
    private (string PairId, ClaudeFolderReport Report)? folderCheck;

    private bool CompleteWorkspace(Installation[] listing, IEnumerable<string> selected)
    {
        if (target.Type != "workspace" || !listing.Contains(target with { Expanded = false })) return false;
        var members = listing.Where(row => row.OwnerId == target.Id).ToArray();
        var roots = selected.ToHashSet(Paths);
        return members.Length > 0 && members.Length == roots.Count &&
            (target.ChildCount == 0 || target.ChildCount == members.Length) &&
            members.All(row => row.State == "resolved" && roots.Remove(row.Root));
    }

    internal void ShowNewChats() => tabs.SelectedItem = newChatsTab;

    private void AddNewChatsTab()
    {
        newChatsTab.Content = newChats;
        tabs.Items.Add(newChatsTab);
        tabs.SelectionChanged += (_, args) =>
        {
            if (args.OriginalSource == tabs)
                UpdateProjectSelection();
        };
        newChats.Create.Click += async (_, _) => await RunAsync(CreateChatsAsync);
        newChats.Reopen.Click += async (_, _) => await RunAsync(ReopenChatsAsync);
        newChats.CheckFolders.Click += async (_, _) => await RunAsync(CheckFoldersAsync);
        newChats.Stop.Click += (_, _) => launching?.Cancel();
        Closing += (_, args) =>
        {
            if (launching == null) return;
            args.Cancel = true;
            closeAfterLaunch = true;
            launching.Cancel();
            feedback.Text = "Canceling…";
        };
        Closed += (_, _) => launching?.Cancel();
    }

    private void ShowFolderCheck(string? selectedPair)
    {
        var panel = newChats.FolderCheck;
        if (folderCheck is not { } check || selectedPair != check.PairId)
        {
            panel.Visibility = Visibility.Collapsed;
            panel.IsExpanded = false;
            newChats.FolderSummary.Text = newChats.FolderDetails.Text = "";
            AutomationProperties.SetName(panel, "");
            return;
        }
        var report = check.Report;
        string summary = $"Claude folders  ·  {report.Summary}  ·  {report.Observed:HH:mm:ss}";
        if (newChats.FolderSummary.Text != summary || newChats.FolderDetails.Text != report.Details)
        {
            newChats.FolderSummary.Text = summary;
            newChats.FolderSummary.SetResourceReference(ForegroundProperty, report.Warning ? "Warning" : "Accent");
            newChats.FolderDetails.Text = report.Details;
            AutomationProperties.SetName(panel, summary);
            panel.IsExpanded = report.Warning;
        }
        panel.Visibility = Visibility.Visible;
    }

    private async Task VerifySavedWorkspaceAsync(PairedChatResult saved, Pairing pair, CancellationToken token)
    {
        if (saved.WorkspaceRoot is not { } workspace) return;
        var listing = await client.RequestAsync("list").WaitAsync(token);
        if (!Paths.Equals(workspace, target.Root) ||
            !CompleteWorkspace(listing.Items("activations").Select(Installation.From).ToArray(), pair.Projects))
            throw new InvalidOperationException("Workspace membership changed. Review the saved pairing.");
    }

    private async Task CheckFoldersAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair.Enabled: true, Launch: { } saved } row) return;
        using var cancel = new CancellationTokenSource();
        launching = cancel;
        newChats.Stop.Visibility = Visibility.Visible;
        try
        {
            folderCheck = null;
            ShowFolderCheck(null);
            feedback.Text = "Checking the saved Claude session…";
            await VerifySavedWorkspaceAsync(saved, row.Pair, cancel.Token);
            var report = await Task.Run(() => PairedChatLauncher.CheckFolders(store, target.Id, target.Root, saved, cancel.Token), cancel.Token);
            cancel.Token.ThrowIfCancellationRequested();
            folderCheck = (saved.PairId, report);
            ShowFolderCheck(saved.PairId);
            newChats.FolderCheck.IsExpanded = true;
            feedback.Text = "";
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { feedback.Text = "Folder check canceled."; }
        finally
        {
            newChats.Stop.Visibility = Visibility.Collapsed;
            launching = null;
        }
    }

    private async Task OpenSavedChatsAsync(PairedChatResult saved, string claude, CancellationToken token)
    {
        folderCheck = null;
        ShowFolderCheck(null);
        feedback.Text = "Opening saved chats and checking Claude folders…";
        var result = await Task.Run(() => PairedChatLauncher.OpenAsync(client.Runtime, target.Id, target.Root,
            saved, claude, token), token);
        folderCheck = (saved.PairId, result.Folders);
        feedback.Text = result.Chats;
    }

    private async Task CreateChatsAsync()
    {
        if (enabled.IsChecked != true)
            throw new InvalidOperationException("Allow the Bridge before creating chats.");
        if (newChats.First is not { } codex || newChats.Second is not { } claude)
            throw new InvalidOperationException("Choose a project for both chats.");
        var chosen = newChats.Selected;
        bool startAtWorkspaceRoot = newChats.AtWorkspaceRoot;
        string title = PairedChatLauncher.ChatTitle(newChats.ChatName.Text, newChats.DefaultName);
        int days = RetentionDays();
        bool keep = keepText.IsChecked == true;
        string[] roots = chosen.Select(row => row.Root).ToArray();
        using var cancel = new CancellationTokenSource();
        bool confirmed = false;
        launching = cancel;
        newChats.Stop.Visibility = Visibility.Visible;
        try
        {
            feedback.Text = "Checking projects and MCP registrations…";
            var listing = await client.RequestAsync("list").WaitAsync(cancel.Token);
            cancel.Token.ThrowIfCancellationRequested();
            var current = listing.Items("activations").Select(Installation.From).ToArray();
            // Disclosure is local UI state. It must not invalidate a workspace opened from Installed.
            bool Present(Installation row) => current.Contains(row with { Expanded = false });
            if (!Present(target) || !chosen.All(Present))
                throw new InvalidOperationException("The installation changed. Refresh installations and reopen Bridge.");
            bool fullWorkspace = CompleteWorkspace(current, roots);
            if (startAtWorkspaceRoot && !fullWorkspace)
                throw new InvalidOperationException("Workspace membership changed. Refresh and check all member folders.");
            var clients = await PairedChatLauncher.CheckClientsAsync(PackagedExecutable, client.Runtime,
                startAtWorkspaceRoot ? target.Root : codex.Root, cancel.Token);
            cancel.Token.ThrowIfCancellationRequested();
            feedback.Text = "Checking Codex and Claude Code sign-in…";
            await PairedChatLauncher.CheckSignInAsync(clients.Codex, clients.Claude, cancel.Token);
            cancel.Token.ThrowIfCancellationRequested();
            ClaudeWorkspace? prepared = null;
            if (startAtWorkspaceRoot)
            {
                feedback.Text = $"Checking the Claude environment and {roots.Length} project folders…";
                try
                {
                    prepared = await Task.Run(() => ClaudeDesktop.PrepareEnvironmentAsync(target.Root, roots, true, cancel.Token));
                }
                catch (Exception) when (!cancel.IsCancellationRequested)
                {
                    if (!ConfirmClaudeEnvironment(target.Root, roots))
                    {
                        feedback.Text = "Canceled. No chats or invitation were created.";
                        return;
                    }
                    feedback.Text = "Rechecking the saved Claude environment…";
                    try
                    {
                        prepared = await Task.Run(() => ClaudeDesktop.PrepareEnvironmentAsync(target.Root, roots, false, cancel.Token));
                    }
                    catch (Exception) when (!cancel.IsCancellationRequested)
                    {
                        throw new InvalidOperationException("Could not verify the selected Local environment and every project folder. No chats were created.");
                    }
                }
                cancel.Token.ThrowIfCancellationRequested();
                var refreshed = await client.RequestAsync("list").WaitAsync(cancel.Token);
                if (!CompleteWorkspace(refreshed.Items("activations").Select(Installation.From).ToArray(), roots))
                    throw new InvalidOperationException("Workspace membership changed. No chats were created.");
            }
            feedback.Text = prepared == null ? $"Creating “{title}” and verifying both Bridge connections…" :
                $"Verified {roots.Length} folders. Creating “{title}”… Keep Claude open and check for a Bridge approval.";
            var launch = await Task.Run(() => PairedChatLauncher.LaunchAsync(client.Runtime, target.Id, target.Root, roots,
                codex.Root, claude.Root, title, keep, days, clients.Codex, clients.Claude, PackagedExecutable,
                cancel.Token, fullWorkspace, startAtWorkspaceRoot, prepared));
            confirmed = true;
            preferredPair = launch.PairId;
            invitation.Clear();
            SelectProjects(roots);
            newChats.ChatName.Clear();
            if (!cancel.IsCancellationRequested)
            {
                bool named = true;
                if (prepared != null && launch.NativeClaude is { } native)
                {
                    feedback.Text = "Paired. Setting the Claude session name…";
                    named = await Task.Run(() => ClaudeDesktop.NameNewSessionAsync(prepared, native.DesktopId, title, cancel.Token));
                }
                await OpenSavedChatsAsync(launch, clients.Claude, cancel.Token);
                if (!named) feedback.Text += " Claude could not confirm the requested chat name.";
            }
            else feedback.Text = "Paired. Use Reopen chats to open the saved sessions.";
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            feedback.Text = confirmed ? "Pairing saved. Use Reopen chats to continue." : "Canceled.";
        }
        finally
        {
            newChats.Stop.Visibility = Visibility.Collapsed;
            launching = null;
            if (!closeAfterLaunch) await RefreshAsync();
        }
    }

    private async Task ReopenChatsAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair.Enabled: true, Launch: { } saved } row) return;
        using var cancel = new CancellationTokenSource();
        launching = cancel;
        newChats.Stop.Visibility = Visibility.Visible;
        try
        {
            feedback.Text = "Checking the saved pairing…";
            await VerifySavedWorkspaceAsync(saved, row.Pair, cancel.Token);
            var clients = await PairedChatLauncher.CheckClientsAsync(PackagedExecutable, client.Runtime, saved.CodexDirectory, cancel.Token);
            await OpenSavedChatsAsync(saved, clients.Claude, cancel.Token);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { feedback.Text = "Reopening canceled."; }
        finally
        {
            newChats.Stop.Visibility = Visibility.Collapsed;
            launching = null;
            if (!closeAfterLaunch) await RefreshAsync();
        }
    }
}
