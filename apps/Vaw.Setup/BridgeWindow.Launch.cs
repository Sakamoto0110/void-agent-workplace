using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private readonly NewPairedChats newChats = new();
    private readonly TabItem newChatsTab = new() { Header = "New chats" };
    private CancellationTokenSource? launching;

    internal void ShowNewChats() => tabs.SelectedItem = newChatsTab;

    private void AddNewChatsTab()
    {
        newChatsTab.Content = newChats;
        tabs.Items.Add(newChatsTab);
        tabs.SelectionChanged += (_, args) =>
        {
            if (args.OriginalSource == tabs)
                sendPing.Visibility = newChatsTab.IsSelected ? Visibility.Collapsed : Visibility.Visible;
        };
        newChats.Create.Click += async (_, _) => await RunAsync(CreateChatsAsync);
        newChats.Reopen.Click += async (_, _) => await RunAsync(ReopenChatsAsync);
        newChats.Stop.Click += (_, _) => launching?.Cancel();
        Closing += (_, args) =>
        {
            if (launching == null) return;
            args.Cancel = true;
            launching.Cancel();
            feedback.Text = "Canceling the new pairing…";
        };
        Closed += (_, _) => launching?.Cancel();
    }

    private async Task CreateChatsAsync()
    {
        if (enabled.IsChecked != true)
            throw new InvalidOperationException("Enable Bridge in Connection before creating chats.");
        if (newChats.First is not { } codex || newChats.Second is not { } claude)
            throw new InvalidOperationException("Choose a project for both chats.");
        var chosen = newChats.Selected;
        string title = PairedChatLauncher.ChatTitle(newChats.ChatName.Text, newChats.DefaultName);
        if (!int.TryParse(retention.Text, out int days)) throw new InvalidOperationException("Check retention days in Connection.");
        bool keep = keepText.IsChecked == true;
        string[] roots = chosen.Select(row => row.Root).ToArray();
        using var cancel = new CancellationTokenSource();
        launching = cancel;
        newChats.Stop.Visibility = Visibility.Visible;
        try
        {
            feedback.Text = "Checking projects and MCP registrations…";
            var listing = await client.RequestAsync("list");
            var current = listing.Items("activations").Select(Installation.From).ToArray();
            // Disclosure is local UI state. It must not invalidate a workspace opened from Installed.
            bool Present(Installation row) => current.Contains(row with { Expanded = false });
            if (!Present(target) || !chosen.All(Present))
                throw new InvalidOperationException("The installation changed. Refresh installations and reopen Bridge.");
            var clients = await PairedChatLauncher.CheckClientsAsync(PackagedExecutable, client.Runtime, codex.Root);
            cancel.Token.ThrowIfCancellationRequested();
            feedback.Text = "Checking Codex and Claude Code sign-in…";
            await PairedChatLauncher.CheckSignInAsync(clients.Codex, clients.Claude);
            cancel.Token.ThrowIfCancellationRequested();
            feedback.Text = $"Creating “{title}” and verifying both Bridge connections…";
            var launch = await Task.Run(() => PairedChatLauncher.LaunchAsync(client.Runtime, target.Id, target.Root, roots,
                codex.Root, claude.Root, title, keep, days, clients.Codex, clients.Claude, PackagedExecutable, cancel.Token));
            newChats.Stop.Visibility = Visibility.Collapsed;
            preferredPair = launch.PairId;
            invitation.Clear();
            SelectProjects(roots);
            newChats.ChatName.Clear();
            feedback.Text = "Pair confirmed. Opening both chats…";
            if (!cancel.IsCancellationRequested)
                feedback.Text = await Task.Run(() => PairedChatLauncher.OpenAsync(launch, clients.Claude));
            else feedback.Text = "Paired. Use Reopen chats to open the saved sessions.";
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested) { feedback.Text = "Canceled."; }
        finally
        {
            newChats.Stop.Visibility = Visibility.Collapsed;
            launching = null;
            await RefreshAsync();
        }
    }

    private async Task ReopenChatsAsync()
    {
        if (pairs.SelectedItem is not PairRow { Launch: { } saved }) return;
        feedback.Text = "Checking the saved pairing…";
        var current = await Task.Run(() => store.LaunchedChats(store.List(target.Id, target.Root)));
        if (current.GetValueOrDefault(saved.PairId) != saved)
            throw new InvalidOperationException("The pairing changed or is no longer available.");
        var clients = await PairedChatLauncher.CheckClientsAsync(PackagedExecutable, client.Runtime, saved.CodexRoot);
        feedback.Text = await Task.Run(() => PairedChatLauncher.OpenAsync(saved, clients.Claude));
    }
}
