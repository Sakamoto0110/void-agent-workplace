using System.Diagnostics;
using System.IO;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Vaw.Bridge;

namespace Vaw.Setup;

public partial class MainWindow : Window
{
    private LocalSettings settings = LocalSettings.Read();
    private VawClient? client;
    private JsonObject? globalCatalog;
    private JsonObject? discovery;
    private JsonObject? preview;
    private string gitRoot = "";
    private readonly HashSet<string> disabledCapabilities = new(StringComparer.Ordinal);
    private readonly HashSet<string> excludedSkills = new(StringComparer.Ordinal);
    private string? draftRoot;
    private string? draftProfile;
    private (string Profile, bool Local)? assistedBinding;
    private CatalogOrder catalogOrder = CatalogOrder.AvailableFirst;
    private JsonNode? editableConfiguration;
    private (string Root, string Codex, string Claude)? updateDestinations;
    private bool busy;
    private bool fresh;
    private bool inspectionOnly;
    private bool rendering;
    private readonly Dictionary<string, BridgeWindow> bridgeWindows = [];

    public MainWindow()
    {
        InitializeComponent();
        navigator = new ScopeNavigator(Installations, ScopeSearch, ScopeCount);
        InitializeMonitoring();
        Loaded += async (_, _) => await RunAsync(StartAsync, loading: true);
    }

    private string Type => WorkspaceType.IsChecked == true ? "Workspace" : "Project";
    private Installation? Selected => Installations.SelectedItem as Installation;
    private bool HasProjectPlan => discovery.Str("status") == "planned";
    private bool HasProjectProfile => discovery.Str("status") is "planned" or "selection_blocked";
    private JsonNode? ReferenceCatalog => HasProjectProfile ? discovery?["referenceCatalog"] : globalCatalog;
    private VawClient Client => client ?? throw new InvalidOperationException("Connect a VAW runtime and PowerShell 7.5 or later in Runtime settings.");
    private string[] Agents => new[] { CodexAgent.IsChecked == true ? "codex" : "", ClaudeAgent.IsChecked == true ? "claude" : "" }
        .Where(agent => agent.Length > 0).ToArray();

    private const string LoadingStatus = "Loading…";
    private const string WorkingStatus = "Working…";
    private bool ShowingProgress => Status.Text is LoadingStatus or WorkingStatus;

    private async Task RunAsync(Func<Task> action, bool loading = false)
    {
        if (busy) return;
        busy = true;
        SetupPane.IsEnabled = InstalledPane.IsEnabled = McpPane.IsEnabled = false;
        ToolButtons.IsEnabled = AdvancedButton.IsEnabled = SettingsButton.IsEnabled = false;
        BusyIndicator.Visibility = Visibility.Visible;
        Status.Text = loading ? LoadingStatus : WorkingStatus;
        try
        {
            await action();
            if (ShowingProgress) Status.Text = "Ready";
        }
        catch (Exception e)
        {
            Status.Text = e.GetBaseException().Message;
            MessageBox.Show(this, Status.Text, Title, MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally
        {
            busy = false;
            SetupPane.IsEnabled = InstalledPane.IsEnabled = McpPane.IsEnabled = true;
            ToolButtons.IsEnabled = AdvancedButton.IsEnabled = SettingsButton.IsEnabled = true;
            BusyIndicator.Visibility = Visibility.Collapsed;
        }
    }

    private async Task StartAsync()
    {
        if (ShowingProgress) Status.Text = LoadingStatus;
        fresh = false;
        UpdateToolMenus();
        client = null;
        BridgeScopes.Children.Clear();
        McpClients.Content = null;
        ActivityList.ItemsSource = null;
        draftRoot = null;
        globalCatalog = null;
        assistedBinding = null;
        InvalidateDiscovery();
        string root = VawClient.IsVawRoot(settings.Root) ? settings.Root : VawClient.FindVawRoot() ?? "";
        Installations.ItemsSource = settings.Root == root ? settings.Installations ?? [] : [];
        string? powershell = await VawClient.FindPowerShellAsync(settings.PowerShell);
        if (powershell is null || !VawClient.IsVawRoot(root))
        {
            Status.Text = powershell is null ? "PowerShell 7.5+ is unavailable. Open Runtime settings to locate or repair it."
                : "Choose the VAW runtime folder in Runtime settings.";
            InstalledSummary.Text = settings.Checked is { } checkedAt && settings.Root == root
                ? $"Cached installations from {checkedAt.ToLocalTime():g}. Connect the runtime to manage them."
                : "Connect the runtime to load installations.";
            UpdateInstallationDetails();
            return;
        }
        client = new VawClient(root, powershell);
        // Wait for the runtime to identify the selected generation before attaching any client controls.
        inspectionOnly = true;
        SetupTab.IsEnabled = McpTab.IsEnabled = false;
        try { globalCatalog = await Client.RequestAsync("catalog"); }
        catch (Exception e) { Status.Text = "Catalog unavailable. Check runtime version. " + e.Message; }
        RenderChoices();
        DetailTabs.SelectedItem = CapabilityDetails;
        await RefreshAsync();
    }

    private async Task RefreshAsync(string? select = null)
    {
        if (ShowingProgress) Status.Text = LoadingStatus;
        string? id = select ?? Selected?.Id;
        fresh = false;
        UpdateToolMenus();
        UpdateInstallationDetails();
        JsonObject answer = await Client.RequestAsync("list");
        runtimeVersion = answer.Str("version");
        inspectionOnly = answer["inspectionOnly"]?.GetValue<bool>() != false;
        SetupTab.IsEnabled = McpTab.IsEnabled = !inspectionOnly;
        if (inspectionOnly)
        {
            McpClients.Content = null;
            BridgeScopes.Children.Clear();
            MainTabs.SelectedItem = InstalledTab;
        }
        else if (McpClients.Content is null)
            McpClients.Content = BridgeWindow.CreateStandalone(this, Client);
        Installation[] entries = answer.Items("activations").Select(Installation.From)
            .Select(row => InstallationFailure.Restore(row, settings, Client.Runtime)).ToArray();
        settings = settings with { Root = Client.Runtime, Installations = entries, Checked = DateTimeOffset.Now };
        try { settings.Write(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Status.Text = "Installations loaded. " + e.Message; }
        fresh = true;
        navigator.Bind(entries, id);
        UpdateToolMenus();
        await RefreshBridgeLinksAsync();
        if (McpTab.IsSelected) await RefreshBridgeScopesAsync();
        if (inspectionOnly)
        {
            string selection = answer.Str("selectedVersion");
            string selected = selection.Length > 0 ? $"  ·  Selected {selection}" : "";
            Status.Text = $"Inspection only  ·  VAW {answer.Str("version")}{selected}";
        }
        else if (ShowingProgress) Status.Text = $"VAW {answer.Str("version")}  ·  {Client.Runtime}";
        UpdateInstallationDetails();
    }

    private async void Settings_Click(object sender, RoutedEventArgs e)
    {
        var window = Dialogs.WindowFor(this, "Runtime settings", 680, 390);
        var form = new StackPanel { Margin = new Thickness(20) };
        var root = new TextBox { Text = client?.Runtime ?? settings.Root };
        var shell = new TextBox { Text = settings.PowerShell };
        form.Children.Add(new TextBlock { Text = "VAW runtime folder", Margin = new Thickness(0, 0, 0, 5) });
        form.Children.Add(PathPicker(root, "Browse…", () => Dialogs.PickFolder("Choose a VAW root", root.Text)));
        form.Children.Add(new TextBlock { Text = "PowerShell executable override", Margin = new Thickness(0, 8, 0, 5) });
        form.Children.Add(PathPicker(shell, "Locate pwsh.exe", () => Dialogs.PickFile("Choose PowerShell 7", "PowerShell executable|pwsh.exe")));
        form.Children.Add(new TextBlock { Text = "Leave this field empty to detect an installation or use the bundled runtime.",
            Style = (Style)FindResource("MutedText"), Margin = new Thickness(0, 4, 0, 9) });
        var buttons = new WrapPanel();
        var download = new Button { Content = "PowerShell releases" };
        download.Click += (_, _) => Process.Start(new ProcessStartInfo("https://github.com/PowerShell/PowerShell/releases")
            { UseShellExecute = true });
        buttons.Children.Add(download);
        var repair = new Button { Content = "Repair portable PowerShell…" };
        var archive = new Button { Content = "Use release ZIP…" };
        var repairState = new TextBlock { Margin = new Thickness(0, 6, 0, 0) };
        async Task RepairAsync(string? archivePath)
        {
            repair.IsEnabled = false;
            archive.IsEnabled = false;
            repairState.Text = "Verifying and unpacking the portable runtime…";
            try
            {
                shell.Text = await PortablePowerShell.RepairAsync(archivePath);
                repairState.Text = "Portable PowerShell verified. Select Save and verify.";
            }
            catch (Exception e) { repairState.Text = e.GetBaseException().Message; }
            finally { repair.IsEnabled = archive.IsEnabled = true; }
        }
        repair.Click += async (_, _) =>
        {
            if (MessageBox.Show(window, "Download the official PowerShell 7.6.9 Windows x64 archive from GitHub?",
                "Repair portable PowerShell", MessageBoxButton.OKCancel) == MessageBoxResult.OK)
                await RepairAsync(null);
        };
        archive.Click += async (_, _) =>
        {
            if (Dialogs.PickFile("Select the official PowerShell 7.6.9 Windows x64 ZIP", "PowerShell ZIP|*.zip") is { } zip)
                await RepairAsync(zip);
        };
        buttons.Children.Add(repair);
        buttons.Children.Add(archive);
        var save = new Button { Content = "Save and verify", IsDefault = true, Style = (Style)FindResource("Primary") };
        save.Click += (_, _) => window.DialogResult = true;
        buttons.Children.Add(save);
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true });
        form.Children.Add(buttons);
        form.Children.Add(repairState);
        window.Content = form;
        if (window.ShowDialog() != true) return;
        await RunAsync(async () =>
        {
            if (root.Text.Length > 0 && !VawClient.IsVawRoot(root.Text.Trim()))
                throw new InvalidOperationException("Select the folder containing version.json, vaw.ps1 and Activate.ps1.");
            if (shell.Text.Length > 0 && (!File.Exists(shell.Text.Trim()) ||
                !Path.GetFileName(shell.Text.Trim()).Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("Select an existing pwsh.exe, or leave the field empty.");
            bool same = settings.Root.Equals(root.Text.Trim(), StringComparison.OrdinalIgnoreCase);
            settings = settings with
            {
                Root = root.Text.Trim(), PowerShell = shell.Text.Trim(),
                Installations = same ? settings.Installations : null, Checked = same ? settings.Checked : null
            };
            settings.Write();
            InvalidateDiscovery();
            foreach (var window in bridgeWindows.Values.ToArray()) window.Close();
            await StartAsync();
        });
    }

    private static DockPanel PathPicker(TextBox text, string label, Func<string?> select)
    {
        var panel = new DockPanel();
        var button = new Button { Content = label };
        button.Click += (_, _) => { if (select() is { } path) text.Text = path; };
        DockPanel.SetDock(button, Dock.Right);
        panel.Children.Add(button);
        panel.Children.Add(text);
        return panel;
    }

    private void Intent_Changed(object sender, RoutedEventArgs e)
    {
        if (!IsLoaded || rendering) return;
        if (sender == TargetPath || sender == LocalBinding || sender == ProfileId || sender == RemoteName ||
            sender == ProfilesPath || sender == BindingsPath) assistedBinding = null;
        if (sender == TargetPath) updateDestinations = null;
        InvalidateDiscovery();
    }

    private void TargetType_Changed(object sender, RoutedEventArgs e)
    {
        if (!IsLoaded) return;
        assistedBinding = null;
        updateDestinations = null;
        ProjectAdvanced.Visibility = Type == "Workspace" ? Visibility.Collapsed : Visibility.Visible;
        InvalidateDiscovery();
    }

    private void InvalidateDiscovery()
    {
        bool hadProjectProfile = HasProjectProfile;
        discovery = null;
        InvalidateReview();
        gitRoot = "";
        InstallationPlan.Visibility = Visibility.Collapsed;
        WorkspaceDiscovery.Visibility = Visibility.Collapsed;
        InitGit.Visibility = Visibility.Collapsed;
        UseRoot.Visibility = Visibility.Collapsed;
        BindingOptions.Visibility = Visibility.Collapsed;
        TargetSummary.Visibility = Visibility.Visible;
        TargetSummary.Text = "Choose a folder, then select Discover.";
        DiscoverButton.Style = (Style)FindResource("Primary");
        if (hadProjectProfile || globalCatalog is null) RenderChoices();
    }

    private void BrowseTarget_Click(object sender, RoutedEventArgs e)
    {
        if (Dialogs.PickFolder("Choose project or workspace", TargetPath.Text) is { } path)
            TargetPath.Text = path;
    }

    private async void Discover_Click(object sender, RoutedEventArgs e) => await RunAsync(() => DiscoverAsync(), loading: true);

    private async Task DiscoverAsync(string[]? savedCapabilityVersions = null)
    {
        if (ShowingProgress) Status.Text = LoadingStatus;
        Details.IsExpanded = false;
        SetupScroll.ScrollToTop();
        InvalidateDiscovery();
        string path = TargetPath.Text.Trim();
        if (path.Length == 0)
        {
            globalCatalog = await Client.RequestAsync("catalog");
            RenderChoices();
            TargetSummary.Text = "Choose a project or workspace folder to continue.";
            return;
        }
        JsonObject probe = await Client.RequestAsync("probe", new { path, type = Type });
        if (Type == "Workspace")
        {
            discovery = probe;
            var members = probe.Items("members").Select(row => new WorkspaceFolder(row.Str("root"), true))
                .Concat(probe.Strings("folders").Select(folder => new WorkspaceFolder(folder, false))).ToArray();
            WorkspaceMembers.ItemsSource = members;
            WorkspaceMembers.SelectedIndex = members.Length > 0 ? 0 : -1;
            var definitions = probe.Items("definitions").ToArray();
            GovernedProfiles.Visibility = definitions.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            MemberInstallActions.Visibility = definitions.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            WorkspaceSummary.Text = definitions.Length == 0
                ? "Select Git members to install their profiles together, or configure a member individually."
                : "Workspace definitions found: " + string.Join(", ", definitions.Select(row => row.Str("id"))) +
                    ". The governed profiles determine member capabilities.";
            TargetSummary.Text = $"{probe.Items("members").Count()} Git repositories found in {probe.Str("root")}.";
            WorkspaceDiscovery.Visibility = Visibility.Visible;
            return;
        }

        gitRoot = probe.Str("repositoryRoot");
        if (probe.Str("status") == "git_required")
        {
            InitGit.Visibility = Visibility.Visible;
            TargetSummary.Text = "Git repository required. Initialize this project locally to discover its profile.";
            Status.Text = "Waiting for a Git repository.";
            return;
        }
        if (!Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar).Equals(gitRoot.TrimEnd(Path.DirectorySeparatorChar),
            StringComparison.OrdinalIgnoreCase))
        {
            UseRoot.Visibility = Visibility.Visible;
            TargetSummary.Text = "Git root found: " + gitRoot;
            return;
        }

        if (probe.Str("status") != "repository") throw new InvalidOperationException("The folder did not resolve to a Git project.");
        await RefreshProjectPlanAsync(savedCapabilityVersions);
    }

    private async Task RefreshProjectPlanAsync(string[]? savedCapabilityVersions = null)
    {
        InvalidateReview();
        var request = ProjectRequest();
        request["draftRoot"] = draftRoot;
        request["draftProfile"] = draftProfile;
        request["disabledCapabilities"] = disabledCapabilities.ToArray();
        if (savedCapabilityVersions is not null) request["savedCapabilityVersions"] = savedCapabilityVersions;
        try
        {
            discovery = await Client.RequestAsync("discover", request);
        }
        catch
        {
            InvalidateDiscovery();
            throw;
        }
        BindingOptions.Visibility = Visibility.Collapsed;
        if (discovery.Str("status") == "profile_required")
        {
            OfferBindings(discovery);
            RenderChoices();
            return;
        }
        string root = discovery.Str("repositoryRoot");
        string profile = discovery.Str("profileId");
        if (!root.Equals(draftRoot, StringComparison.OrdinalIgnoreCase) || profile != draftProfile)
        {
            draftRoot = root;
            draftProfile = profile;
            string[] savedAgents = discovery.Strings("installedAgents");
            CodexAgent.IsChecked = IsAvailableAgent("codex", savedAgents);
            ClaudeAgent.IsChecked = IsAvailableAgent("claude", savedAgents);
        }
        excludedSkills.Clear();
        excludedSkills.UnionWith(discovery.Strings("excludedSkills"));
        disabledCapabilities.Clear();
        disabledCapabilities.UnionWith(discovery.Strings("disabledCapabilities"));
        TargetSummary.Visibility = Visibility.Collapsed;
        DiscoverButton.Style = (Style)FindResource(typeof(Button));
        RenderChoices();
    }

    private void OfferBindings(JsonObject selection)
    {
        TargetSummary.Visibility = Visibility.Visible;
        DiscoverButton.Style = (Style)FindResource("Primary");
        string remote = selection.Str("remoteName");
        string[] profiles = selection.Strings("profiles");
        TargetSummary.Text = profiles.Length > 0 ? $"Choose an approved profile for the Git remote '{remote}'."
            : selection["profiles"] is not null
                ? $"No loaded profile accepts the Git remote '{remote}'. You can use a local profile or load an approved profile under View details → Paths and binding."
                : $"Choose an approved profile for the Git remote '{remote}' under View details → Paths and binding, or use a local profile.";
        BindingOptions.Children.Clear();
        foreach (string profile in profiles) AddOption($"Use {profile}", profile, false);
        AddOption("Use local profile", "", true);
        BindingOptions.Visibility = Visibility.Visible;
        Status.Text = "Choose a profile to continue discovery.";

        void AddOption(string label, string profile, bool local)
        {
            var button = new Button { Content = label };
            button.Click += async (_, _) => await RunAsync(async () =>
            {
                assistedBinding = (profile, local);
                await DiscoverAsync();
            }, loading: true);
            BindingOptions.Children.Add(button);
        }
    }

    private bool IsAvailableAgent(string agent, string[] savedAgents) =>
        (savedAgents.Length == 0 || savedAgents.Contains(agent)) &&
        discovery.Strings("foundationAdapters").Contains(agent);

    private async void UseRoot_Click(object sender, RoutedEventArgs e)
    {
        TargetPath.Text = gitRoot;
        await RunAsync(() => DiscoverAsync(), loading: true);
    }

    private async void InitGit_Click(object sender, RoutedEventArgs e)
    {
        string path = TargetPath.Text.Trim();
        if (MessageBox.Show(this, "Initialize a local Git repository in this folder?\n\n" + path, "Initialize Git",
            MessageBoxButton.OKCancel, MessageBoxImage.Question) != MessageBoxResult.OK) return;
        await RunAsync(async () =>
        {
            await Client.RequestAsync("initialize-git", new { path, confirmed = true });
            await DiscoverAsync();
        });
    }

    private async void ConfigureMember_Click(object sender, RoutedEventArgs e)
    {
        if (WorkspaceMembers.SelectedItem is not WorkspaceFolder member) return;
        ProjectType.IsChecked = true;
        TargetPath.Text = member.Path;
        await RunAsync(() => DiscoverAsync(), loading: true);
    }

    private void GovernedProfiles_Click(object sender, RoutedEventArgs e)
    {
        string report = string.Join("\n\n", discovery.Items("definitions").Select(definition =>
            definition.Str("id") + " · Revision " + definition.Str("revision") + " · VAW " + definition.Str("platformVersion") + "\n" +
            string.Join("\n\n", definition.Items("members").Select(member => member.Str("id") + "\n" +
                string.Join("\n", member.Items("catalogs").Select(catalog =>
                    catalog.Str("agent") + ": " + string.Join(", ", catalog.Strings("capabilityIds")) + "\n" +
                    string.Join("\n", catalog.Items("skills").Select(skill => skill.Str("name") + " — " + skill.Str("description")))))))));
        Dialogs.Report(this, "Governed workspace profiles", report);
    }

    private async void WorkspaceInstall_Click(object sender, RoutedEventArgs e)
    {
        if (discovery?.Str("type") != "workspace") return;
        string[] members = WorkspaceMembers.SelectedItems.OfType<WorkspaceFolder>()
            .Where(member => member.IsRepository).Select(member => member.Path).ToArray();
        string[] agents = new[] { WorkspaceCodex.IsChecked == true ? "codex" : "", WorkspaceClaude.IsChecked == true ? "claude" : "" }
            .Where(agent => agent.Length > 0).ToArray();
        await RunAsync(async () =>
        {
            string path = discovery.Str("root");
            string activationId = ActivationId.Text.Trim();
            var plan = await Client.RequestAsync("workspace-members-preview", new { path, activationId, members, agents });
            string summary = string.Join("\n\n", plan.Items("members").Select(row =>
                row.Str("root") + " · " + row.Str("profile") + " r" + row.Str("revision") +
                "\n" + string.Join("\n", row.Strings("destinations")) +
                "\n" + string.Join("\n", row.Strings("skills")) +
                (row.Flag("available") ? "" : "\nAn adapter is unavailable.")));
            if (plan.Items("members").Any(row => !row.Flag("available")))
            {
                Dialogs.Report(this, "Workspace plan", summary);
                return;
            }
            if (!Dialogs.Review(this, "Review workspace member installation", summary, "Apply installation")) return;
            Status.Text = WorkingStatus;
            var result = await Client.RequestAsync("workspace-members-apply", new { path, activationId, members, agents, token = plan.Str("token") });
            var bridge = await FinishRegistrationAsync(result.Str("id"), path, EnableWorkspaceBridge.IsChecked == true);
            Status.Text = "Workspace setup " + result.Str("status") + "." + bridge;
            Dialogs.Report(this, "Workspace installation receipts", result.Format());
        }, loading: true);
    }

    private async void RegisterWorkspace_Click(object sender, RoutedEventArgs e)
    {
        if (discovery?.Str("type") != "workspace") return;
        string path = discovery.Str("root");
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("activate-workspace", new { path, activationId = ActivationId.Text.Trim() });
            string id = result["activation"].Str("id");
            var bridge = await FinishRegistrationAsync(id, path, EnableWorkspaceBridge.IsChecked == true);
            Status.Text = "Workspace registered. Open a member to configure its project adapters." + bridge;
        });
    }

    private Dictionary<string, object?> ProjectRequest()
    {
        string[] capabilities = discovery.Strings("capabilityIds");
        bool useLocal = assistedBinding?.Local == true || LocalBinding.IsChecked == true;
        return new()
        {
            ["excludedSkills"] = excludedSkills.ToArray(),
            ["reviewToken"] = preview.Str("reviewToken"),
            ["expectedSkills"] = preview?.Items("adapterCatalogs").ToDictionary(row => row.Str("id"),
                row => row["catalog"].Items("skills").Select(s => s.Str("name")).ToArray()),
            ["path"] = TargetPath.Text.Trim(), ["agents"] = Agents, ["capabilities"] = capabilities,
            ["local"] = useLocal, ["profileId"] = assistedBinding?.Profile ?? ProfileId.Text.Trim(),
            ["profilesPath"] = ProfilesPath.Text.Trim(), ["bindingsPath"] = BindingsPath.Text.Trim(),
            ["remoteName"] = assistedBinding?.Local == true ? "" : RemoteName.Text.Trim(),
            ["destinations"] = new Dictionary<string, string> { ["codex"] = CodexDestination.Text.Trim(), ["claude"] = ClaudeDestination.Text.Trim() },
            ["expectedDestinations"] = preview?.Items("adapterCatalogs").ToDictionary(row => row.Str("id"), row => row.Str("destination")),
            ["activationId"] = ActivationId.Text.Trim(), ["replace"] = ReplacingAdapters,
            ["expectedRevision"] = preview.Str("profileRevision"), ["expectedProfile"] = preview.Str("profileId")
        };
    }

    private bool ReplacingAdapters => ReplaceAdapters.IsChecked == true ||
        (discovery.Strings("installedAgents").Length > 0 && discovery.Str("repositoryRoot").Equals(TargetPath.Text.Trim(), StringComparison.OrdinalIgnoreCase)
            && CodexDestination.Text.Trim().Length == 0 && ClaudeDestination.Text.Trim().Length == 0) ||
        updateDestinations is { } update &&
        string.Equals(update.Root, TargetPath.Text.Trim(), StringComparison.OrdinalIgnoreCase) &&
        string.Equals(update.Codex, CodexDestination.Text.Trim(), StringComparison.OrdinalIgnoreCase) &&
        string.Equals(update.Claude, ClaudeDestination.Text.Trim(), StringComparison.OrdinalIgnoreCase);

    private IEnumerable<JsonNode> CatalogCapabilities() => ReferenceCatalog.Items("capabilities");
    private IEnumerable<JsonNode> Skills() => ReferenceCatalog.Items("skills");

    private static bool Available(JsonNode row) => row.Str("state") == "available";

    private enum CatalogOrder { AvailableFirst, UnavailableFirst, NameAscending, NameDescending }

    private void CatalogSort_Click(object sender, RoutedEventArgs e)
    {
        catalogOrder = catalogOrder switch
        {
            CatalogOrder.AvailableFirst => CatalogOrder.UnavailableFirst,
            CatalogOrder.UnavailableFirst => CatalogOrder.NameAscending,
            CatalogOrder.NameAscending => CatalogOrder.NameDescending,
            _ => CatalogOrder.AvailableFirst
        };
        CatalogSort.Content = catalogOrder switch
        {
            CatalogOrder.UnavailableFirst => "Unavailable first",
            CatalogOrder.NameAscending => "A–Z",
            CatalogOrder.NameDescending => "Z–A",
            _ => "Available first"
        };
        RenderChoices();
    }

    private IEnumerable<JsonNode> OrderCatalog(IEnumerable<JsonNode> rows, string nameField)
    {
        string Name(JsonNode row) => row.Str(nameField);
        var comparer = StringComparer.OrdinalIgnoreCase;
        return catalogOrder switch
        {
            CatalogOrder.AvailableFirst => rows.OrderByDescending(Available).ThenBy(Name, comparer),
            CatalogOrder.UnavailableFirst => rows.OrderBy(Available).ThenBy(Name, comparer),
            CatalogOrder.NameDescending => rows.OrderByDescending(Name, comparer),
            _ => rows.OrderBy(Name, comparer)
        };
    }

    private JsonNode[] SelectedAdapters(JsonNode? plan)
    {
        string[] agents = Agents;
        return plan.Items("adapterCatalogs").Where(row => agents.Contains(row.Str("id"))).ToArray();
    }

    private void RenderInstallationPlan(JsonNode[] adapters)
    {
        bool showPlan = HasProjectProfile && preview is null;
        InstallationPlan.Visibility = showPlan ? Visibility.Visible : Visibility.Collapsed;
        if (!showPlan) return;

        PlanProfile.Text = $"{discovery.Str("profileId")} · Revision {discovery.Str("profileRevision")}";
        PlanBinding.Text = discovery.Str("bindingKind") == "remote" ? "Remote binding" : "Local binding";
        PlanSkillsHeading.Visibility = adapters.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        PlanAdapters.ItemsSource = adapters.Select(adapter =>
        {
            var names = adapter["catalog"].Items("skills").Select(skill => skill.Str("name")).ToArray();
            return new PlannedAdapter(AdapterLabel(adapter), names.Length == 0 ? "No skills planned." : string.Join(", ", names));
        }).ToArray();
        bool missingInstalled = discovery.Strings("installedAgents").Except(Agents).Any();
        ReviewInstallation.IsEnabled = HasProjectPlan && adapters.Length > 0 && !missingInstalled;

        string notice = "";
        if (!ReferenceCatalog.Flag("independentSkills"))
            notice = "This runtime predates independent skill selection. Choose the updated VAW folder in Runtime settings.";
        if (!HasProjectPlan)
        {
            string[] reasons = CatalogCapabilities().Where(row => row.Flag("required") && !Available(row))
                .Select(row => $"{row.Str("id")}/{row.Str("version")} · {row.Str("reason")}").ToArray();
            notice = "Installation planning is blocked.\n" + string.Join("\n", reasons);
        }
        else if (missingInstalled)
            notice = "An installed adapter is blocked by policy. Review the policy before replacing packages.";
        else if (adapters.Length == 0)
            notice = "Choose at least one adapter under View details.";
        else
        {
            string[] issues = adapters.Select(AdapterIssue).Where(issue => issue.Length > 0).ToArray();
            if (issues.Length > 0) notice = string.Join("\n", issues);
            else if (discovery.Strings("installedAgents").Length > 0)
                notice = "Installed adapters stay selected. Choose individual skills or review replacement under Paths and binding.";
        }

        PlanNotice.Text = notice;
        PlanNotice.Visibility = notice.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private static string AdapterLabel(JsonNode adapter) => adapter.Str("id") == "codex" ? "Codex" : "Claude";

    private static string AdapterIssue(JsonNode adapter)
    {
        if (adapter.Str("action") == "blocked")
            return $"{AdapterLabel(adapter)} · {adapter.Str("destinationReason")} Package settings are under View details → Paths and binding.";
        if (!adapter.Flag("available"))
            return $"{AdapterLabel(adapter)} · {adapter.Str("reason")} " +
                string.Join(" ", adapter["catalog"].Items("diagnostics").Select(row => row.Str("message")));
        return "";
    }

    private void RenderChoices()
    {
        if (rendering) return;
        JsonNode[] adapters = SelectedAdapters(discovery);
        RenderInstallationPlan(adapters);
        Discovery.Visibility = ReferenceCatalog is null ? Visibility.Collapsed : Visibility.Visible;
        CapabilityDetails.IsEnabled = ReferenceCatalog is not null;
        SkillDetails.IsEnabled = ReferenceCatalog is not null;
        if (ReferenceCatalog is null)
        {
            DetailTabs.SelectedItem = PathDetails;
            return;
        }
        rendering = true;
        try
        {
            var capabilities = OrderCatalog(CatalogCapabilities(), "id").ToArray();
            var skills = OrderCatalog(Skills(), "name").ToArray();
            var selectedCapabilities = adapters.SelectMany(row => row["catalog"].Strings("capabilityIds")).ToHashSet(StringComparer.Ordinal);
            var installedAgents = discovery.Strings("installedAgents");
            CodexAgent.IsEnabled = !installedAgents.Contains("codex") && discovery.Strings("foundationAdapters").Contains("codex");
            ClaudeAgent.IsEnabled = !installedAgents.Contains("claude") && discovery.Strings("foundationAdapters").Contains("claude");
            var plannedSkills = adapters.SelectMany(adapter => adapter["catalog"].Items("skills")
                .Select(skill => (adapter.Str("id"), skill.Str("scope"), skill.Str("name")))).ToHashSet();
            ProfileChoices.Visibility = HasProjectPlan ? Visibility.Visible : Visibility.Collapsed;
            CatalogSummary.Text = $"VAW {ReferenceCatalog.Str("version")} catalog  ·  {capabilities.Length} capabilities  ·  {skills.Length} skills";
            if (HasProjectProfile)
            {
                CatalogSummary.Text += $"\nAvailable for this profile: {capabilities.Count(Available)} capabilities, {skills.Count(Available)} skills.";
                CatalogSummary.Text += HasProjectPlan
                    ? $"\nSelected capabilities: {selectedCapabilities.Count}  ·  Planned skills: {plannedSkills.Count}  ·  Selected adapters: {adapters.Length}"
                    : "\nInstallation planning is blocked by a required capability.";
            }
            else
                CatalogSummary.Text += "\nDiscover a project to evaluate which entries its profile supports.";
            CapabilityRows.Children.Clear();
            SkillRows.Children.Clear();
            foreach (var capability in capabilities)
            {
                string id = capability.Str("id");
                bool selected = Available(capability) && selectedCapabilities.Contains(id);
                string state = selected ? "selected" : capability.Str("state");
                var item = new CheckBox { Content = id + "  /  " + capability.Str("version"), IsChecked = selected,
                    IsEnabled = HasProjectPlan && Available(capability) && !capability.Flag("required") };
                item.Checked += async (_, _) => await RunAsync(() => ChangeCapabilitiesAsync([id], true, restoreSkills: true));
                item.Unchecked += async (_, _) => await RunAsync(() => ChangeCapabilitiesAsync([id], false));
                CapabilityRows.Children.Add(item);
                string reason = capability.Str("reason");
                string related = string.Join(", ", skills.Where(row => row.Strings("capabilityIds").Contains(id))
                    .Select(row => row.Str("name")).Distinct());
                string[] owners = adapters.Where(row => row["catalog"].Strings("capabilityIds").Contains(id)).Select(AdapterLabel).ToArray();
                if (owners.Length > 0 && owners.Length < adapters.Length) state = "selected for " + string.Join(" + ", owners);
                var group = skills.Where(row => row.Str("scope") == "platform" && row.Strings("capabilityIds").Contains(id))
                    .SelectMany(row => row.Strings("capabilityIds")).Where(key => key != id).Distinct().ToArray();
                if (group.Length > 0) related += "  ·  Shared with " + string.Join(", ", group);
                CapabilityRows.Children.Add(StateNote(state, reason.Length > 0 ? reason : related));
            }
            foreach (var skill in skills)
            {
                string agent = skill.Str("agent");
                string[] requirements = skill.Strings("capabilityIds");
                bool planned = plannedSkills.Contains((agent, skill.Str("scope"), skill.Str("name")));
                string state = planned ? "planned" : skill.Str("state");
                var item = new CheckBox
                {
                    Content = $"{skill.Str("name")}  ·  {agent}", IsChecked = planned,
                    IsEnabled = HasProjectPlan && Available(skill) && !skill.Flag("required") && ReferenceCatalog.Flag("independentSkills")
                };
                item.Checked += async (_, _) => await ToggleSkillAsync(skill, true);
                item.Unchecked += async (_, _) => await ToggleSkillAsync(skill, false);
                var row = new DockPanel();
                if (Available(skill))
                {
                    var details = new Button { Content = "Instructions", Padding = new Thickness(8, 3, 8, 3), MinHeight = 26 };
                    details.Click += async (_, _) => await RunAsync(async () =>
                    {
                        var request = HasProjectProfile ? ProjectRequest() : new Dictionary<string, object?>();
                        request["key"] = skill.Str("key");
                        JsonObject result = await Client.RequestAsync("catalog-detail", request);
                        string access = "Reads: " + string.Join(", ", result.Strings("readContracts")) +
                            "\nWrites: " + string.Join(", ", result.Strings("writeContracts"));
                        Dialogs.Report(this, skill.Str("name"), access + "\n\n" + result.Str("content"));
                    }, loading: true);
                    DockPanel.SetDock(details, Dock.Right);
                    row.Children.Add(details);
                }
                row.Children.Add(item);
                SkillRows.Children.Add(row);
                string description = skill.Str("description");
                if (description.Length > 0) SkillRows.Children.Add(Description(description));
                string reason = skill.Str("reason");
                SkillRows.Children.Add(StateNote(state, reason.Length > 0 ? reason :
                    requirements.Length == 0 ? "Provided by the selected profile." : "Requires " + string.Join(", ", requirements)));
            }
        }
        finally { rendering = false; }
    }

    private TextBlock Description(string value) => new()
    {
        Text = value, Style = (Style)FindResource("MutedText"), Margin = new Thickness(21, 0, 5, 8)
    };

    private TextBlock StateNote(string state, string reason)
    {
        string label = state.Length == 0 ? "Unknown" : char.ToUpperInvariant(state[0]) + state[1..];
        var note = Description(reason.Length == 0 ? label : $"{label} · {reason}");
        if (state is "frozen" or "blocked")
            note.Foreground = (Brush)FindResource("Error");
        return note;
    }

    private async Task ChangeCapabilitiesAsync(IEnumerable<string> requested, bool include, bool restoreSkills = false)
    {
        var optional = CatalogCapabilities().Where(row => Available(row) && !row.Flag("required"))
            .Select(row => row.Str("id")).ToHashSet(StringComparer.Ordinal);
        var affected = requested.Where(optional.Contains).ToHashSet(StringComparer.Ordinal);
        var groups = Skills().Where(row => Available(row) && row.Str("scope") == "platform" && Agents.Contains(row.Str("agent")))
            .Select(row => row.Strings("capabilityIds").Where(optional.Contains).ToArray()).ToArray();
        int oldCount;
        do
        {
            oldCount = affected.Count;
            foreach (var group in groups.Where(group => group.Any(affected.Contains))) affected.UnionWith(group);
            if (include && affected.Contains("baseline-propagation") && optional.Contains("baseline-management"))
                affected.Add("baseline-management");
            if (!include && affected.Contains("baseline-management") && optional.Contains("baseline-propagation"))
                affected.Add("baseline-propagation");
        } while (oldCount != affected.Count);
        if (include)
        {
            disabledCapabilities.ExceptWith(affected);
            if (restoreSkills)
                foreach (var skill in Skills().Where(s => Available(s) && s.Strings("capabilityIds").Any(affected.Contains)))
                    excludedSkills.Remove(skill.Str("agent") + "/" + skill.Str("name"));
        }
        else disabledCapabilities.UnionWith(affected);
        await RefreshProjectPlanAsync();
    }

    private async Task ToggleSkillAsync(JsonNode skill, bool include)
    {
        string agent = skill.Str("agent");
        if (include)
        {
            var adapter = agent == "codex" ? CodexAgent : ClaudeAgent;
            if (adapter.IsChecked != true && MessageBox.Show(this, $"Include {agent} with this skill?",
                "Enable adapter", MessageBoxButton.OKCancel) != MessageBoxResult.OK)
            {
                RenderChoices();
                return;
            }
            adapter.IsChecked = true;
        }
        await RunAsync(async () =>
        {
            string key = agent + "/" + skill.Str("name");
            if (include)
            {
                // Enabling an absent capability must not silently select the other adapter.
                var additions = skill.Strings("capabilityIds").Where(disabledCapabilities.Contains).ToHashSet();
                if (skill.Str("name") == "void-baseline-propagation" && disabledCapabilities.Contains("baseline-management"))
                    additions.Add("baseline-management");
                foreach (var other in Skills().Where(s => s.Str("agent") != agent && Available(s) &&
                             !s.Flag("required") && s.Strings("capabilityIds").Any(additions.Contains)))
                    excludedSkills.Add(other.Str("agent") + "/" + other.Str("name"));
                excludedSkills.Remove(key);
                if (skill.Str("name") == "void-baseline-propagation") excludedSkills.Remove(agent + "/void-baseline");
                await ChangeCapabilitiesAsync(skill.Strings("capabilityIds"), true);
            }
            else
            {
                excludedSkills.Add(key);
                await RefreshProjectPlanAsync();
            }
        });
    }

    private async void Choice_Changed(object sender, RoutedEventArgs e)
    {
        if (rendering || !IsLoaded || !HasProjectProfile) return;
        await RunAsync(() => RefreshProjectPlanAsync());
    }

    private async void ClearChoices_Click(object sender, RoutedEventArgs e) => await RunAsync(async () =>
    {
        excludedSkills.UnionWith(Skills().Where(s => Available(s) && !s.Flag("required"))
            .Select(s => s.Str("agent") + "/" + s.Str("name")));
        disabledCapabilities.UnionWith(CatalogCapabilities().Where(row => Available(row) && !row.Flag("required"))
            .Select(row => row.Str("id")));
        await RefreshProjectPlanAsync();
    });

    private async void ProfileChoices_Click(object sender, RoutedEventArgs e) => await RunAsync(async () =>
    {
        disabledCapabilities.Clear();
        excludedSkills.Clear();
        CodexAgent.IsChecked = IsAvailableAgent("codex", []);
        ClaudeAgent.IsChecked = IsAvailableAgent("claude", []);
        await RefreshProjectPlanAsync();
    });

    private void InvalidateReview()
    {
        preview = null;
        Review.Visibility = Visibility.Collapsed;
    }

    private void Customize_Click(object sender, RoutedEventArgs e)
    {
        Details.IsExpanded = true;
        DetailTabs.SelectedItem = sender is Button { Tag: "skills" } ? SkillDetails : CapabilityDetails;
        Details.BringIntoView(new Rect(0, 0, 1, 1));
    }

    private async void Preview_Click(object sender, RoutedEventArgs e) => await RunAsync(PreviewAsync, loading: true);

    private async Task PreviewAsync()
    {
        if (Agents.Length == 0) throw new InvalidOperationException("Choose Codex, Claude or both.");
        Details.IsExpanded = false;
        await RefreshProjectPlanAsync();
        if (!HasProjectPlan) return;
        preview = discovery;
        var chosen = SelectedAdapters(preview);
        bool available = chosen.Length > 0 && chosen.All(row => row.Flag("available") && row.Str("action") != "blocked");
        var summary = new List<string>
        {
            $"{preview.Str("repositoryRoot")}\n{preview.Str("profileId")} revision {preview.Str("profileRevision")}",
            "Capabilities shared by all selected adapters: " + string.Join(", ", preview.Strings("capabilityIds").Where(id =>
                chosen.All(row => row["catalog"].Strings("capabilityIds").Contains(id))))
        };
        if (preview.Strings("profileAdditions") is { Length: > 0 } additions)
            summary.Insert(1, $"Add to the project profile on Apply\n{preview.Str("definitionPath")}\n{string.Join(", ", additions)}");
        foreach (var adapter in chosen)
        {
            string label = adapter.Str("action") switch
            {
                "reuse" => " (reuse installed package)",
                "replace" => " (replace on apply)",
                _ => ""
            };
            summary.Add($"{AdapterLabel(adapter)} → {adapter.Str("destination")}{label}");
            if (AdapterIssue(adapter) is { Length: > 0 } issue) summary.Add(issue);
            var missing = preview.Strings("capabilityIds").Except(adapter["catalog"].Strings("capabilityIds")).ToArray();
            if (missing.Length > 0) summary.Add("Excluded for this adapter: " + string.Join(", ", missing));
            if (adapter.Flag("available"))
                summary.Add("Skills: " + string.Join(", ", adapter["catalog"].Items("skills").Select(row => row.Str("name"))));
        }
        ReviewSummary.Text = string.Join("\n\n", summary);
        ApplyButton.IsEnabled = available;
        InstallationPlan.Visibility = Visibility.Collapsed;
        Review.Visibility = Visibility.Visible;
        Review.BringIntoView();
    }

    private async void Apply_Click(object sender, RoutedEventArgs e)
    {
        if (preview is null) return;
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("activate-project", ProjectRequest());
            string id = result["activation"].Str("id");
            if (result.Str("status") != "completed")
            {
                Status.Text = "Project setup incomplete.";
                string error = result["setup"].Str("failure");
                Dialogs.Report(this, "Project setup incomplete", error.Length > 0 ? error : result.Str("message"));
                return;
            }
            var bridge = await FinishRegistrationAsync(id, result.Str("root"), EnableProjectBridge.IsChecked == true);
            Status.Text = $"Project setup {result.Str("status")}." + bridge;
            Dialogs.Report(this, "Installation receipt", result.Format());
        });
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await RunAsync(() => RefreshAsync(), loading: true);

    private async Task<string> FinishRegistrationAsync(string id, string root, bool enableBridge)
    {
        await RefreshAsync(id);
        MainTabs.SelectedItem = InstalledTab;
        if (!enableBridge) return "";
        // Setup may have activated a member with its own package receipt.
        // Its checkbox never grants access to the rest of the workspace.
        try
        {
            var item = settings.Installations?.SingleOrDefault(row => row.Id == id &&
                string.Equals(row.Root, root, StringComparison.OrdinalIgnoreCase));
            if (inspectionOnly || item == null || ToolOwner(item) is not { } owner ||
                item.Paused || !item.SkillsEnabled || owner.Paused || !owner.SkillsEnabled)
                throw new InvalidOperationException("Refresh the installation and check its owner.");
            string runtime = Client.Runtime;
            await Task.Run(() =>
            {
                var store = new BridgeStore(runtime).ForScope(owner.Id, owner.Root);
                if (item.IsMember && !store.IsEnabled(owner.Id, owner.Root))
                    throw new InvalidOperationException($"Allow the Bridge for {owner.Id} in MCP first.");
                store.SetEnabled(owner.Id, owner.Root, true, item.IsMember ? item.Root : null);
            });
            return "";
        }
        catch (Exception e) when (BridgeUnavailable(e))
        {
            return " Bridge access could not be enabled. " + e.Message +
                " New installations require offline provisioning when local Bridge storage is active.";
        }
    }

    private void Installation_Changed(object sender, SelectionChangedEventArgs e)
    {
        ConfigurationReview.Visibility = Visibility.Collapsed;
        editableConfiguration = null;
        UpdateInstallationDetails();
    }
    private void UpdateInstallationDetails()
    {
        if (!IsInitialized) return;
        var item = Selected;
        InstalledTitle.Text = item?.Id ?? "Select an installation";
        string cached = !fresh && settings.Checked is { } checkedAt ? $"\nCached on {checkedAt.ToLocalTime():g}. Verify the runtime to resume management." : "";
        InstalledSummary.Text = item is null ? (!fresh ? "Connect the runtime to load installations."
            : ScopeSearch.Text.Trim().Length > 0 ? "No matches. Try a different name or path." : "No installations registered in this runtime.")
            : $"{item.Summary}\n{item.Root}" + (item.Profile.Length == 0 ? "" : $"\nProfile: {item.Profile}") +
              (string.IsNullOrEmpty(item.Policy) ? "" : $"\nEffective restrictions: {item.Policy}") +
              (item.IsMember ? $"\nWorkspace: {item.OwnerId}" : "") +
              (string.IsNullOrWhiteSpace(item.Explanation) ? "" : $"\n{item.Explanation}") + cached;
        ShowInstallationHealth(item);
        bool resolved = fresh && item?.State == "resolved";
        bool independent = resolved && !inspectionOnly && item!.Setup != "workspace";
        LifecyclePause.IsEnabled = LifecycleDisable.IsEnabled = LifecycleResume.IsEnabled = independent;
        PolicyButton.Content = inspectionOnly ? "View policies" : item?.IsMember == true ? "Project policies & skills" : "Policies";
        LifecyclePause.Visibility = LifecycleDisable.Visibility = LifecycleResume.Visibility = SkillExposure.Visibility =
            independent ? Visibility.Visible : Visibility.Collapsed;
        SkillExposure.IsEnabled = independent && !item!.Paused;
        SkillExposure.Content = item?.SkillsEnabled == true ? "Hide skills" : "Show skills";
        SkillExposure.Tag = item?.SkillsEnabled == true ? "hide-skills" : "show-skills";
        InstalledActions.Visibility = resolved ? Visibility.Visible : Visibility.Collapsed;
        OpenScopeDeployments.IsEnabled = resolved && ToolOwner(item!) != null;
        UpdateScopeBridge();
        OptionalActions.Visibility = resolved ? Visibility.Visible : Visibility.Collapsed;
        UpdateMaintenanceActions(item);
    }

    private async void ReviewConfiguration_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item) return;
        await RunAsync(async () =>
        {
            var report = await Client.RequestAsync("review-configuration", new { id = item.Id, path = item.Root });
            var members = report.Items("members").ToArray();
            var notes = report.Strings("warnings");
            ConfigurationNotes.Text = members.Length == 0 ? string.Join("\n", notes.Append("No member packages were recorded."))
                : string.Join("\n", notes);
            ConfigurationNotes.Visibility = ConfigurationNotes.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            editableConfiguration = item.Type == "project" && members.Length == 1 && members[0]["edit"] is not null ? members[0] : null;
            EditConfiguration.Visibility = editableConfiguration is null ? Visibility.Collapsed : Visibility.Visible;
            ShowProjects(members);
            ShowInstalledRows(InstalledCapabilities, members, skills: false);
            ShowInstalledRows(InstalledSkills, members, skills: true);
            ShowConfigurationReview();
            Status.Text = $"{item.Id}  ·  Configuration loaded";
        }, loading: true);
    }

    private void ShowInstalledRows(StackPanel panel, JsonNode[] members, bool skills)
    {
        panel.Children.Clear();
        foreach (var member in members)
        {
            var details = new List<string> { member.Str("id") };
            if (member.Str("profileId") is { Length: > 0 } profile) details.Add($"{profile}/{member.Str("profileRevision")}");
            if (member.Str("version") is { Length: > 0 } version) details.Add("VAW " + version);
            string[] adapters = member.Strings("adapters");
            if (adapters.Length > 0) details.Add(string.Join(" + ", adapters));
            panel.Children.Add(new TextBlock
            {
                Text = string.Join("  ·  ", details), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 5, 0, 5)
            });
            foreach (string warning in member.Strings("warnings")) panel.Children.Add(StateNote("notice", warning));
            string field = skills ? "skills" : "capabilities";
            foreach (var row in member.Items(field).OrderBy(row => row.Str(skills ? "name" : "id"), StringComparer.OrdinalIgnoreCase))
            {
                string name = skills ? $"{row.Str("name")}  ·  {row.Str("agent")}" : $"{row.Str("id")}/{row.Str("version")}";
                panel.Children.Add(new TextBlock { Text = $"{name}  ·  {row.Str("selection")}" });
                string reason = row.Str("reason");
                if (skills && row.Str("description") is { Length: > 0 } description)
                    reason = string.Join("\n", new[] { reason, description }.Where(text => text.Length > 0));
                TextBlock note = StateNote(row.Str("state"), reason);
                note.TextWrapping = TextWrapping.Wrap;
                panel.Children.Add(note);
            }
        }
    }

    private async void EditInstalledConfiguration_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is { } item && editableConfiguration is { } configuration)
            await RunAsync(() => EditProfileAsync(item, configuration), loading: true);
    }

    private async Task EditProfileAsync(Installation item, JsonNode configuration)
    {
        var edit = configuration["edit"] ?? throw new InvalidOperationException("Review this installation through its governing workspace.");

        ProjectType.IsChecked = true;
        TargetPath.Text = item.Root;
        ActivationId.Text = item.Id;
        ProfileId.Text = configuration.Str("profileId");
        ProfilesPath.Clear();
        BindingsPath.Text = edit.Str("bindingsPath");
        RemoteName.Text = edit.Str("remoteName");
        LocalBinding.IsChecked = edit.Flag("local");
        CodexDestination.Text = edit["destinations"].Str("codex");
        ClaudeDestination.Text = edit["destinations"].Str("claude");
        ReplaceAdapters.IsChecked = false;
        EnableProjectBridge.IsChecked = false;
        assistedBinding = null;
        updateDestinations = (item.Root, CodexDestination.Text, ClaudeDestination.Text);
        draftRoot = null;
        MainTabs.SelectedItem = SetupTab;
        string[] enabled = configuration.Items("capabilities").Where(row => row.Str("selection") == "Enabled")
            .Select(row => $"{row.Str("id")}/{row.Str("version")}").ToArray();
        await DiscoverAsync(enabled);
        if (!HasProjectPlan) return;
        Details.IsExpanded = true;
        DetailTabs.SelectedItem = SkillDetails;
        Details.BringIntoView();
        Status.Text = $"Editing {item.Id} · Changes are saved only on Apply.";
    }

    private async void Lifecycle_Click(object sender, RoutedEventArgs e)
    {
        if (!fresh || Selected is not { } target || sender is not Button { Tag: string verb }) return;
        if (target.State != "resolved" && !(verb == "check" && target is { State: "broken", Failure: not null })) return;
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("lifecycle", new { id = target.Id, path = target.Root, verb });
            if (verb == "check")
            {
                Status.Text = $"{target.Id}  ·  Check  ·  {result.Str("status")}";
                if (!RecordInstallationCheck(target, result)) await RefreshAsync(target.Id);
                Dialogs.Report(this, target.Id, result.Format());
                return;
            }
            InvalidateDiscovery();
            await RefreshAsync(target.Id);
            Status.Text = $"{target.Id}  ·  {verb}  ·  {Selected?.StateLabel ?? result.Str("status")}";
            if (verb == "disable") Dialogs.Report(this, target.Id, result.Format());
        });
    }

    private async void Uninstall_Click(object sender, RoutedEventArgs e) => await RemoveAsync(false);
    private async void Purge_Click(object sender, RoutedEventArgs e) => await RemoveAsync(true);

    private async Task RemoveAsync(bool purge)
    {
        if (Selected is not { } item || !CanPreviewRemoval(item) || (!purge && item.State == "deleted")) return;
        await RunAsync(async () =>
        {
            var plan = await Client.RequestAsync("removal", new { id = item.Id, path = item.Root, purge, apply = false });
            if (!IsLoaded || Selected != item) return;
            string folder = plan.Str("governancePath");
            string token = plan.Str("previewToken");
            if (plan.Str("status") != "preview" || plan.Str("id") != item.Id ||
                plan.Str("action") != (purge ? "purge" : "delete") ||
                !string.Equals(folder, Path.Combine(item.Root, ".governance"), StringComparison.OrdinalIgnoreCase) ||
                token.Length != 64 || !token.All(char.IsAsciiHexDigitUpper))
                throw new InvalidOperationException("The removal plan does not match the selected installation. Refresh and try again.");
            var targets = RemovalTargets(item, plan, purge);
            string summary = $"{item.Root}\n\n{UninstallImpact(purge)}\n\n{targets[0].Details}";
            if (plan["inspectionOnly"]?.GetValue<bool>() != false)
            {
                foreach (var member in targets.Skip(1))
                    summary += $"\n\n{member.Id}  ·  {member.GovernancePath}\n{member.Effect}\n{member.Details}";
                Dialogs.Report(this, purge ? "Permanent uninstall preview" : "Uninstall preview",
                    "This runtime is available for inspection only. No files were changed.\n\n" + summary);
                return;
            }
            var review = item.Type == "workspace"
                ? Dialogs.WorkspaceRemovalReview(this, targets)
                : Dialogs.RemovalReview(this, item.Id, purge, folder, summary);
            if (review.ShowDialog() != true || !IsLoaded || !CanPreviewRemoval(item) || Selected != item) return;
            var request = ConfirmedRemoval(item, targets, token, review.Tag as PurgeAnswer);
            if (request == null) return;
            Status.Text = WorkingStatus;
            var result = await Client.RequestAsync("removal", request);
            InvalidateDiscovery();
            if (result.Str("status") is "deleted" or "purged")
                foreach (var target in targets.Where(t => t.Action != "detach"))
                    if (bridgeWindows.TryGetValue(target.Id, out var window)) window.Close();
            await RefreshAsync(item.Id);
            Status.Text = $"{item.Id}  ·  {result.Str("status")}";
        }, loading: true);
    }

    private async void Inventory_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item) return;
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("inventory", new { id = item.Id, path = item.Root });
            string summary = string.Join("\n\n", result.Items("repositories").Select(repo =>
                repo.Str("root") + "\n\nWorktrees\n" + string.Join("\n", repo.Strings("worktrees")) +
                "\n\nBranches\n" + string.Join("\n", repo.Strings("branches")) +
                (repo.Items("releases").Any() ? "\n\nWorktree release records\n" + repo["releases"].Format() : "")));
            Dialogs.Report(this, item.Id + " · Git inventory", summary.Length == 0 ? "No Git repositories found." : summary);
        }, loading: true);
    }

    private async void Artifacts_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item || Dialogs.PickFile("Choose the workspace-cleanup policy", "JSON policy|*.json") is not { } policy) return;
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("artifacts", new { id = item.Id, path = item.Root, policy });
            var report = await Task.Run(() => ArtifactReport.Read(result));
            if (report is null) Dialogs.Report(this, "Artifact report · JSON", result.Format());
            else new ArtifactReportWindow(report) { Owner = this }.ShowDialog();
        }, loading: true);
    }

    private void OpenBridge_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is { } item) OpenLinkedBridge(item);
    }

    private void OpenBridge(Installation item, bool newChats = false)
    {
        if (busy || inspectionOnly || client is null) return;
        var owner = ToolOwner(item);
        if (owner is null) { Status.Text = "Refresh the installation before opening Bridge."; return; }
        if (bridgeWindows.TryGetValue(owner.Id, out var existing))
        {
            if (item.IsMember) existing.SelectMember(item.Root);
            if (newChats) existing.ShowNewChats();
            existing.Activate();
            return;
        }
        var window = new BridgeWindow(this, Client, owner);
        if (item.IsMember) window.SelectMember(item.Root);
        if (newChats) window.ShowNewChats();
        bridgeWindows[owner.Id] = window;
        window.Closed += (_, _) => bridgeWindows.Remove(owner.Id);
        window.Show();
    }

    private sealed record PlannedAdapter(string Name, string Skills)
    {
        public string AccessibleSkills => $"{Name} planned skills. {Skills}";

        public override string ToString() => AccessibleSkills;
    }

    private sealed record WorkspaceFolder(string Path, bool IsRepository)
    {
        public override string ToString() => Path + (IsRepository ? "   ·   Git repository" : "   ·   Git setup available");
    }
}
