using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;
using System.Windows.Media;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow : Window
{
    private readonly VawClient client;
    private readonly Installation target;
    private readonly BridgeStore store;
    private readonly ListBox projects = new() { Height = 85 };
    private readonly ListBox pairs = new() { DisplayMemberPath = nameof(PairRow.Label), Visibility = Visibility.Collapsed };
    private readonly ListHeightGrip pairGrip = new();
    private readonly ListBox claudeChats = new()
        { Height = 72, DisplayMemberPath = nameof(ClaudeChat.Label), IsSynchronizedWithCurrentItem = false };
    private readonly TextBlock state = new() { Margin = new Thickness(0, 3, 0, 4), Text = "Loading pairings…" };
    private readonly TextBlock codexStatus = new();
    private readonly TextBlock claudeStatus = new();
    private readonly TextBlock pairCount = new() { VerticalAlignment = VerticalAlignment.Center, FontWeight = FontWeights.SemiBold };
    private readonly TextBlock historyDetails = new() { Margin = new Thickness(0, 0, 0, 6) };
    private readonly StackPanel historyPanel = new() { Margin = new Thickness(0, 0, 6, 0) };
    private readonly StackPanel connection = new() { Margin = new Thickness(0, 0, 6, 0) };
    private readonly TextBlock feedback = new() { VerticalAlignment = VerticalAlignment.Center, MaxHeight = 40, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBox invitation = new() { IsReadOnly = true };
    private readonly TextBox retention = new() { Text = "30", Width = 55 };
    private readonly CheckBox keepText = new() { Content = "Keep message text in history" };
    private readonly CheckBox enabled = new() { Content = "Allow bridge", VerticalAlignment = VerticalAlignment.Center,
        Margin = new Thickness(6, 0, 0, 0), ToolTip = "Allow this installation to use the Bridge. Disabling access preserves saved pairings." };
    private readonly TextBox messages = Dialogs.Readout("");
    private readonly Expander removedPanel = new() { Visibility = Visibility.Collapsed };
    private readonly TextBox removedHistory = Dialogs.Readout("");
    private readonly BridgeDiagnostics diagnostics = new();
    private readonly McpControlPanel mcpControl;
    private readonly TabControl tabs = new();
    private readonly TabItem diagnosticsTab = new() { Header = "Diagnostics" };
    private readonly Button sendPing;
    private readonly Button endPair;
    private readonly Button removePair;
    private readonly Button reload;
    private readonly Button createInvitation;
    private readonly Button copyInvitation;
    private readonly Button copyTest;
    private readonly Button findChats;
    private readonly Button link;
    private bool closed;
    private bool polling;
    private bool stale = true;
    private int revision;
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(4) };
    private bool refreshing;
    private bool working;
    private string? requestedMember;
    private string? focusedMember;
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
        Width = 885;
        Height = 805;
        MinHeight = 525;
        MinWidth = 650;
        FontSize = 14;
        Style = (Style)owner.FindResource(typeof(Window));
        sendPing = Button("Send ping", () => RunAsync(SendDesktopPingAsync));
        sendPing.ToolTip = "Test the selected pairing. An open linked chat may also pick up older requests.";
        endPair = Button("End pairing", () => RunAsync(EndPairAsync));
        endPair.ToolTip = "Permanently close the selected pairing for both chats.";
        removePair = Button("Remove pairing", () => RunAsync(RemovePairAsync));
        removePair.ToolTip = "Remove this link from the Bridge. The original chats are untouched.";
        reload = Button("Refresh", () => RunAsync(LoadAsync));
        createInvitation = Button("Create invitation", () => RunAsync(CreatePairAsync));
        copyInvitation = Button("Copy chat invitation", () => RunAsync(CopyInvitationAsync));
        copyTest = Button("Copy round-trip test", () => RunAsync(CopyTestAsync));
        findChats = Button("Find open Claude chats", () => RunAsync(DiscoverClaudeAsync));
        link = Button("Link and test selected chat", () => RunAsync(LinkClaudeAndTestAsync));

        var layout = new DockPanel { Margin = new Thickness(18, 14, 18, 12) };
        var header = new StackPanel();
        var identity = new DockPanel();
        DockPanel.SetDock(enabled, Dock.Right);
        identity.Children.Add(enabled);
        identity.Children.Add(new TextBlock { Text = "Claude ↔ Codex", FontSize = 23, FontWeight = FontWeights.SemiBold });
        header.Children.Add(identity);
        header.Children.Add(new TextBlock { Text = $"{(target.Type == "workspace" ? "Workspace" : "Project")}  ·  {target.Id}  ·  {target.Root}",
            Margin = new Thickness(0, 2, 0, 8), TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap,
            ToolTip = target.Root, Style = (Style)FindResource("MutedText") });

        var toolbar = new DockPanel();
        foreach (var button in new[] { reload, endPair, removePair, sendPing })
        {
            button.Padding = new Thickness(11, 3, 11, 3);
            button.Margin = new Thickness(6, 0, 0, 5);
            button.MinHeight = 29;
            DockPanel.SetDock(button, Dock.Right);
            toolbar.Children.Add(button);
        }
        toolbar.Children.Add(pairCount);
        header.Children.Add(toolbar);
        AutomationProperties.SetName(pairs, "Linked conversations");
        var row = new Style(typeof(ListBoxItem), (Style)FindResource(typeof(ListBoxItem)));
        row.Setters.Add(new Setter(PaddingProperty, new Thickness(7, 4, 7, 4)));
        row.Setters.Add(new Setter(ToolTipProperty, new Binding(nameof(PairRow.Details))));
        row.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding(nameof(PairRow.Label))));
        pairs.ItemContainerStyle = row;
        ScrollViewer.SetHorizontalScrollBarVisibility(pairs, ScrollBarVisibility.Disabled);
        header.Children.Add(pairs);
        var statusRow = new DockPanel();
        pairGrip.Attach(44, 74, pairs);
        AutomationProperties.SetName(pairGrip, "Resize linked conversations");
        pairGrip.SetBinding(VisibilityProperty, new Binding(nameof(Visibility)) { Source = pairs });
        DockPanel.SetDock(pairGrip, Dock.Right);
        statusRow.Children.Add(pairGrip);
        var roles = new System.Windows.Controls.Primitives.UniformGrid { Columns = 2, Margin = new Thickness(0, 4, 0, 0) };
        foreach (var role in new[] { codexStatus, claudeStatus })
        {
            role.FontWeight = FontWeights.SemiBold;
            role.TextWrapping = TextWrapping.NoWrap;
            role.TextTrimming = TextTrimming.CharacterEllipsis;
            role.Foreground = (Brush)FindResource(role == codexStatus ? "TraceCodex" : "TraceClaude");
            roles.Children.Add(role);
        }
        roles.SetBinding(VisibilityProperty, new Binding(nameof(Visibility)) { Source = pairs });
        statusRow.Children.Add(roles);
        header.Children.Add(statusRow);
        state.Style = (Style)FindResource("MutedText");
        state.MaxHeight = 40;
        state.TextTrimming = TextTrimming.CharacterEllipsis;
        header.Children.Add(state);
        DockPanel.SetDock(header, Dock.Top);
        layout.Children.Add(header);
        feedback.SetBinding(ToolTipProperty, new Binding(nameof(TextBlock.Text)) { Source = feedback });
        AutomationProperties.SetLiveSetting(feedback, AutomationLiveSetting.Polite);
        DockPanel.SetDock(feedback, Dock.Bottom);
        layout.Children.Add(feedback);
        void LimitConversations(object sender, SizeChangedEventArgs args)
        {
            double chrome = header.Children.OfType<FrameworkElement>().Where(child => child != pairs)
                .Sum(child => child.DesiredSize.Height);
            pairGrip.SetLimit(layout.ActualHeight - chrome - feedback.DesiredSize.Height - 210);
        }
        layout.SizeChanged += LimitConversations;
        header.SizeChanged += LimitConversations;
        feedback.SizeChanged += LimitConversations;

        enabled.Click += async (_, _) => await RunAsync(async () =>
        {
            bool allow = enabled.IsChecked == true;
            try { await Task.Run(() => store.SetEnabled(target.Id, target.Root, allow)); }
            finally { await RefreshAsync(); }
        });

        AddProjectPicker(connection);
        Border Section(string title, string description, Panel content)
        {
            var body = new StackPanel();
            body.Children.Add(new TextBlock { Text = title, FontSize = 15, FontWeight = FontWeights.SemiBold });
            body.Children.Add(new TextBlock { Text = description, Style = (Style)FindResource("MutedText"),
                Margin = new Thickness(0, 3, 0, 8) });
            body.Children.Add(content);
            return new Border { Style = (Style)FindResource("Panel"), Padding = new Thickness(14, 10, 14, 6), Child = body };
        }
        var preferences = new WrapPanel();
        preferences.Children.Add(keepText);
        preferences.Children.Add(new TextBlock { Text = "Retention days", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 5) });
        AutomationProperties.SetName(retention, "Retention days");
        preferences.Children.Add(retention);
        historyPanel.Children.Add(Section("History for new pairings",
            "Choose what to retain for pairings created in this window. Existing history keeps its original settings.", preferences));

        var manual = new StackPanel();
        var invitationActions = new WrapPanel();
        createInvitation.Style = (Style)FindResource("Primary");
        invitationActions.Children.Add(createInvitation);
        invitationActions.Children.Add(copyInvitation);
        manual.Children.Add(invitationActions);
        invitation.Visibility = Visibility.Collapsed;
        AutomationProperties.SetName(invitation, "Current invitation");
        invitation.TextChanged += (_, _) =>
        {
            invitation.Visibility = invitation.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            UpdateProjectSelection();
        };
        manual.Children.Add(invitation);
        connection.Children.Add(Section("Manual pairing",
            "Copy one invitation into both existing chats. Each chat joins from its own checkout.", manual));

        var desktop = new StackPanel();
        AutomationProperties.SetName(claudeChats, "Claude conversation destination");
        var destinations = new Style(typeof(ListBoxItem), (Style?)owner.TryFindResource(typeof(ListBoxItem)));
        destinations.Setters.Add(new Setter(AutomationProperties.NameProperty, new Binding(nameof(ClaudeChat.Label))));
        destinations.Setters.Add(new Setter(AutomationProperties.AutomationIdProperty, new Binding(nameof(ClaudeChat.Conversation))));
        claudeChats.ItemContainerStyle = destinations;
        claudeChats.Visibility = Visibility.Collapsed;
        desktop.Children.Add(claudeChats);
        var desktopActions = new WrapPanel();
        claudeChats.Margin = new Thickness(0, 0, 0, 6);
        desktopActions.Children.Add(findChats);
        claudeChats.SelectionChanged += (_, _) => UpdateProjectSelection();
        desktopActions.Children.Add(link);
        desktop.Children.Add(desktopActions);
        connection.Children.Add(Section("Claude Desktop conversation",
            "Find unpaired Claude Code chats in the selected folders. Use Pairings above for linked chats.", desktop));
        removedHistory.MaxHeight = 148;
        AutomationProperties.SetName(removedHistory, "Removed pairing history");
        removedPanel.Content = removedHistory;
        removedPanel.Margin = new Thickness(0, 0, 0, 8);
        historyPanel.Children.Add(removedPanel);
        historyPanel.Children.Add(historyDetails);
        var actions = new WrapPanel();
        actions.Children.Add(copyTest);
        actions.Children.Add(Button("Save SQLite snapshot", () => RunAsync(SnapshotAsync)));
        messages.Height = 200;
        AutomationProperties.SetName(messages, "Selected pairing history");
        historyPanel.Children.Add(actions);
        historyPanel.Children.Add(messages);
        tabs.Items.Add(new TabItem
        {
            Header = "Connection",
            Content = new ScrollViewer { Content = connection, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }
        });
        AddNewChatsTab();
        diagnosticsTab.Content = diagnostics;
        tabs.Items.Add(diagnosticsTab);
        tabs.Items.Add(new TabItem
        {
            Header = "History",
            Content = new ScrollViewer { Content = historyPanel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }
        });
        tabs.Items.Add(new TabItem { Header = "MCP clients", Content = mcpControl });
        layout.Children.Add(tabs);
        Content = layout;

        UpdateProjectSelection();
        pairs.SelectionChanged += async (_, _) =>
        {
            if (refreshing || closed) return;
            var selected = pairs.SelectedItem as PairRow;
            preferredPair = selected?.Pair.Id;
            invitation.Clear();
            if (selected != null) SelectProjects(selected.Pair.Projects);
            ShowPair(selected);
            ClearHistory();
            await RunAsync(RefreshAsync);
        };
        Loaded += async (_, _) =>
        {
            await RunAsync(LoadAsync);
            if (!closed) clock.Start();
        };
        Closed += (_, _) =>
        {
            closed = true;
            revision++;
            reading?.Cancel();
            clock.Stop();
            invitation.Clear();
        };
        clock.Tick += async (_, _) =>
        {
            if (working || polling || closed || projects.ItemsSource == null) return;
            polling = true;
            try { await ReadStatusAsync(automatic: true); }
            catch (Exception e) { if (!closed) ShowError(e); }
            finally { polling = false; }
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

    private void ShowError(Exception error)
    {
        feedback.Foreground = (Brush)FindResource("Error");
        feedback.Text = error.GetBaseException().Message;
    }

    private async Task RunAsync(Func<Task> action)
    {
        if (working || closed) return;
        // A background poll that began before this operation must not overwrite its result.
        revision++;
        reading?.Cancel();
        working = true;
        feedback.Foreground = (Brush)FindResource("Ink");
        feedback.Text = "";
        connection.IsEnabled = historyPanel.IsEnabled = pairs.IsEnabled = enabled.IsEnabled = reload.IsEnabled = false;
        newChats.Form.IsEnabled = false;
        UpdateProjectSelection();
        try { await action(); }
        catch (Exception e) { if (!closed) ShowError(e); }
        finally
        {
            working = false;
            if (!closed)
            {
                connection.IsEnabled = historyPanel.IsEnabled = pairs.IsEnabled = reload.IsEnabled = true;
                newChats.Form.IsEnabled = true;
                UpdateProjectSelection();
                if (requestedMember != null && projects.ItemsSource != null) SelectMember(requestedMember);
                if (closeAfterLaunch) await Dispatcher.InvokeAsync(() => { if (!closed) Close(); });
            }
        }
    }

    internal void SelectMember(string root)
    {
        if (closed) return;
        focusedMember = root;
        if (working || projects.ItemsSource == null)
        {
            requestedMember = root;
            return;
        }
        requestedMember = null;
        if (newChats.Codex.Items.OfType<Installation>().FirstOrDefault(item => Paths.Equals(item.Root, root)) is { } member)
            newChats.Codex.SelectedItem = member;
        var linked = pairs.Items.OfType<PairRow>().FirstOrDefault(row => row.LinkedTo(root));
        if (linked == null)
        {
            preferredPair = null;
            pairs.SelectedItem = null;
        }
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
        bool initial = projects.ItemsSource == null;
        Installation[] choices = [target];
        string? completeRoot = null;
        if (target.Type == "workspace")
        {
            try
            {
                var listing = await client.RequestAsync("list");
                if (closed) return;
                var rows = listing.Items("activations").Select(Installation.From).ToArray();
                if (!rows.Any(row => row.Id == target.Id && Paths.Equals(row.Root, target.Root)))
                    throw new InvalidOperationException("Installation changed. Refresh installations and reopen the Bridge.");
                choices = rows.Where(row => row.OwnerId == target.Id && row.State == "resolved").ToArray();
                if (CompleteWorkspace(rows, choices.Select(row => row.Root)))
                    completeRoot = target.Root;
            }
            catch
            {
                if (!closed)
                {
                    projects.ItemsSource = null;
                    InvalidateStatus();
                }
                throw;
            }
            if (!initial && choices.SequenceEqual(newChats.Codex.Items.Cast<Installation>()) &&
                Paths.Equals(completeRoot, offeredWorkspace))
            {
                await RefreshAsync();
                return;
            }
            SetWorkspaceProjects(choices.Select(row => row.Root).ToArray());
        }
        else if (initial) projects.ItemsSource = new[] { target.Root };
        else
        {
            await RefreshAsync();
            return;
        }
        offeredWorkspace = completeRoot;
        newChats.SetWorkspace(completeRoot);
        newChats.SetProjects(choices, requestedMember);
        if (requestedMember == null && projects.Items.Count == 1) projects.SelectedIndex = 0;
        await RefreshAsync();
        if (!closed && requestedMember == null && pairs.SelectedItem is PairRow { Pair.Enabled: true } existing)
            SelectProjects(existing.Pair.Projects);
    }

    private async Task CreatePairAsync()
    {
        var invite = await CreateInvitationAsync(SelectedProjects());
        if (closed)
        {
            await Task.Run(() => store.Revoke(target.Id, invite.Id));
            return;
        }
        preferredPair = invite.Id;
        invitation.Text = invite.Code;
        feedback.Text = "Invitation is valid for 15 minutes. Each role can join once.";
        await RefreshAsync();
    }

    private Task<Invitation> CreateInvitationAsync(IReadOnlyList<string> roots)
    {
        int days = RetentionDays();
        bool keep = keepText.IsChecked == true;
        return Task.Run(() => roots.Count == 1
            ? store.CreatePairAsync(target.Id, target.Root, roots[0], keep, days)
            : store.CreateWorkspacePairAsync(target.Id, target.Root, roots, keep, days));
    }

    private int RetentionDays() =>
        int.TryParse(retention.Text, out int days) && days is >= 1 and <= 3650
            ? days : throw new InvalidOperationException("Enter a retention period of 1 to 3650 whole days in History.");

    private void ClearClaudeChats()
    {
        claudeChats.ItemsSource = null;
        claudeChats.Visibility = Visibility.Collapsed;
    }

    private string? ConversationWorkspace(IReadOnlyList<string> roots) =>
        offeredWorkspace != null && SameProjects(roots, projects.Items.Cast<string>().ToArray())
            ? offeredWorkspace : null;

    private bool MatchesConversation(ClaudeChat chat, IReadOnlyList<string> roots, string? workspace, string? pair = null) =>
        ClaudeSessionFolders.Match(chat.Conversation, roots, workspace) is { } identity &&
        store.DesktopAvailable(chat.Conversation, identity.Session, identity.CliSession, pair);

    private async Task DiscoverClaudeAsync()
    {
        ClearClaudeChats();
        var roots = SelectedProjects();
        var workspace = await VerifyConversationWorkspaceAsync(roots);
        if (closed) return;
        var candidates = await Task.Run(() => ClaudeDesktop.Discover()
            .Where(chat => MatchesConversation(chat, roots, workspace)).ToArray());
        if (closed || !SameProjects(roots, ProjectSelection())) return;
        claudeChats.ItemsSource = candidates;
        claudeChats.SelectedIndex = -1;
        claudeChats.Visibility = candidates.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        feedback.Text = candidates.Length == 0
            ? "No unpaired chats verified for these folders. Open a matching Claude Code chat or use Manual pairing."
            : "Select the Claude conversation that should receive the invitation.";
    }

    private async Task<string?> VerifyConversationWorkspaceAsync(IReadOnlyList<string> roots)
    {
        var workspace = ConversationWorkspace(roots);
        if (workspace == null) return null;
        var listing = await client.RequestAsync("list");
        if (!CompleteWorkspace(listing.Items("activations").Select(Installation.From).ToArray(), roots))
            throw new InvalidOperationException("The workspace changed. Refresh and select the repositories again.");
        return workspace;
    }

    private async Task LinkClaudeAndTestAsync()
    {
        if (claudeChats.SelectedItem is not ClaudeChat chat)
            throw new InvalidOperationException("Select an open Claude Desktop conversation.");
        var roots = SelectedProjects();
        ClearClaudeChats();
        var workspace = await VerifyConversationWorkspaceAsync(roots);
        if (closed) return;
        void VerifyTarget(string? pair)
        {
            if (!MatchesConversation(chat, roots, workspace, pair))
                throw new InvalidOperationException("The chat, its folders or its pairing changed. Find open Claude chats again.");
        }
        await Task.Run(() =>
        {
            VerifyTarget(null);
            ClaudeDesktop.CheckReady(chat);
        });
        if (closed) return;
        Invitation invite = await CreateInvitationAsync(roots);
        var link = new DesktopLink(chat.Conversation, Guid.NewGuid());
        try
        {
            if (closed) throw new OperationCanceledException();
            Guid request = await Task.Run(() => store.QueueDesktopProbe(target.Id, target.Root, invite.Id, link));
            if (closed) throw new OperationCanceledException();
            string prompt = SetupPrompt(link.Chat, roots, request, invite.Code);
            bool submitted = await Task.Run(() =>
            {
                VerifyTarget(invite.Id);
                return ClaudeDesktop.Send(chat, prompt);
            });
            if (closed) return;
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
        if (closed) return;
        Guid request = await Task.Run(() =>
        {
            store.RequireAvailable(target.Id, target.Root, pair.Id);
            return store.QueueDesktopProbe(target.Id, target.Root, pair.Id);
        });
        DesktopLink? link = await Task.Run(() => store.GetDesktopLink(target.Id, pair.Id));
        feedback.Text = pair.ClaudeListening ? "Ping queued. Diagnostics shows when Claude receives it."
            : "Ping queued. No Claude listener was observed. Older requests may arrive first.";
        if (link is not null && !closed)
        {
            ClaudeChat? open = (await Task.Run(ClaudeDesktop.Discover)).FirstOrDefault(chat => chat.Conversation == link.Conversation);
            if (open is not null && !closed)
            {
                try
                {
                    var workspace = await VerifyConversationWorkspaceAsync(pair.Projects);
                    if (closed) return;
                    bool submitted = await Task.Run(() =>
                    {
                        if (!MatchesConversation(open, pair.Projects, workspace, pair.Id))
                            throw new InvalidOperationException("Could not verify this chat's scope. No prompt sent.");
                        return ClaudeDesktop.Send(open, SetupPrompt(link.Chat, pair.Projects, request, null));
                    });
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
            pair.Id != preferredPair || !CanCopy(pair) || !SameProjects(pair.Projects, roots))
            throw new InvalidOperationException("Create an invitation for the selected repositories first.");
        Clipboard.SetText(ChatInvitation(invitation.Text, roots));
        feedback.Text = "Invitation copied.";
        return Task.CompletedTask;
    }

    private Task CopyTestAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair: { Enabled: true, Codex: not null, Claude: not null } pair })
            throw new InvalidOperationException("Select a pairing with two linked chats.");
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
        if (pairs.SelectedItem is not PairRow { Pair: { Closed: false, Starting: false } pair }) return;
        if (MessageBox.Show(this, $"End pairing {ShortId(pair.Id)} for both chats?\n\n" +
            $"Shared repositories\n{string.Join("\n", pair.Projects)}\n\nA new invitation will be required to reconnect.",
            "End pairing", MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel)
            != MessageBoxResult.OK) return;
        await Task.Run(() => store.Revoke(target.Id, pair.Id));
        invitation.Clear();
        feedback.Text = "Pairing ended.";
        await RefreshAsync();
    }

    private async Task RemovePairAsync()
    {
        if (pairs.SelectedItem is not PairRow { Pair: var pair } || (!pair.Unavailable && !pair.Closed)) return;
        if (MessageBox.Show(this, $"Remove pairing {ShortId(pair.Id)} from {target.Id}?\n\n" +
            "This ends the link for both sides. It does not delete either chat. " +
            "VAW records the removal in History. Existing message retention still applies.",
            "Remove pairing", MessageBoxButton.OKCancel, MessageBoxImage.Question, MessageBoxResult.Cancel)
            != MessageBoxResult.OK) return;
        await Task.Run(() => store.RemovePairing(target.Id, target.Root, pair));
        preferredPair = null;
        invitation.Clear();
        feedback.Text = "Pairing removed. See History for the removal record.";
        await RefreshAsync();
    }

    private async Task SnapshotAsync()
    {
        string result = await Task.Run(store.Snapshot);
        feedback.Text = "SQLite snapshot saved inside the VAW repository: " + result;
    }

    private static async Task<bool> WriteExtensionAsync(Window owner, string runtime)
    {
        if (!File.Exists(PackagedExecutable)) throw new InvalidOperationException("The packaged VAW Bridge executable is missing.");
        var save = new Microsoft.Win32.SaveFileDialog
        {
            Title = "Save the Claude Desktop MCP extension", Filter = "MCP Bundle|*.mcpb", FileName = "vaw-bridge.mcpb"
        };
        if (save.ShowDialog(owner) != true) return false;
        string destination = save.FileName;
        await Task.Run(() => BridgeExtension.Export(PackagedExecutable, runtime, destination));
        return true;
    }
}
