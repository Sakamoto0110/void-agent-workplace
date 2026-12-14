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

    private void ScopeSearch_Changed(object sender, TextChangedEventArgs e)
    {
        if (IsLoaded) FilterInstallations();
    }

    private void FilterInstallations()
    {
        if (Installations.ItemsSource is not Installation[] entries) return;
        string filter = ScopeSearch.Text.Trim();
        Installations.Items.Filter = row => row is Installation item &&
            $"{item.Id} {item.Root} {item.Summary} {item.Profile}".Contains(filter, StringComparison.OrdinalIgnoreCase);
        ScopeCount.Text = $"{Installations.Items.Count} of {entries.Length} registrations  ·  Filter below";
        if (Installations.SelectedIndex < 0 && Installations.Items.Count > 0) Installations.SelectedIndex = 0;
    }

    private async Task RefreshBridgeScopesAsync()
    {
        if (readingScopes || !fresh || client is null) return;
        readingScopes = true;
        try
        {
            var runtime = client.Runtime;
            var scopes = settings.Installations?.Where(row => row.State == "resolved").ToArray() ?? [];
            var store = new BridgeStore(runtime);
            var snapshot = await Task.Run(() => scopes.Select(item =>
                (item, enabled: store.IsEnabled(item.Id, item.Root))).ToArray());
            if (runtime != client?.Runtime || !fresh) return;
            string key = runtime + string.Join('|', snapshot.Select(row => $"{row.item} {row.enabled}"));
            if (lastScopes == key && BridgeScopes.Children.Count > 0) return;
            lastScopes = key;
            BridgeScopes.Children.Clear();
            if (scopes.Length == 0)
                BridgeScopes.Children.Add(Description("Register a project or workspace to enable bridge access."));
            foreach (var (item, enabled) in snapshot)
            {
                var card = new StackPanel();
                card.Children.Add(new TextBlock { Text = item.Id, FontWeight = FontWeights.SemiBold, FontSize = 16 });
                card.Children.Add(new TextBlock { Text = item.Summary + "\n" + item.Root,
                    TextWrapping = TextWrapping.Wrap, Style = (Style)FindResource("MutedText") });
                var actions = new WrapPanel { Margin = new Thickness(0, 8, 0, 0) };
                var access = new CheckBox { IsChecked = enabled, Content = "Allow bridge", IsEnabled = !item.Paused && item.SkillsEnabled };
                async void ChangeBridgeAccess(object sender, RoutedEventArgs e) => await RunAsync(async () =>
                {
                    bool allow = access.IsChecked == true;
                    access.IsChecked = enabled;
                    var current = await Client.RequestAsync("list");
                    var verified = current.Items("activations").Select(Installation.From).SingleOrDefault(row => row.Id == item.Id);
                    if (verified != item) throw new InvalidOperationException("The installation changed. Refresh installations first.");
                    var entry = ActivityJournal.Start(runtime, allow ? "Enable bridge" : "Turn off bridge", item.Root);
                    try { await Task.Run(() => store.SetEnabled(item.Id, item.Root, allow)); }
                    catch { ActivityJournal.Finish(entry, "Failed"); throw; }
                    ActivityJournal.Finish(entry, "Completed");
                    await RefreshBridgeScopesAsync();
                });
                access.Checked += ChangeBridgeAccess;
                access.Unchecked += ChangeBridgeAccess;
                var open = new Button { Content = "Pairings and traffic" };
                open.Click += (_, _) => OpenBridge(item);
                actions.Children.Add(access);
                actions.Children.Add(open);
                card.Children.Add(actions);
                BridgeScopes.Children.Add(new Border { Style = (Style)FindResource("Panel"), Child = card });
            }
        }
        catch (Exception e)
        {
            lastScopes = "";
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
                inspect.Click += (_, _) => { ScopeSearch.Clear(); Installations.SelectedItem = registration; };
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
            Heading("Exclude capabilities from future installations");
            Note("Existing packages stay in place. Use Edit project configuration to review and apply a smaller selection.");
            foreach (var option in policy.Strings("options")) Rule("deny/" + option, option);
            var actions = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
            var save = new Button { Content = "Save policies", Style = (Style)FindResource("Primary") };
            save.Click += (_, _) => dialog.DialogResult = true;
            actions.Children.Add(new Button { Content = "Cancel", IsCancel = true });
            actions.Children.Add(save);
            DockPanel.SetDock(actions, Dock.Bottom);
            dock.Children.Add(actions);
            dock.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            dialog.Content = dock;
            if (dialog.ShowDialog() != true) return;
            var rules = fields.Where(pair => pair.Value.IsChecked == true).Select(pair => pair.Key).ToArray();
            var result = await Client.RequestAsync("policy", new { id = item.Id, path = item.Root, apply = true, token = policy.Str("token"), rules });
            InvalidateDiscovery();
            await RefreshAsync(item.Id);
            Status.Text = $"{item.Id}  ·  {result.Strings("effective").Length} effective restrictions saved";
        });
    }
}
