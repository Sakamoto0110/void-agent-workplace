using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed class BridgeWindow : Window
{
    private readonly VawClient client;
    private readonly Installation target;
    private readonly BridgeStore store;
    private readonly ListBox projects = new() { Height = 85 };
    private readonly ListBox pairs = new() { Height = 78, DisplayMemberPath = nameof(PairRow.Label) };
    private readonly ListBox claudeChats = new() { Height = 72, DisplayMemberPath = nameof(ClaudeChat.Label) };
    private readonly TextBlock state = new() { Margin = new Thickness(0, 5, 0, 6) };
    private readonly TextBlock feedback = new() { Margin = new Thickness(0, 8, 0, 0) };
    private readonly TextBox invitation = new() { IsReadOnly = true };
    private readonly TextBox retention = new() { Text = "30", Width = 55 };
    private readonly CheckBox keepText = new() { Content = "Keep message text in history" };
    private readonly CheckBox enabled = new() { Content = "Enable Claude ↔ Codex for this installation" };
    private readonly CheckBox memberEnabled = new() { Content = "Enable for selected workspace member" };
    private readonly TextBox messages = Dialogs.Readout("");
    private readonly BridgeDiagnostics diagnostics = new();
    private readonly TabControl tabs = new();
    private readonly TabItem diagnosticsTab = new() { Header = "Diagnostics" };
    private readonly Button sendPing;
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(4) };
    private bool refreshing;
    private bool working;
    private string lastSnapshot = "";
    private string? preferredPair;
    private string? testId;
    private string? testPair;
    private readonly string executable = Path.Combine(AppContext.BaseDirectory, "bridge", "Vaw.Bridge.exe");

    public BridgeWindow(Window owner, VawClient client, Installation target)
    {
        this.client = client;
        this.target = target;
        store = new BridgeStore(client.Runtime);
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
        header.Children.Add(state);
        DockPanel.SetDock(header, Dock.Top);
        layout.Children.Add(header);
        var footer = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
        DockPanel.SetDock(sendPing, Dock.Right);
        footer.Children.Add(sendPing);
        footer.Children.Add(feedback);
        DockPanel.SetDock(footer, Dock.Bottom);
        layout.Children.Add(footer);

        var root = new StackPanel { Margin = new Thickness(0, 0, 5, 0) };
        var clients = new Expander { Header = "Set up MCP clients" };
        var clientButtons = new WrapPanel { Margin = new Thickness(0, 8, 0, 5) };
        clientButtons.Children.Add(Button("Verify MCP tools", () => RunAsync(ProbeAsync)));
        clientButtons.Children.Add(Button("Register with Codex", () => RunAsync(() => RegisterAsync("codex"))));
        clientButtons.Children.Add(Button("Register with Claude Code", () => RunAsync(() => RegisterAsync("claude"))));
        clientButtons.Children.Add(Button("Save Claude Desktop extension…", () => RunAsync(WriteExtensionAsync)));
        clients.Content = clientButtons;
        root.Children.Add(clients);
        root.Children.Add(enabled);
        enabled.Click += async (_, _) => await RunAsync(async () =>
        {
            bool allow = enabled.IsChecked == true;
            await Task.Run(() => store.SetEnabled(target.Id, target.Root, allow));
            await RefreshAsync();
        });

        root.Children.Add(new TextBlock { Text = target.Type == "workspace" ? "Choose a member repository" : "Repository", FontWeight = FontWeights.SemiBold });
        root.Children.Add(projects);
        if (target.Type == "workspace")
        {
            root.Children.Add(memberEnabled);
            projects.SelectionChanged += (_, _) => UpdateMember();
            memberEnabled.Click += async (_, _) => await RunAsync(async () =>
            {
                if (projects.SelectedItem is not string member) return;
                bool allow = memberEnabled.IsChecked == true;
                await Task.Run(() => store.SetEnabled(target.Id, target.Root, allow, member));
                await RefreshAsync();
            });
        }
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
        diagnosticsTab.Content = diagnostics;
        tabs.Items.Add(diagnosticsTab);
        layout.Children.Add(tabs);
        Content = layout;

        pairs.SelectionChanged += async (_, _) =>
        {
            if (!refreshing)
            {
                preferredPair = (pairs.SelectedItem as PairRow)?.Pair.Id;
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
        try { await action(); }
        catch (Exception e)
        {
            feedback.Text = e.GetBaseException().Message;
            MessageBox.Show(this, feedback.Text, "VAW Bridge", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally { working = false; }
    }

    private async Task LoadAsync()
    {
        if (target.Type == "workspace")
        {
            var listing = await client.RequestAsync("probe", new { path = target.Root, type = "Workspace" });
            projects.ItemsSource = listing.Items("members").Select(row => row.Str("root")).ToArray();
        }
        else projects.ItemsSource = new[] { target.Root };
        projects.SelectedIndex = projects.Items.Count == 0 ? -1 : 0;
        await RefreshAsync();
    }

    private async Task CreatePairAsync()
    {
        var invite = await CreateInvitationAsync(SelectedProject());
        preferredPair = invite.Id;
        invitation.Text = invite.Code;
        feedback.Text = "Invitation is valid for 15 minutes. Each role can join once.";
        await RefreshAsync();
    }

    private string SelectedProject() => projects.SelectedItem as string
        ?? throw new InvalidOperationException("Select a repository.");

    private Task<Invitation> CreateInvitationAsync(string project)
    {
        if (!int.TryParse(retention.Text, out int days)) throw new InvalidOperationException("Enter retention in whole days.");
        return store.CreatePairAsync(target.Id, target.Root, project, keepText.IsChecked == true, days);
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
        string project = SelectedProject();
        await Task.Run(() => ClaudeDesktop.CheckReady(chat));
        if (pairs.SelectedItem is PairRow { Pair: { Enabled: true, Claude: not null } current } &&
            string.Equals(current.Project, project, StringComparison.OrdinalIgnoreCase) &&
            await Task.Run(() => store.GetDesktopLink(target.Id, current.Id)) is { } existing &&
            existing.Conversation == chat.Conversation)
        {
            await SendDesktopPingAsync();
            return;
        }
        Invitation invite = await CreateInvitationAsync(project);
        var link = new DesktopLink(chat.Conversation, Guid.NewGuid());
        try
        {
            Guid request = await Task.Run(() => store.QueueDesktopProbe(target.Id, target.Root, invite.Id, link));
            string prompt = SetupPrompt(link.Chat, project, request, invite.Code);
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
                    bool submitted = await Task.Run(() => ClaudeDesktop.Send(open, SetupPrompt(link.Chat, pair.Project, request, null)));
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

    private static string SetupPrompt(Guid chat, string project, Guid request, string? code)
    {
        string invitation = code is null ? "with an empty code" : $"with invitation code {code}";
        return $"VAW Setup connection test. Use the VAW Bridge MCP (vaw_bridge or vaw-bridge) bridge_connect {invitation}, " +
            $"chat UUID {chat:D}, and worktree {project}. Call bridge_wait with that chat UUID. " +
            $"Use bridge_reply with exactly ACK only for request {request:D} from VAW Setup. Keep project files untouched.";
    }

    private void UpdateMember()
    {
        string? project = projects.SelectedItem as string;
        memberEnabled.IsEnabled = enabled.IsChecked == true && project is not null;
        memberEnabled.IsChecked = project is not null && store.IsEnabled(target.Id, target.Root, project);
    }

    private Task CopyInvitationAsync()
    {
        if (string.IsNullOrWhiteSpace(invitation.Text))
            throw new InvalidOperationException("Create an invitation first.");
        if (projects.SelectedItem is not string project)
            throw new InvalidOperationException("Select a repository.");
        Clipboard.SetText($"Use the VAW MCP tool bridge_connect in this conversation with invitation code {invitation.Text}, " +
            $"a UUID unique to this conversation, and the absolute path to this chat's Git checkout of {project}. " +
            "Keep the UUID for this conversation, then use bridge_wait to listen if asked.");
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
            Pairing[] list = (await Task.Run(() => store.List(target.Id, target.Root))).ToArray();
            string? oldSelection = preferredPair ?? (pairs.SelectedItem as PairRow)?.Pair.Id;
            PairRow[] rows = list.Select(pair => new PairRow(pair)).ToArray();
            pairs.ItemsSource = rows;
            pairs.Visibility = rows.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            var current = rows.FirstOrDefault(row => row.Pair.Id == oldSelection) ?? rows.FirstOrDefault();
            pairs.SelectedItem = current;
            sendPing.IsEnabled = current?.Pair is { Enabled: true, Claude: not null };
            if (current is null)
            {
                state.Text = "Choose an open Claude conversation to link and test the bridge.";
                messages.Text = "";
                lastSnapshot = "";
                diagnostics.Update(null, [], [], DateTimeOffset.Now);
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
        DateTimeOffset.Parse(row.InviteUntil) < DateTimeOffset.UtcNow ? "Invitation expired" : "Awaiting chats";

    private static string LastSeen(string? value) => DateTimeOffset.TryParse(value, out var time)
        ? time.ToLocalTime().ToString("g") : "Waiting for contact";

    private async Task ProbeAsync()
    {
        EnsureExecutable();
        var start = new ProcessStartInfo(executable)
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), ArgumentList = { "codex", client.Runtime }
        };
        using var process = Process.Start(start) ?? throw new InvalidOperationException("Could not start the bridge.");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        Task<string> error = process.StandardError.ReadToEndAsync();
        try
        {
            await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"initialize","id":1,"params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"VAW Setup","version":"1.0.0"}}}""");
            await process.StandardInput.FlushAsync();
            await ReadMcpResultAsync(process, limit.Token);
            await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
            await process.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"tools/list","id":2}""");
            await process.StandardInput.FlushAsync();
            var list = await ReadMcpResultAsync(process, limit.Token);
            if (!list.Items("tools").Any(tool => tool.Str("name") == "bridge_connect"))
                throw new InvalidOperationException("The MCP catalog is missing bridge_connect.");
            feedback.Text = "MCP initialized and exposed its tools. Link the two chats to test message delivery.";
        }
        finally
        {
            process.StandardInput.Close();
            if (!process.HasExited) process.Kill();
            await process.WaitForExitAsync();
            await error;
        }
    }

    private static async Task<JsonNode> ReadMcpResultAsync(Process process, CancellationToken token)
    {
        while (await process.StandardOutput.ReadLineAsync(token) is { } line)
        {
            var response = JsonNode.Parse(line);
            if (response?["error"] is { } error) throw new InvalidOperationException(error.Str("message"));
            if (response?["result"] is { } result) return result;
        }
        throw new InvalidOperationException("The MCP process exited before returning a response.");
    }

    private async Task RegisterAsync(string role)
    {
        EnsureExecutable();
        var additional = role == "claude" ? new[] { Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin") }
            : new[] { Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "OpenAI", "Codex", "bin") };
        string command = VawClient.ExecutableCandidates(role + ".exe", additional).FirstOrDefault(File.Exists)
            ?? throw new InvalidOperationException($"The {role} CLI was not found.");
        var check = await VawClient.RunAsync(command, ["mcp", "get", "vaw_bridge"]);
        if (check.ExitCode == 0)
        {
            feedback.Text = "An existing vaw_bridge registration was found. Verify it in the client.";
            return;
        }
        if (MessageBox.Show(this, $"Register vaw_bridge for this user in {role}?\n\n{executable}\n{client.Runtime}",
            "Register MCP server", MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK) return;
        string[] arguments = role == "codex" ? ["mcp", "add", "vaw_bridge", "--", executable, role, client.Runtime]
            : ["mcp", "add", "--scope", "user", "--transport", "stdio", "vaw_bridge", "--", executable, role, client.Runtime];
        var registration = await VawClient.RunAsync(command, arguments);
        if (registration.ExitCode != 0) throw new InvalidOperationException(registration.Error + registration.Output);
        feedback.Text = "MCP registered. Reload the client MCP tools and link the selected conversation.";
    }

    private async Task WriteExtensionAsync()
    {
        EnsureExecutable();
        var save = new Microsoft.Win32.SaveFileDialog
        {
            Title = "Save the Claude Desktop MCP extension", Filter = "MCP Bundle|*.mcpb", FileName = "vaw-bridge.mcpb"
        };
        if (save.ShowDialog(this) != true) return;
        string temporary = save.FileName + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            await Task.Run(() =>
            {
                using var file = File.Create(temporary);
                using var archive = new ZipArchive(file, ZipArchiveMode.Create);
                var manifest = new
                {
                    manifest_version = "0.3", name = "vaw-bridge", version = "1.0.0",
                    description = "Link a Claude conversation to an authorized VAW project or workspace.",
                    author = new { name = "Void Agent Workplace" },
                    server = new
                    {
                        type = "binary", entry_point = "server/Vaw.Bridge.exe",
                        mcp_config = new { command = "${__dirname}/server/Vaw.Bridge.exe", args = new[] { "claude", client.Runtime } }
                    },
                    compatibility = new { platforms = new[] { "win32" } }
                };
                using (var writer = new StreamWriter(archive.CreateEntry("manifest.json").Open()))
                    writer.Write(JsonSerializer.Serialize(manifest));
                string source = Path.GetDirectoryName(executable)!;
                foreach (string path in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
                    archive.CreateEntryFromFile(path, "server/" + Path.GetRelativePath(source, path).Replace('\\', '/'));
            });
            File.Move(temporary, save.FileName, overwrite: true);
        }
        finally { File.Delete(temporary); }
        feedback.Text = "MCP bundle saved. Install the bundle as a Claude Desktop extension, then use the chat invitation.";
    }

    private void EnsureExecutable()
    {
        if (!File.Exists(executable)) throw new InvalidOperationException("The packaged VAW Bridge executable is missing.");
    }

    private sealed record PairRow(Pairing Pair)
    {
        public string Label => $"{Path.GetFileName(Pair.Project)}  ·  {Pair.Id[..8]}  ·  {ActiveLabel(Pair)}\n" +
            $"Codex {Pair.Codex ?? "—"}   Claude {Pair.Claude ?? "—"}";
    }
}
