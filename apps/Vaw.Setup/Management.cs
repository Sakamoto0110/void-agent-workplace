using System.IO;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Vaw.Bridge;

namespace Vaw.Setup;

public partial class MainWindow
{
    private readonly DispatcherTimer monitor = new() { Interval = TimeSpan.FromSeconds(2) };
    private bool readingActivity;
    private bool readingScopes;
    private bool readingLinks;
    private BridgeMonitor? monitoredBridge;
    private Installation[] linkedProjects = [];
    private IReadOnlyList<BridgeLink>? bridgeLinks;
    private HashSet<string> unavailableBridges = [];
    private readonly Dictionary<string, (Installation Owner, TextBlock Status)> bridgeStatus = [];
    private string lastScopes = "";

    private void InitializeMonitoring()
    {
        MainTabs.SelectionChanged += async (_, e) =>
        {
            if (e.OriginalSource != MainTabs || !IsLoaded) return;
            if (ActivityTab.IsSelected) await ReadActivityAsync();
            if (McpTab.IsSelected) await RefreshBridgeScopesAsync();
        };
        monitor.Tick += async (_, _) =>
        {
            if (ActivityTab.IsSelected && FollowOperations.IsChecked == true) await ReadActivityAsync();
            if (McpTab.IsSelected && !busy) await RefreshBridgeScopesAsync();
            if (IsVisible && !busy) await RefreshBridgeLinksAsync();
        };
        monitor.Start();
        Closed += (_, _) => monitor.Stop();
    }

    private async Task ReadActivityAsync()
    {
        if (readingActivity || client is null) return;
        readingActivity = true;
        try
        {
            string runtime = client.Runtime;
            string filter = ActivityFilter.Text.Trim();
            var rows = await Task.Run(() => ActivityJournal.Read(runtime, filter));
            if (client?.Runtime != runtime || filter != ActivityFilter.Text.Trim()) return;
            if (ActivityList.ItemsSource is not ActivityEvent[] prior || !prior.SequenceEqual(rows))
                ActivityList.ItemsSource = rows;
            ActivitySummary.Text = ActivityJournal.Warning ??
                $"{rows.Length} recent operations  ·  Setup, VAW commands and saved workflow transitions  ·  {runtime}\n" +
                "Search by project, path, action or result. See MCP for live conversation traffic.";
        }
        catch (Exception e) { ActivitySummary.Text = e.Message; }
        finally { readingActivity = false; }
    }

    private async void ActivityFilter_Changed(object sender, TextChangedEventArgs e)
    {
        if (!IsLoaded) return;
        string text = ActivityFilter.Text;
        await Task.Delay(200);
        if (text == ActivityFilter.Text) await ReadActivityAsync();
    }

    private void ClearActivity_Click(object sender, RoutedEventArgs e) => ActivityFilter.Clear();
    private async void ActivityRefresh_Click(object sender, RoutedEventArgs e) => await ReadActivityAsync();
    private void ProjectActivity_Click(object sender, RoutedEventArgs e)
    {
        ActivityFilter.Text = Selected?.Root ?? "";
        MainTabs.SelectedItem = ActivityTab;
    }

    private readonly ScopeNavigator navigator;
    private void SelectScope(Installation row) => navigator.Select(row);

    private static bool BridgeUnavailable(Exception error) => error is IOException or UnauthorizedAccessException
        or InvalidOperationException or Microsoft.Data.Sqlite.SqliteException or System.Text.Json.JsonException
        or InvalidDataException or InvalidCastException or FormatException or ArgumentException
        or OverflowException or NotSupportedException;

    // Preserve the session metadata cache between timer ticks. Each bound
    // store still validates its own registration on every database access.
    private sealed class BridgeMonitor(string runtime, Installation[] entries)
    {
        private readonly BridgeStore resolver = new(runtime);
        private readonly Dictionary<string, BridgeStore> stores = [];

        internal bool Matches(string root, Installation[] catalog) =>
            entries == catalog && string.Equals(root, resolver.Runtime, StringComparison.OrdinalIgnoreCase);

        internal (List<BridgeLink> Links, HashSet<string> Unavailable) Read()
        {
            var links = new List<BridgeLink>();
            var unavailable = new HashSet<string>();
            foreach (var owner in entries.Where(row => !row.IsMember && row.State == "resolved" &&
                         !row.Paused && row.SkillsEnabled))
            {
                try
                {
                    if (!stores.TryGetValue(owner.Id, out var store))
                        stores[owner.Id] = store = resolver.ForScope(owner.Id, owner.Root);
                    // A legacy runtime has only one store. Inspect it once.
                    if (store == resolver) return (store.VisibleLinks(entries).ToList(), []);
                    links.AddRange(store.VisibleLinks([owner]).Where(link => link.Scope == owner.Id &&
                        string.Equals(link.Root, owner.Root, StringComparison.OrdinalIgnoreCase)));
                }
                catch (Exception e) when (BridgeUnavailable(e))
                {
                    stores.Remove(owner.Id);
                    unavailable.Add(owner.Id);
                }
            }
            return (links, unavailable);
        }
    }

    private async Task RefreshBridgeLinksAsync()
    {
        if (readingLinks || !fresh || inspectionOnly || client == null ||
            Installations.ItemsSource is not Installation[] entries) return;
        readingLinks = true;
        var source = client;
        try
        {
            if (monitoredBridge == null || !monitoredBridge.Matches(source.Runtime, entries))
                monitoredBridge = new BridgeMonitor(source.Runtime, entries);
            var (links, unavailable) = await Task.Run(monitoredBridge.Read);
            if (source != client || entries != Installations.ItemsSource || !fresh || inspectionOnly) return;
            var projects = entries.Where(project => project.Type == "project" && !project.Paused && project.SkillsEnabled &&
                ToolOwner(project) is { Paused: false, SkillsEnabled: true } owner &&
                links.Any(link => link.Scope == owner.Id &&
                    string.Equals(link.Root, owner.Root, StringComparison.OrdinalIgnoreCase) &&
                    link.Projects.Contains(project.Root, StringComparer.OrdinalIgnoreCase))).ToArray();
            if (!linkedProjects.SequenceEqual(projects)) SetBridgeConnections(projects);
            bridgeLinks = links;
            unavailableBridges = unavailable;
            UpdateBridgeStatus();
        }
        catch (Exception e) when (BridgeUnavailable(e))
        {
            if (source == client && entries == Installations.ItemsSource)
            {
                if (linkedProjects.Length > 0) SetBridgeConnections([]);
                bridgeLinks = null;
                UpdateBridgeStatus();
            }
        }
        finally { readingLinks = false; }
    }

    // Use the same snapshot as the menu. Updating only the label keeps focus,
    // selection and open actions intact as agents join, wait and leave.
    private void UpdateBridgeStatus()
    {
        foreach (var (owner, status) in bridgeStatus.Values)
        {
            string text = BridgeSummary(owner);
            if (status.Text != text) status.Text = text;
        }
    }

    private string BridgeSummary(Installation owner)
    {
        if (owner.Paused || !owner.SkillsEnabled) return "Bridge unavailable";
        if (bridgeLinks == null || unavailableBridges.Contains(owner.Id)) return "Pairing status unavailable";
        var rows = bridgeLinks.Where(link => link.Scope == owner.Id &&
            string.Equals(link.Root, owner.Root, StringComparison.OrdinalIgnoreCase) &&
            linkedProjects.Any(project => link.Projects.Contains(project.Root, StringComparer.OrdinalIgnoreCase))).ToArray();
        if (rows.Length == 0) return "No joined chats";
        if (rows.Length > 1)
        {
            return $"{rows.Length} pairings  ·  Codex listening on {rows.Count(row => row.CodexListening)}" +
                $"  ·  Claude listening on {rows.Count(row => row.ClaudeListening)}";
        }
        var link = rows[0];
        return BridgePresence.Summary(link.CodexJoined, link.CodexListening, link.ClaudeJoined, link.ClaudeListening);
    }

    private void SetBridgeConnections(Installation[] projects)
    {
        linkedProjects = fresh && !inspectionOnly ? projects : [];
        var owners = linkedProjects.Select(ToolOwner).OfType<Installation>().DistinctBy(row => row.Id).ToArray();
        if (owners.Length == 0) BridgeButton.ContextMenu.IsOpen = false;
        BridgeButton.ContextMenu.ItemsSource = owners;
        BridgeButton.IsEnabled = owners.Length > 0;
        BridgeButton.Visibility = owners.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        UpdateScopeBridge();
    }

    private Installation? LinkedProject(Installation? row) => row == null || !fresh || inspectionOnly ? null :
        linkedProjects.FirstOrDefault(project => project.Id == row.Id || project.OwnerId == row.Id);

    private void UpdateScopeBridge()
    {
        bool linked = LinkedProject(Selected) != null;
        OpenScopeBridge.IsEnabled = linked;
        OpenScopeBridge.Visibility = linked ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OpenLinkedBridge(Installation row)
    {
        if (LinkedProject(row) is { } project) OpenBridge(project);
    }

    private static (Installation Item, BridgeStore? Store, bool Enabled, string? Error) ReadBridgeAccess(
        BridgeStore resolver, Installation item)
    {
        try
        {
            var store = resolver.ForScope(item.Id, item.Root);
            return (item, store, store.IsEnabled(item.Id, item.Root), null);
        }
        catch (Exception e) when (BridgeUnavailable(e))
        {
            return (item, null, false, e.Message);
        }
    }

    private async Task RefreshBridgeScopesAsync()
    {
        if (readingScopes || inspectionOnly || !fresh || client is null) return;
        readingScopes = true;
        try
        {
            var source = client;
            var runtime = source.Runtime;
            var catalog = settings.Installations;
            var scopes = settings.Installations?.Where(row => row.State == "resolved" && !row.IsMember).ToArray() ?? [];
            var resolver = new BridgeStore(runtime);
            var snapshot = await Task.Run(() => scopes.Select(item => ReadBridgeAccess(resolver, item)).ToArray());
            if (source != client || catalog != settings.Installations || inspectionOnly || !fresh) return;
            string key = runtime + string.Join('|', snapshot.Select(row =>
                $"{row.Item} {row.Store?.InstallationId} {row.Enabled} {row.Error}"));
            if (lastScopes == key && BridgeScopes.Children.Count > 0) return;
            lastScopes = key;
            bridgeStatus.Clear();
            BridgeScopes.Children.Clear();
            if (scopes.Length == 0)
                BridgeScopes.Children.Add(Description("Register a project or workspace to enable bridge access."));
            foreach (var (item, store, enabled, error) in snapshot)
            {
                var card = new StackPanel();
                card.Children.Add(new TextBlock { Text = item.Id, FontWeight = FontWeights.SemiBold, FontSize = 16 });
                card.Children.Add(new TextBlock { Text = item.Summary + "\n" + item.Root,
                    TextWrapping = TextWrapping.Wrap, Style = (Style)FindResource("MutedText") });
                if (store == null)
                {
                    var warning = Description("Bridge unavailable. " + error);
                    warning.Foreground = (System.Windows.Media.Brush)FindResource("Error");
                    System.Windows.Automation.AutomationProperties.SetAutomationId(warning, $"BridgeStatus-{item.Id}");
                    card.Children.Add(warning);
                    BridgeScopes.Children.Add(new Border { Style = (Style)FindResource("Panel"), Child = card });
                    continue;
                }
                if (enabled)
                {
                    var status = new TextBlock { Text = BridgeSummary(item), TextWrapping = TextWrapping.Wrap,
                        Margin = new Thickness(0, 4, 0, 0) };
                    System.Windows.Automation.AutomationProperties.SetAutomationId(status, $"BridgeStatus-{item.Id}");
                    bridgeStatus[item.Id] = (item, status);
                    card.Children.Add(status);
                }
                var actions = new WrapPanel { Margin = new Thickness(0, 8, 0, 0) };
                var access = new CheckBox { IsChecked = enabled, Content = "Allow bridge", IsEnabled = !item.Paused && item.SkillsEnabled };
                async void ChangeBridgeAccess(object sender, RoutedEventArgs e) => await RunAsync(async () =>
                {
                    bool allow = access.IsChecked == true;
                    access.IsChecked = enabled;
                    var current = await Client.RequestAsync("list");
                    var verified = current.Items("activations").Select(Installation.From).SingleOrDefault(row => row.Id == item.Id);
                    if (verified != item with { Expanded = false, Failure = null })
                        throw new InvalidOperationException("The installation changed. Refresh installations first.");
                    var entry = ActivityJournal.Start(runtime, allow ? "Enable bridge" : "Turn off bridge", item.Root);
                    try { await Task.Run(() => store.SetEnabled(item.Id, item.Root, allow)); }
                    catch { ActivityJournal.Finish(entry, "Failed"); throw; }
                    ActivityJournal.Finish(entry, "Completed");
                    await RefreshBridgeScopesAsync();
                });
                access.Checked += ChangeBridgeAccess;
                access.Unchecked += ChangeBridgeAccess;
                var open = new Button { Content = "Pairings and traffic" };
                System.Windows.Automation.AutomationProperties.SetAutomationId(open, $"BridgeAccess-{item.Id}");
                open.Click += (_, _) => OpenBridge(item);
                var createChats = new Button { Content = "New paired chats…", IsEnabled = enabled && !item.Paused && item.SkillsEnabled };
                System.Windows.Automation.AutomationProperties.SetAutomationId(createChats, $"NewChats-{item.Id}");
                createChats.Click += (_, _) => OpenBridge(item, newChats: true);
                actions.Children.Add(access);
                actions.Children.Add(createChats);
                actions.Children.Add(open);
                card.Children.Add(actions);
                BridgeScopes.Children.Add(new Border { Style = (Style)FindResource("Panel"), Child = card });
            }
        }
        catch (Exception e)
        {
            lastScopes = "";
            bridgeStatus.Clear();
            BridgeScopes.Children.Clear();
            BridgeScopes.Children.Add(Description(e.Message));
        }
        finally { readingScopes = false; }
    }

    private void ShowProjects(JsonNode[] members)
    {
        ProjectInventory.Children.Clear();
        foreach (var member in members)
        {
            var root = member.Str("root");
            var registration = settings.Installations?.FirstOrDefault(row =>
                row.State == "resolved" && row.Root.Equals(root, StringComparison.OrdinalIgnoreCase));
            var adapters = member.Strings("adapters");
            var state = adapters.Length > 0 ? string.Join(" + ", adapters) : registration is null ? "No verified package" : "Registered";
            var label = $"{member.Str("id")}   ·   {state}";
            var card = new DockPanel { Margin = new Thickness(0, 4, 0, 7) };
            if (registration is not null && registration.Id != Selected?.Id)
            {
                var inspect = new Button { Content = "Inspect project", VerticalAlignment = VerticalAlignment.Top };
                inspect.Click += (_, _) => SelectScope(registration);
                DockPanel.SetDock(inspect, Dock.Right);
                card.Children.Add(inspect);
            }
            card.Children.Add(new TextBlock { Text = label + "\n" + (root.Length > 0 ? root : "Path unverified"),
                TextWrapping = TextWrapping.Wrap, Style = (Style)FindResource("MutedText") });
            ProjectInventory.Children.Add(card);
        }
    }

    private async void Policy_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item) return;
        await RunAsync(async () =>
        {
            var policy = await Client.RequestAsync("policy", new { id = item.Id, path = item.Root });
            var own = policy.Strings("own").ToHashSet();
            var inherited = policy.Strings("inherited").ToHashSet();
            var dialog = Dialogs.WindowFor(this, "Policies · " + item.Id, 660, 690);
            var dock = new DockPanel { Margin = new Thickness(22) };
            var body = new StackPanel { Margin = new Thickness(0, 0, 8, 0) };
            void Heading(string text) => body.Children.Add(new TextBlock { Text = text, FontSize = 19,
                FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 6), TextWrapping = TextWrapping.Wrap });
            void Note(string text) => body.Children.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap,
                Style = (Style)FindResource("MutedText"), Margin = new Thickness(0, 0, 0, 10) });
            var fields = new Dictionary<string, CheckBox>();
            void Rule(string key, string text)
            {
                var field = new CheckBox { Content = text + (inherited.Contains(key) ? "  ·  Also inherited" : ""), IsChecked = own.Contains(key) };
                fields.Add(key, field);
                body.Children.Add(field);
            }
            Heading(item.Id + "   ·   " + item.Type);
            Note(item.Root + (item.Type == "workspace" ? "\nRestrictions apply to this workspace and its projects." : ""));
            foreach (var source in policy.Items("sources"))
                Note($"Inherited from {source.Str("id")} · {string.Join(", ", source.Strings("rules"))}\nLocal settings cannot lift inherited restrictions.");
            Heading("Installation safeguards");
            Rule("readOnly", "Block managed work, package changes and removal");
            Rule("protectRemoval", "Prevent uninstall and governance removal");
            Rule("protectPackages", "Prevent replacement of installed packages");
            Rule("blockCodex", "Block Codex package installation");
            Rule("blockClaude", "Block Claude package installation");
            Heading("Capability restrictions");
            Note("Restrictions apply to VAW 0.17 discovery and installation. Existing packages and native client sessions stay unchanged.");
            foreach (var option in policy.Strings("options")) Rule("deny/" + option, option);
            var skills = policy.Strings("skillOptions").Concat(own).Concat(inherited)
                .Where(rule => rule.StartsWith("hide/", StringComparison.Ordinal)).Distinct().Order().ToArray();
            if (skills.Length > 0)
            {
                Heading("Hide skills by adapter");
                Note("Checked skills are hidden from VAW discovery. Parent restrictions still apply.");
                foreach (var rule in skills) Rule(rule, rule[5..].Replace("/", "  ·  "));
            }
            var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
            var save = new Button { Content = "Save policies", Style = (Style)FindResource("Primary") };
            if (policy.Flag("inspectionOnly"))
            {
                save.IsEnabled = false;
                foreach (var field in fields.Values) field.IsEnabled = false;
                Note("This runtime predates 0.17. Policies are read-only.");
            }
            save.Click += (_, _) => dialog.DialogResult = true;
            actions.Children.Add(new Button { Content = "Cancel", IsCancel = true });
            actions.Children.Add(save);
            DockPanel.SetDock(actions, Dock.Bottom);
            dock.Children.Add(actions);
            dock.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            dialog.Content = dock;
            if (dialog.ShowDialog() != true) return;
            var rules = fields.Where(pair => pair.Value.IsChecked == true).Select(pair => pair.Key).ToArray();
            Status.Text = WorkingStatus;
            var result = await Client.RequestAsync("policy", new { id = item.Id, path = item.Root, apply = true, token = policy.Str("token"), rules });
            InvalidateDiscovery();
            await RefreshAsync(item.Id);
            Status.Text = $"{item.Id}  ·  {result.Strings("effective").Length} effective restrictions saved";
        }, loading: true);
    }
}
