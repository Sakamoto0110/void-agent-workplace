using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private readonly NewPairedChats newChats = new();
    private readonly TabItem newChatsTab = new() { Header = "New chats" };
    private CancellationTokenSource? launching;
    private bool closeAfterLaunch;
    private string? offeredWorkspace;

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
            feedback.Text = $"Creating “{title}” and verifying both Bridge connections…";
            var launch = await Task.Run(() => PairedChatLauncher.LaunchAsync(client.Runtime, target.Id, target.Root, roots,
                codex.Root, claude.Root, title, keep, days, clients.Codex, clients.Claude, PackagedExecutable,
                cancel.Token, fullWorkspace, startAtWorkspaceRoot));
            confirmed = true;
            preferredPair = launch.PairId;
            invitation.Clear();
            SelectProjects(roots);
            newChats.ChatName.Clear();
            feedback.Text = "Pair confirmed. Opening both chats and checking session folders…";
            if (!cancel.IsCancellationRequested)
                feedback.Text = await Task.Run(() => PairedChatLauncher.OpenAsync(client.Runtime, target.Id, target.Root, launch, clients.Claude, cancel.Token));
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
            if (saved.WorkspaceRoot is { } workspace)
            {
                var listing = await client.RequestAsync("list").WaitAsync(cancel.Token);
                if (!Paths.Equals(workspace, target.Root) ||
                    !CompleteWorkspace(listing.Items("activations").Select(Installation.From).ToArray(), row.Pair.Projects))
                    throw new InvalidOperationException("Workspace membership changed. Review the saved pairing.");
            }
            var clients = await PairedChatLauncher.CheckClientsAsync(PackagedExecutable, client.Runtime, saved.CodexDirectory, cancel.Token);
            string result = await Task.Run(() => PairedChatLauncher.OpenAsync(client.Runtime, target.Id, target.Root,
                saved, clients.Claude, cancel.Token), cancel.Token);
            feedback.Text = $"{result} Reopening saved chats does not start a listener. Ask either chat to listen when needed.";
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
