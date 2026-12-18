using System.IO;
using System.IO.Compression;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow : Window
{
    private readonly VawClient client;
    private readonly Installation target;
    private readonly BridgeStore store;
    private readonly ListBox projects = new() { Height = 85 };
    private readonly ListBox pairs = new() { DisplayMemberPath = nameof(PairRow.Label) };
    private readonly ListHeightGrip pairGrip = new();
    private readonly ListBox claudeChats = new() { Height = 72, DisplayMemberPath = nameof(ClaudeChat.Label) };
    private readonly TextBlock state = new() { Margin = new Thickness(0, 5, 0, 6) };
    private readonly TextBlock feedback = new() { Margin = new Thickness(0, 8, 0, 0) };
    private readonly TextBox invitation = new() { IsReadOnly = true };
    private readonly TextBox retention = new() { Text = "30", Width = 55 };
    private readonly CheckBox keepText = new() { Content = "Keep message text in history" };
    private readonly CheckBox enabled = new() { Content = "Enable Claude ↔ Codex for this installation" };
    private readonly TextBox messages = Dialogs.Readout("");
    private readonly BridgeDiagnostics diagnostics = new();
    private readonly McpControlPanel mcpControl;
    private readonly TabControl tabs = new();
    private readonly TabItem diagnosticsTab = new() { Header = "Diagnostics" };
    private readonly Button sendPing;
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(4) };
    private bool refreshing;
    private bool working;
    private string? requestedMember;
    private string lastSnapshot = "";
    private string? preferredPair;
    private string? testId;
    private string? testPair;
    private static readonly string PackagedExecutable = Path.Combine(AppContext.BaseDirectory, "bridge", "Vaw.Bridge.exe");

    public BridgeWindow(Window owner, VawClient client, Installation target)
    {
        this.client = client;
        this.target = target;
        store = new BridgeStore(client.Runtime);
        mcpControl = new McpControlPanel(this, PackagedExecutable, client.Runtime,
            () => WriteExtensionAsync(this, client.Runtime), () => tabs.SelectedItem = diagnosticsTab);
        Owner = owner;
        Title = $"{target.Id} · Claude ↔ Codex";
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Width = 855;
        Height = 785;
        MinHeight = 525;
        MinWidth = 650;
        FontSize = 14;
        Style = (Style)owner.FindResource(typeof(Window));
        sendPing = Button("Send ping", () => RunAsync(SendDesktopPingAsync));
        sendPing.IsEnabled = false;

        var layout = new DockPanel { Margin = new Thickness(21) };
        var header = new StackPanel();
        header.Children.Add(new TextBlock { Text = "Claude ↔ Codex", FontSize = 25, FontWeight = FontWeights.SemiBold });
        header.Children.Add(new TextBlock { Text = target.Root, Margin = new Thickness(0, 3, 0, 9),
            Style = (Style)FindResource("MutedText") });
        header.Children.Add(new TextBlock { Text = "Linked conversations", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 5) });
        header.Children.Add(pairs);
        var statusRow = new DockPanel();
        pairGrip.Attach(64, 78, pairs);
        AutomationProperties.SetName(pairGrip, "Resize linked conversations");
        pairGrip.SetBinding(VisibilityProperty, new Binding(nameof(Visibility)) { Source = pairs });
        DockPanel.SetDock(pairGrip, Dock.Right);
        statusRow.Children.Add(pairGrip);
        statusRow.Children.Add(state);
        header.Children.Add(statusRow);
        DockPanel.SetDock(header, Dock.Top);
        layout.Children.Add(header);
        var footer = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
        DockPanel.SetDock(sendPing, Dock.Right);
        footer.Children.Add(sendPing);
        footer.Children.Add(feedback);
        DockPanel.SetDock(footer, Dock.Bottom);
        layout.Children.Add(footer);

        // Keep space for the tabs, a scrollable form and the chat action bar.
        void LimitConversations(object sender, SizeChangedEventArgs args)
        {
            double chrome = header.Children.OfType<FrameworkElement>().Where(child => child != pairs)
                .Sum(child => child.DesiredSize.Height);
            pairGrip.SetLimit(layout.ActualHeight - chrome - footer.DesiredSize.Height - 210);
        }
        layout.SizeChanged += LimitConversations;
        header.SizeChanged += LimitConversations;
        footer.SizeChanged += LimitConversations;

        var root = new StackPanel { Margin = new Thickness(0, 0, 5, 0) };
        root.Children.Add(enabled);
        enabled.Click += async (_, _) => await RunAsync(async () =>
        {
            bool allow = enabled.IsChecked == true;
            await Task.Run(() => store.SetEnabled(target.Id, target.Root, allow));
            await RefreshAsync();
        });

        AddProjectPicker(root);
        var preferences = new WrapPanel { Margin = new Thickness(0, 8, 0, 0) };
        preferences.Children.Add(keepText);
        preferences.Children.Add(new TextBlock { Text = "Retention days", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 5) });
        preferences.Children.Add(retention);
        root.Children.Add(preferences);
        var desktop = new StackPanel { Margin = new Thickness(0, 5, 0, 8) };
        desktop.Children.Add(new TextBlock { Text = "Claude Desktop conversation", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 5) });
        AutomationProperties.SetName(claudeChats, "Claude conversation destination");
        var destinations = new Style(typeof(ListBoxItem), (Style?)owner.TryFindResource(typeof(ListBoxItem)));
        destinations.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding(nameof(ClaudeChat.Label))));
        destinations.Setters.Add(new Setter(AutomationProperties.AutomationIdProperty, new Binding(nameof(ClaudeChat.Conversation))));
        claudeChats.ItemContainerStyle = destinations;
        desktop.Children.Add(claudeChats);
        var desktopActions = new WrapPanel { Margin = new Thickness(0, 6, 0, 0) };
        desktopActions.Children.Add(Button("Find open Claude chats", () => RunAsync(DiscoverClaudeAsync)));
        var link = Button("Link and test selected chat", () => RunAsync(LinkClaudeAndTestAsync));
        link.IsEnabled = false;
        claudeChats.SelectionChanged += (_, _) => link.IsEnabled = claudeChats.SelectedItem is ClaudeChat;
        desktopActions.Children.Add(link);
        desktop.Children.Add(desktopActions);
        root.Children.Add(desktop);

        var manual = new Expander { Header = "Manual pairing" };
        var manualPanel = new StackPanel();
        manualPanel.Children.Add(Button("Create invitation", () => RunAsync(CreatePairAsync)));
        manualPanel.Children.Add(invitation);
        manualPanel.Children.Add(new TextBlock { Text = "Paste the invitation in the two existing chats you want to link.", Margin = new Thickness(0, 0, 0, 6) });
        manualPanel.Children.Add(Button("Copy chat invitation", () => RunAsync(CopyInvitationAsync)));
        manualPanel.Children.Add(Button("Copy round-trip test", () => RunAsync(CopyTestAsync)));
        manual.Content = manualPanel;
        root.Children.Add(manual);

        var actions = new WrapPanel();
        actions.Children.Add(Button("End pairing", () => RunAsync(EndPairAsync)));
        actions.Children.Add(Button("Save SQLite snapshot", () => RunAsync(SnapshotAsync)));
        actions.Children.Add(Button("Refresh", () => RunAsync(RefreshAsync)));
        root.Children.Add(actions);
        messages.Height = 150;
        root.Children.Add(messages);
        tabs.Items.Add(new TabItem
        {
            Header = "Connection",
            Content = new ScrollViewer { Content = root, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }
        });
        AddNewChatsTab();
        diagnosticsTab.Content = diagnostics;
        tabs.Items.Add(new TabItem { Header = "MCP clients", Content = mcpControl });
        tabs.Items.Add(diagnosticsTab);
        layout.Children.Add(tabs);
        Content = layout;

        pairs.SelectionChanged += async (_, _) =>
        {
            if (!refreshing)
            {
                var selected = pairs.SelectedItem as PairRow;
                preferredPair = selected?.Pair.Id;
                invitation.Clear();
                if (selected != null) SelectProjects(selected.Pair.Projects);
                await RunAsync(RefreshAsync);
            }
        };
        Loaded += async (_, _) =>
        {
            await RunAsync(LoadAsync);
            clock.Start();
        };
        Closed += (_, _) => clock.Stop();
        clock.Tick += async (_, _) =>
        {
            if (working) return;
            try { await RefreshAsync(); }
            catch (Exception e) { state.Text = e.GetBaseException().Message; }
        };
    }

    internal static McpControlPanel CreateStandalone(Window owner, VawClient client) =>
        new(owner, PackagedExecutable, client.Runtime, () => WriteExtensionAsync(owner, client.Runtime));

    private static Button Button(string label, Func<Task> action)
    {
        var button = new Button { Content = label };
        button.Click += async (_, _) => await action();
        return button;
    }

    private async Task RunAsync(Func<Task> action)
    {
        if (working) return;
        working = true;
        projects.IsEnabled = pairs.IsEnabled = access.IsEnabled = enabled.IsEnabled = false;
        newChats.Form.IsEnabled = newChats.Reopen.IsEnabled = false;
        newChats.Create.IsEnabled = false;
        UpdateProjectSelection();
        try { await action(); }
        catch (Exception e)
        {
            feedback.Text = e.GetBaseException().Message;
            MessageBox.Show(this, feedback.Text, "VAW Bridge", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally
        {
            working = false;
            projects.IsEnabled = pairs.IsEnabled = access.IsEnabled = enabled.IsEnabled = true;
            newChats.Form.IsEnabled = newChats.Reopen.IsEnabled = true;
            newChats.UpdateSelection();
            UpdateProjectSelection();
            if (requestedMember != null && projects.ItemsSource != null) SelectMember(requestedMember);
        }
    }

    internal void SelectMember(string root)
    {
        if (working || projects.ItemsSource == null)
        {
            requestedMember = root;
            return;
        }
        requestedMember = null;
        if (newChats.Codex.Items.OfType<Installation>().FirstOrDefault(item => Paths.Equals(item.Root, root)) is { } member)
            newChats.Codex.SelectedItem = member;
        var linked = pairs.Items.OfType<PairRow>().FirstOrDefault(row => row.LinkedTo(root));
        if (!SelectProjects(linked?.Pair.Projects ?? [root])) return;
        projects.ScrollIntoView(projects.Items.OfType<string>().First(path => Paths.Equals(path, root)));
        if (linked != null)
        {
            pairs.SelectedItem = linked;
            pairs.ScrollIntoView(linked);
        }
    }

    private async Task LoadAsync()
    {
        Installation[] choices = [target];
        if (target.Type == "workspace")
        {
            var listing = await client.RequestAsync("list");
            choices = listing.Items("activations").Select(Installation.From)
                .Where(row => row.OwnerId == target.Id && row.State == "resolved").ToArray();
            SetWorkspaceProjects(choices.Select(row => row.Root).ToArray());
        }
        else projects.ItemsSource = new[] { target.Root };
        newChats.SetProjects(choices, requestedMember);
        if (requestedMember == null && projects.Items.Count > 0) projects.SelectedIndex = 0;
        await RefreshAsync();
        if (requestedMember == null && pairs.SelectedItem is PairRow { Pair.Enabled: true } existing)
            SelectProjects(existing.Pair.Projects);
    }

    private async Task CreatePairAsync()
    {
        var invite = await CreateInvitationAsync(SelectedProjects());
        preferredPair = invite.Id;
        invitation.Text = invite.Code;
        feedback.Text = "Invitation is valid for 15 minutes. Each role can join once.";
        await RefreshAsync();
    }

    private Task<Invitation> CreateInvitationAsync(IReadOnlyList<string> roots)
    {
        if (!int.TryParse(retention.Text, out int days)) throw new InvalidOperationException("Enter retention in whole days.");
        return roots.Count == 1
            ? store.CreatePairAsync(target.Id, target.Root, roots[0], keepText.IsChecked == true, days)
            : store.CreateWorkspacePairAsync(target.Id, target.Root, roots, keepText.IsChecked == true, days);
    }

    private async Task DiscoverClaudeAsync()
    {
        string? selected = (claudeChats.SelectedItem as ClaudeChat)?.Conversation;
        var candidates = await Task.Run(ClaudeDesktop.Discover);
        claudeChats.ItemsSource = candidates;
        claudeChats.SelectedItem = candidates.FirstOrDefault(chat => chat.Conversation == selected);
        feedback.Text = candidates.Count == 0
            ? "Open the desired conversation in Claude Desktop, then search again."
            : "Select the Claude conversation that should receive the invitation.";
    }

    private async Task LinkClaudeAndTestAsync()
    {
        if (claudeChats.SelectedItem is not ClaudeChat chat)
            throw new InvalidOperationException("Select an open Claude Desktop conversation.");
        var roots = SelectedProjects();
        await Task.Run(() => ClaudeDesktop.CheckReady(chat));
        if (pairs.SelectedItem is PairRow { Pair: { Enabled: true, Claude: not null } current } &&
            SameProjects(current.Projects, roots) &&
            await Task.Run(() => store.GetDesktopLink(target.Id, current.Id)) is { } existing &&
            existing.Conversation == chat.Conversation)
        {
            await SendDesktopPingAsync();
            return;
        }
        Invitation invite = await CreateInvitationAsync(roots);
        var link = new DesktopLink(chat.Conversation, Guid.NewGuid());
        try
        {
            Guid request = await Task.Run(() => store.QueueDesktopProbe(target.Id, target.Root, invite.Id, link));
            string prompt = SetupPrompt(link.Chat, roots, request, invite.Code);
            bool submitted = await Task.Run(() => ClaudeDesktop.Send(chat, prompt));
            preferredPair = invite.Id;
            invitation.Text = invite.Code;
            feedback.Text = submitted ? $"Invitation sent to {chat.Title}."
                : $"Claude Desktop reported an uncertain submission for {chat.Title}. Check Diagnostics before retrying.";
        }
        catch
        {
            await Task.Run(() => store.Revoke(target.Id, invite.Id));
            throw;
        }
        tabs.SelectedItem = diagnosticsTab;
        await RefreshAsync();
    }

    private async Task SendDesktopPingAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair: { Enabled: true, Claude: not null } pair })
            throw new InvalidOperationException("Select an active pairing with a linked Claude chat.");
        if (!SameProjects(pair.Projects, SelectedProjects()))
            throw new InvalidOperationException("Select the repositories in this pairing before sending a ping.");
        Guid request = await Task.Run(() => store.QueueDesktopProbe(target.Id, target.Root, pair.Id));
        DesktopLink? link = await Task.Run(() => store.GetDesktopLink(target.Id, pair.Id));
        feedback.Text = "Ping queued. Diagnostics shows when Claude receives it.";
        if (link is not null)
        {
            ClaudeChat? open = (await Task.Run(ClaudeDesktop.Discover)).FirstOrDefault(chat => chat.Conversation == link.Conversation);
            if (open is not null)
            {
                try
                {
                    bool submitted = await Task.Run(() => ClaudeDesktop.Send(open, SetupPrompt(link.Chat, pair.Projects, request, null)));
                    feedback.Text = submitted ? $"Ping queued. Asked {open.Title} to listen."
                        : "Ping queued. Claude Desktop reported an uncertain prompt submission.";
                }
                catch (Exception error) when (error is InvalidOperationException or System.Windows.Automation.ElementNotAvailableException
                    or System.Runtime.InteropServices.COMException)
                {
                    feedback.Text = $"Ping queued. {error.Message}";
                }
            }
        }
        tabs.SelectedItem = diagnosticsTab;
        await RefreshAsync();
    }

    private static string SetupPrompt(Guid chat, IReadOnlyList<string> roots, Guid request, string? code)
    {
        string invitation = code is null ? "with an empty code" : $"with invitation code {code}";
        string worktree = roots.Count == 1 ? $"worktree {roots[0]}" : CheckoutInstruction(roots);
        return $"VAW Setup connection test. Use the VAW Bridge MCP (vaw_bridge or vaw-bridge) bridge_connect {invitation}, " +
            $"chat UUID {chat:D}, and {worktree}. Call bridge_wait with that chat UUID. " +
            $"Use bridge_reply with exactly ACK only for request {request:D} from VAW Setup. Keep project files untouched.";
    }

    private static string CheckoutInstruction(IReadOnlyList<string> roots) =>
        "the absolute path of this chat's own Git checkout as worktree. Each chat can use a different repository. " +
        $"The allowed repository roots are {string.Join(" | ", roots)}. " +
        "Use the checkout already open in this chat. If unsure, ask the user before connecting. Do not try each path";

    private static string ChatInvitation(string code, IReadOnlyList<string> roots)
    {
        string checkout = roots.Count == 1 ? $"the absolute path to this chat's Git checkout of {roots[0]}" : CheckoutInstruction(roots);
        return $"Use the VAW MCP tool bridge_connect in this conversation with invitation code {code}, " +
            $"a UUID unique to this conversation, and {checkout}. " +
            "Keep the UUID for this conversation, then use bridge_wait to listen if asked.";
    }

    private Task CopyInvitationAsync()
    {
        var roots = SelectedProjects();
        if (string.IsNullOrWhiteSpace(invitation.Text) ||
            pairs.SelectedItem is not PairRow { Pair: { Enabled: true } pair } ||
            pair.Id != preferredPair || !SameProjects(pair.Projects, roots))
            throw new InvalidOperationException("Create an invitation for the selected repositories first.");
        Clipboard.SetText(ChatInvitation(invitation.Text, roots));
        feedback.Text = "Invitation copied.";
        return Task.CompletedTask;
    }

    private Task CopyTestAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair: { Enabled: true, Codex: not null, Claude: not null } pair })
            throw new InvalidOperationException("Select a pairing with two linked chats.");
        if (!SameProjects(pair.Projects, SelectedProjects()))
            throw new InvalidOperationException("Select the repositories in this pairing before copying the test.");
        testId = Guid.NewGuid().ToString();
        testPair = pair.Id;
        Clipboard.SetText($"Using our current VAW Bridge pairing, call bridge_ask with request UUID {testId}. " +
            $"Send exactly: VAW test {testId}. Reply with the response you actually receive. " +
            "The Claude chat can use bridge_wait and bridge_reply to answer.");
        feedback.Text = "Paste the test request in the linked Codex chat. Ask the selected Claude chat to listen.";
        return Task.CompletedTask;
    }

    private async Task EndPairAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair: var pair }) return;
        if (MessageBox.Show(this, "End this bridge pairing?", "End pairing", MessageBoxButton.OKCancel,
            MessageBoxImage.Question) != MessageBoxResult.OK) return;
        await Task.Run(() => store.Revoke(target.Id, pair.Id));
        invitation.Clear();
        feedback.Text = "Pairing ended.";
        await RefreshAsync();
    }

    private async Task SnapshotAsync()
    {
        string result = await Task.Run(store.Snapshot);
        feedback.Text = "SQLite snapshot saved inside the VAW repository: " + result;
    }

    private async Task RefreshAsync()
    {
        if (refreshing) return;
        refreshing = true;
        try
        {
            enabled.IsChecked = store.IsEnabled(target.Id, target.Root);
            UpdateMember();
            var (list, launches) = await Task.Run(() =>
            {
                var pairs = store.List(target.Id, target.Root);
                return (pairs, store.LaunchedChats(pairs));
            });
            string? oldSelection = preferredPair ?? (pairs.SelectedItem as PairRow)?.Pair.Id;
            PairRow[] rows = list.Select(pair => new PairRow(pair) { Launch = launches.GetValueOrDefault(pair.Id) }).ToArray();
            pairs.ItemsSource = rows;
            pairs.Visibility = rows.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            var current = rows.FirstOrDefault(row => row.Pair.Id == oldSelection) ??
                rows.FirstOrDefault(row => row.LinkedTo(requestedMember ?? projects.SelectedItem as string)) ??
                rows.FirstOrDefault();
            pairs.SelectedItem = current;
            newChats.Reopen.Visibility = current?.Launch == null ? Visibility.Collapsed : Visibility.Visible;
            if (current is null || !current.Pair.Enabled || current.Pair.Id != preferredPair)
                invitation.Clear();
            UpdateProjectSelection();
            if (current is null)
            {
                state.Text = "Create a pair in New chats or link existing conversations in Connection.";
                messages.Text = "";
                lastSnapshot = "";
                diagnostics.Update(null, [], [], DateTimeOffset.Now);
                mcpControl.UpdateActivity(null, [], 0);
                return;
            }
            var pair = current.Pair;
            state.Text = $"{ActiveLabel(pair)}\nCodex · {LastSeen(pair.CodexSeen)}   Claude · {LastSeen(pair.ClaudeSeen)}";
            var (history, errors) = await Task.Run(() =>
            {
                store.CollectDesktopReplies(target.Id, pair.Id);
                return (store.History(target.Id, pair.Id), store.Failures(target.Id, pair.Id));
            });
            diagnostics.Update(pair, history, errors, DateTimeOffset.Now);
            mcpControl.UpdateActivity(pair, history, errors.Count);
            if (testPair == pair.Id && history.FirstOrDefault(row => row.Id == testId) is { } test)
                state.Text += test.Collected is not null ? "\nRound trip confirmed. Codex collected the Claude reply."
                    : test.Replied is not null ? "\nClaude replied. Waiting for Codex to collect the reply."
                    : test.Read is not null ? "\nTest read by Claude. Awaiting response." : "\nTest sent. Awaiting the Claude chat.";
            string currentText = string.Join("\n\n", history.Select(row =>
                $"{LastSeen(row.Queued)}  ·  {(row.SetupProbe ? "VAW Setup" : row.Sender)} → {(row.Sender == "codex" ? "claude" : "codex")}  ·  " +
                (row.ProbeResult is "ack" ? "ACK confirmed" : row.ProbeResult is "unexpected" ? "Unexpected reply" :
                    row.Collected is not null ? "Reply collected" : row.Replied is not null ? "Replied" : row.Read is not null ? "Read" : "Waiting for read") +
                (row.Question is not null ? $"\n{row.Question}" : "") + (row.Answer is not null ? $"\nReply: {row.Answer}" : "")));
            if (errors.Count > 0)
                currentText += "\n\nErrors\n" + string.Join("\n", errors.Select(error =>
                    $"{LastSeen(error.Time)} · {error.Role} · {error.Operation}: {error.Detail}"));
            if (currentText != lastSnapshot)
            {
                messages.Text = currentText;
                lastSnapshot = currentText;
            }
        }
        finally { refreshing = false; }
    }

    private static string ActiveLabel(Pairing row) => !row.Enabled ? "Inactive" :
        row.Codex is not null && row.Claude is not null ? "Both chats linked" :
        row.Claude is not null ? "Claude linked" :
        row.Codex is not null ? "Codex linked" :
        DateTimeOffset.Parse(row.InviteUntil) < DateTimeOffset.UtcNow ? "Invitation expired" : "Awaiting chats";

    private static string LastSeen(string? value) => DateTimeOffset.TryParse(value, out var time)
        ? time.ToLocalTime().ToString("g") : "Waiting for contact";

    private static async Task<bool> WriteExtensionAsync(Window owner, string runtime)
    {
        if (!File.Exists(PackagedExecutable)) throw new InvalidOperationException("The packaged VAW Bridge executable is missing.");
        var save = new Microsoft.Win32.SaveFileDialog
        {
            Title = "Save the Claude Desktop MCP extension", Filter = "MCP Bundle|*.mcpb", FileName = "vaw-bridge.mcpb"
        };
        if (save.ShowDialog(owner) != true) return false;
        string temporary = save.FileName + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            await Task.Run(() =>
            {
                using var file = File.Create(temporary);
                using var archive = new ZipArchive(file, ZipArchiveMode.Create);
                var manifest = new
                {
                    manifest_version = "0.3", name = "vaw-bridge", version = "1.2.0",
                    description = "Link a Claude conversation to an authorized VAW project or workspace.",
                    author = new { name = "Void Agent Workplace" },
                    server = new
                    {
                        type = "binary", entry_point = "server/Vaw.Bridge.exe",
                        mcp_config = new { command = "${__dirname}/server/Vaw.Bridge.exe", args = new[] { "claude", runtime } }
                    },
                    compatibility = new { platforms = new[] { "win32" } }
                };
                using (var writer = new StreamWriter(archive.CreateEntry("manifest.json").Open()))
                    writer.Write(JsonSerializer.Serialize(manifest));
                string source = Path.GetDirectoryName(PackagedExecutable)!;
                foreach (string path in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
                    archive.CreateEntryFromFile(path, "server/" + Path.GetRelativePath(source, path).Replace('\\', '/'));
            });
            File.Move(temporary, save.FileName, overwrite: true);
        }
        finally { File.Delete(temporary); }
        return true;
    }

    private sealed record PairRow(Pairing Pair)
    {
        public PairedChatResult? Launch { get; init; }
        public bool LinkedTo(string? project) => Pair.Enabled && (Pair.Codex != null || Pair.Claude != null) &&
            project != null && Pair.Projects.Contains(project, Paths);

        public string Label => $"{Launch?.Title ?? string.Join(" + ", Pair.Projects.Select(path => Path.GetFileName(path)))}  ·  {Pair.Id[..8]}  ·  {ActiveLabel(Pair)}\n" +
            $"Codex {Pair.Codex ?? "—"}   Claude {Pair.Claude ?? "—"}";
    }
}
