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
    private string? draftRoot;
    private string? draftProfile;
    private (string Profile, bool Local)? assistedBinding;
    private CatalogOrder catalogOrder = CatalogOrder.AvailableFirst;
    private JsonNode? editableConfiguration;
    private (string Root, string Codex, string Claude)? updateDestinations;
    private bool busy;
    private bool fresh;
    private bool rendering;
    private Window? bridgeWindow;

    public MainWindow()
    {
        InitializeComponent();
        Loaded += async (_, _) => await RunAsync(StartAsync);
    }

    private string Type => WorkspaceType.IsChecked == true ? "Workspace" : "Project";
    private Installation? Selected => Installations.SelectedItem as Installation;
    private bool HasProjectPlan => discovery.Str("status") == "planned";
    private JsonNode? ReferenceCatalog => HasProjectPlan ? discovery?["referenceCatalog"] : globalCatalog;
    private VawClient Client => client ?? throw new InvalidOperationException("Connect a VAW runtime and PowerShell 7.5 or later in Runtime settings.");
    private string[] Agents => new[] { CodexAgent.IsChecked == true ? "codex" : "", ClaudeAgent.IsChecked == true ? "claude" : "" }
        .Where(agent => agent.Length > 0).ToArray();

    private async Task RunAsync(Func<Task> action)
    {
        if (busy) return;
        busy = true;
        MainTabs.IsEnabled = false;
        SettingsButton.IsEnabled = false;
        BusyIndicator.Visibility = Visibility.Visible;
        Status.Text = "Working…";
        try
        {
            await action();
            if (Status.Text == "Working…") Status.Text = "Ready";
        }
        catch (Exception e)
        {
            Status.Text = e.GetBaseException().Message;
            MessageBox.Show(this, Status.Text, "VAW Setup", MessageBoxButton.OK, MessageBoxImage.Warning);
        }
        finally
        {
            busy = false;
            MainTabs.IsEnabled = true;
            SettingsButton.IsEnabled = true;
            BusyIndicator.Visibility = Visibility.Collapsed;
        }
    }

    private async Task StartAsync()
    {
        fresh = false;
        client = null;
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
        globalCatalog = await Client.RequestAsync("catalog");
        RenderChoices();
        await RefreshAsync();
    }

    private async Task RefreshAsync(string? select = null)
    {
        string? id = select ?? Selected?.Id;
        fresh = false;
        UpdateInstallationDetails();
        JsonObject answer = await Client.RequestAsync("list");
        Installation[] entries = answer.Items("activations").Select(Installation.From).ToArray();
        settings = settings with { Root = Client.Runtime, Installations = entries, Checked = DateTimeOffset.Now };
        try { settings.Write(); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Status.Text = "Installations loaded. " + e.Message; }
        fresh = true;
        Installations.ItemsSource = entries;
        Installations.SelectedItem = entries.FirstOrDefault(item => item.Id == id) ?? entries.FirstOrDefault();
        if (Status.Text == "Working…") Status.Text = $"VAW {answer.Str("version")}  ·  {Client.Runtime}";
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
            settings = new(root.Text.Trim(), shell.Text.Trim(), same ? settings.Installations : null, same ? settings.Checked : null);
            settings.Write();
            InvalidateDiscovery();
            bridgeWindow?.Close();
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
        bool hadProjectPlan = HasProjectPlan;
        discovery = null;
        preview = null;
        gitRoot = "";
        WorkspaceDiscovery.Visibility = Visibility.Collapsed;
        Review.Visibility = Visibility.Collapsed;
        InitGit.Visibility = Visibility.Collapsed;
        UseRoot.Visibility = Visibility.Collapsed;
        BindingOptions.Visibility = Visibility.Collapsed;
        TargetSummary.Text = "Discover this folder to review available options.";
        if (hadProjectPlan || globalCatalog is null) RenderChoices();
    }

    private void BrowseTarget_Click(object sender, RoutedEventArgs e)
    {
        if (Dialogs.PickFolder("Choose project or workspace", TargetPath.Text) is { } path)
            TargetPath.Text = path;
    }

    private async void Discover_Click(object sender, RoutedEventArgs e) => await RunAsync(DiscoverAsync);

    private async Task DiscoverAsync()
    {
        InvalidateDiscovery();
        string path = TargetPath.Text.Trim();
        globalCatalog = await Client.RequestAsync("catalog");
        RenderChoices();
        if (path.Length == 0)
        {
            TargetSummary.Text = "Choose a project or workspace folder to evaluate the catalog.";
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
        discovery = await Client.RequestAsync("discover", ProjectRequest());
        if (discovery.Str("status") == "profile_required")
        {
            OfferBindings(discovery);
            return;
        }
        string root = discovery.Str("repositoryRoot");
        string profile = discovery.Str("profileId");
        if (!root.Equals(draftRoot, StringComparison.OrdinalIgnoreCase) || profile != draftProfile)
        {
            draftRoot = root;
            draftProfile = profile;
            disabledCapabilities.Clear();
            disabledCapabilities.UnionWith(discovery.Strings("previouslyDisabled"));
            string[] savedAgents = discovery.Strings("installedAgents");
            CodexAgent.IsChecked = IsAvailableAgent("codex", savedAgents);
            ClaudeAgent.IsChecked = IsAvailableAgent("claude", savedAgents);
        }
        TargetSummary.Text = $"{discovery.Str("profileId")}  ·  Revision {discovery.Str("profileRevision")}  ·  {discovery.Str("bindingKind")} binding";
        RenderChoices();
    }

    private void OfferBindings(JsonObject selection)
    {
        string remote = selection.Str("remoteName");
        string[] profiles = selection.Strings("profiles");
        TargetSummary.Text = profiles.Length > 0 ? $"Choose an approved profile for the Git remote '{remote}'."
            : selection["profiles"] is not null
                ? $"No loaded profile accepts the Git remote '{remote}'. You can use a local profile or load an approved profile in Advanced paths and binding."
                : $"Choose an approved profile for the Git remote '{remote}' in Advanced paths and binding, or use a local profile.";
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
            });
            BindingOptions.Children.Add(button);
        }
    }

    private bool IsAvailableAgent(string agent, string[] savedAgents) =>
        (savedAgents.Length == 0 || savedAgents.Contains(agent)) &&
        discovery.Items("adapterCatalogs").Any(row => row.Str("id") == agent && row.Flag("available"));

    private async void UseRoot_Click(object sender, RoutedEventArgs e)
    {
        TargetPath.Text = gitRoot;
        await RunAsync(DiscoverAsync);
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
        await RunAsync(DiscoverAsync);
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
            var result = await Client.RequestAsync("workspace-members-apply", new { path, activationId, members, agents, token = plan.Str("token") });
            await EnableBridgeAsync(EnableWorkspaceBridge.IsChecked == true, result.Str("id"), path);
            await RefreshAsync(result.Str("id"));
            MainTabs.SelectedItem = InstalledTab;
            Status.Text = "Workspace setup " + result.Str("status") + ".";
            Dialogs.Report(this, "Workspace installation receipts", result.Format());
        });
    }

    private async void RegisterWorkspace_Click(object sender, RoutedEventArgs e)
    {
        if (discovery?.Str("type") != "workspace") return;
        string path = discovery.Str("root");
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("activate-workspace", new { path, activationId = ActivationId.Text.Trim() });
            string id = result["activation"].Str("id");
            await EnableBridgeAsync(EnableWorkspaceBridge.IsChecked == true, id, path);
            await RefreshAsync(id);
            MainTabs.SelectedItem = InstalledTab;
            Status.Text = "Workspace registered. Open a member to configure its project adapters.";
        });
    }

    private Dictionary<string, object?> ProjectRequest()
    {
        string[] capabilities = EffectiveCapabilities().Order(StringComparer.Ordinal).ToArray();
        bool useLocal = assistedBinding?.Local == true || LocalBinding.IsChecked == true;
        return new()
        {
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

    private bool ReplacingAdapters => ReplaceAdapters.IsChecked == true || updateDestinations is { } update &&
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

    private HashSet<string> EffectiveCapabilities() => new(
        CatalogCapabilities().Where(row => Available(row) &&
            (row.Flag("required") || HasProjectPlan && !disabledCapabilities.Contains(row.Str("id"))))
            .Select(row => row.Str("id")), StringComparer.Ordinal);

    private void RenderChoices()
    {
        if (rendering) return;
        Discovery.Visibility = ReferenceCatalog is null ? Visibility.Collapsed : Visibility.Visible;
        if (ReferenceCatalog is null) return;
        rendering = true;
        try
        {
            var capabilities = OrderCatalog(CatalogCapabilities(), "id").ToArray();
            var skills = OrderCatalog(Skills(), "name").ToArray();
            HashSet<string> effective = EffectiveCapabilities();
            ProfileChoices.Visibility = HasProjectPlan ? Visibility.Visible : Visibility.Collapsed;
            ReviewInstallation.IsEnabled = HasProjectPlan && Agents.Length > 0 &&
                capabilities.Where(row => row.Flag("required")).All(Available);
            CatalogSummary.Text = $"VAW {ReferenceCatalog.Str("version")}  ·  {capabilities.Length} capabilities  ·  {skills.Length} skills" +
                (HasProjectPlan ? "" : "\nRequired items are available now. Discover a project to evaluate the other entries.");
            CapabilityRows.Children.Clear();
            SkillRows.Children.Clear();
            foreach (var capability in capabilities)
            {
                string id = capability.Str("id");
                bool selected = Available(capability) && effective.Contains(id);
                string state = Available(capability) && !selected ? "disabled" : capability.Str("state");
                var item = new CheckBox { Content = id + "  /  " + capability.Str("version"), IsChecked = selected,
                    IsEnabled = HasProjectPlan && Available(capability) && !capability.Flag("required") };
                item.Checked += (_, _) => ChangeCapabilities([id], true);
                item.Unchecked += (_, _) => ChangeCapabilities([id], false);
                CapabilityRows.Children.Add(item);
                string reason = capability.Str("reason");
                string related = string.Join(", ", skills.Where(row => row.Strings("capabilityIds").Contains(id))
                    .Select(row => row.Str("name")).Distinct());
                CapabilityRows.Children.Add(StateNote(state, reason.Length > 0 ? reason : related));
            }
            foreach (var skill in skills)
            {
                string agent = skill.Str("agent");
                string[] requirements = skill.Strings("capabilityIds");
                bool selected = Available(skill) && (!HasProjectPlan || Agents.Contains(agent)) && requirements.All(effective.Contains);
                string state = Available(skill) && !selected ? "disabled" : skill.Str("state");
                var item = new CheckBox
                {
                    Content = $"{skill.Str("name")}  ·  {agent}", IsChecked = selected,
                    IsEnabled = HasProjectPlan && Available(skill) && !skill.Flag("required") && requirements.Length > 0
                };
                item.Checked += (_, _) => ToggleSkill(skill, true);
                item.Unchecked += (_, _) => ToggleSkill(skill, false);
                var row = new DockPanel();
                if (Available(skill))
                {
                    var details = new Button { Content = "Instructions", Padding = new Thickness(8, 3, 8, 3), MinHeight = 26 };
                    details.Click += async (_, _) => await RunAsync(async () =>
                    {
                        var request = HasProjectPlan ? ProjectRequest() : new Dictionary<string, object?>();
                        request["key"] = skill.Str("key");
                        JsonObject result = await Client.RequestAsync("catalog-detail", request);
                        string access = "Reads: " + string.Join(", ", result.Strings("readContracts")) +
                            "\nWrites: " + string.Join(", ", result.Strings("writeContracts"));
                        Dialogs.Report(this, skill.Str("name"), access + "\n\n" + result.Str("content"));
                    });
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
            note.Foreground = new SolidColorBrush(Color.FromRgb(255, 140, 140));
        return note;
    }

    private void ChangeCapabilities(IEnumerable<string> requested, bool include)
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
        if (include) disabledCapabilities.ExceptWith(affected);
        else disabledCapabilities.UnionWith(affected);
        InvalidateReview();
        RenderChoices();
        if (affected.Count > 0)
        {
            string changed = string.Join(", ", affected.Order(StringComparer.Ordinal));
            string skills = string.Join(", ", Skills().Where(row => Available(row) && row.Strings("capabilityIds").Any(affected.Contains))
                .Select(row => row.Str("name")).Distinct());
            Status.Text = (include ? "Enabled " : "Disabled ") + changed + (skills.Length > 0 ? $" · Affected skills: {skills}" : "");
        }
    }

    private void ToggleSkill(JsonNode skill, bool include)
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
        ChangeCapabilities(skill.Strings("capabilityIds"), include);
    }

    private void Choice_Changed(object sender, RoutedEventArgs e)
    {
        if (rendering || !IsLoaded) return;
        InvalidateReview();
        RenderChoices();
    }

    private void ClearChoices_Click(object sender, RoutedEventArgs e)
    {
        disabledCapabilities.UnionWith(CatalogCapabilities().Where(row => Available(row) && !row.Flag("required"))
            .Select(row => row.Str("id")));
        Choice_Changed(sender, e);
    }

    private void ProfileChoices_Click(object sender, RoutedEventArgs e)
    {
        disabledCapabilities.Clear();
        Choice_Changed(sender, e);
    }

    private void InvalidateReview()
    {
        preview = null;
        Review.Visibility = Visibility.Collapsed;
    }

    private async void Preview_Click(object sender, RoutedEventArgs e) => await RunAsync(PreviewAsync);

    private async Task PreviewAsync()
    {
        if (Agents.Length == 0) throw new InvalidOperationException("Choose Codex, Claude or both.");
        preview = await Client.RequestAsync("preview", ProjectRequest());
        var chosen = preview.Items("adapterCatalogs").Where(row => Agents.Contains(row.Str("id"))).ToArray();
        bool available = chosen.All(row => row.Flag("available") && row.Str("action") != "blocked");
        var summary = new List<string>
        {
            $"{preview.Str("repositoryRoot")}\n{preview.Str("profileId")} revision {preview.Str("profileRevision")}",
            "Capabilities: " + string.Join(", ", preview.Strings("capabilityIds"))
        };
        foreach (var adapter in chosen)
        {
            string label = adapter.Str("action") switch
            {
                "reuse" => " (reuse installed package)",
                "replace" => " (replace on apply)",
                _ => ""
            };
            summary.Add($"{adapter.Str("id")} → {adapter.Str("destination")}{label}");
            if (adapter.Str("action") == "blocked") summary.Add(adapter.Str("destinationReason"));
            if (!adapter.Flag("available"))
                summary.Add(adapter.Str("reason") + " " + string.Join(" ", adapter["catalog"].Items("diagnostics").Select(row => row.Str("message"))));
            else
                summary.Add("Skills: " + string.Join(", ", adapter["catalog"].Items("skills").Select(row => row.Str("name"))));
        }
        ReviewSummary.Text = string.Join("\n\n", summary);
        ApplyButton.IsEnabled = available;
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
            await EnableBridgeAsync(EnableProjectBridge.IsChecked == true, id, result.Str("root"));
            await RefreshAsync(id);
            MainTabs.SelectedItem = InstalledTab;
            Status.Text = $"Project setup {result.Str("status")}.";
            Dialogs.Report(this, "Installation receipt", result.Format());
        });
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await RunAsync(() => RefreshAsync());
    private Task EnableBridgeAsync(bool enable, string id, string root) => enable && id.Length != 0
        ? Task.Run(() => new BridgeStore(Client.Runtime).SetEnabled(id, root, true))
        : Task.CompletedTask;
    private void Installation_Changed(object sender, SelectionChangedEventArgs e)
    {
        ConfigurationReview.Visibility = Visibility.Collapsed;
        editableConfiguration = null;
        UpdateInstallationDetails();
    }
    private void UpdateInstallationDetails()
    {
        if (!IsLoaded) return;
        var item = Selected;
        InstalledTitle.Text = item?.Id ?? "Select an installation";
        string cached = !fresh && settings.Checked is { } checkedAt ? $"\nCached on {checkedAt.ToLocalTime():g}. Verify the runtime to resume management." : "";
        InstalledSummary.Text = item is null ? (fresh ? "No installations registered in this runtime." : "Connect the runtime to load installations.")
            : $"{item.Summary}\n{item.Root}" + (item.Profile.Length == 0 ? "" : $"\nProfile: {item.Profile}") + cached;
        bool resolved = fresh && item?.State == "resolved";
        InstalledActions.Visibility = resolved ? Visibility.Visible : Visibility.Collapsed;
        OptionalActions.Visibility = resolved ? Visibility.Visible : Visibility.Collapsed;
        RemovalActions.Visibility = fresh && item?.State is "resolved" or "deleted" or "deleting" ? Visibility.Visible : Visibility.Collapsed;
        UninstallButton.IsEnabled = item?.State != "deleted";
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
            ShowInstalledRows(InstalledCapabilities, members, skills: false);
            ShowInstalledRows(InstalledSkills, members, skills: true);
            ConfigurationReview.Visibility = Visibility.Visible;
            Status.Text = $"{item.Id}  ·  Configuration loaded";
        });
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
        if (Selected is not { } item || editableConfiguration is not { } configuration || configuration["edit"] is not { } edit) return;
        await RunAsync(async () =>
        {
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
            await DiscoverAsync();
            if (!HasProjectPlan) return;
            var enabled = configuration.Items("capabilities").Where(row => row.Str("selection") == "Enabled")
                .Select(row => (row.Str("id"), row.Str("version"))).ToHashSet();
            disabledCapabilities.Clear();
            disabledCapabilities.UnionWith(CatalogCapabilities().Where(row => Available(row) &&
                    !enabled.Contains((row.Str("id"), row.Str("version"))))
                .Select(row => row.Str("id")));
            RenderChoices();
        });
    }

    private async void Lifecycle_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } target || sender is not Button { Tag: string verb }) return;
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("lifecycle", new { id = target.Id, path = target.Root, verb });
            await RefreshAsync(target.Id);
            Status.Text = $"{target.Id}  ·  {result.Str("status")}";
            if (verb is "check" or "disable") Dialogs.Report(this, target.Id, result.Format());
        });
    }

    private async void Uninstall_Click(object sender, RoutedEventArgs e) => await RemoveAsync(false);
    private async void Purge_Click(object sender, RoutedEventArgs e) => await RemoveAsync(true);

    private async Task RemoveAsync(bool purge)
    {
        if (Selected is not { } item) return;
        await RunAsync(async () =>
        {
            var plan = await Client.RequestAsync("removal", new { id = item.Id, path = item.Root, purge, apply = false });
            string phrase = "";
            string confirmedPath = "";
            if (purge)
            {
                var confirmation = Dialogs.ConfirmPurge(this, item.Id, plan.Str("governancePath"), plan.Format());
                if (confirmation is null) return;
                (phrase, confirmedPath) = confirmation.Value;
            }
            else
            {
                string paths = string.Join("\n", plan.Strings("packagePaths").Concat(plan.Strings("registryPaths")));
                if (MessageBox.Show(this, $"Uninstall {item.Id}?\n\n{item.Root}\n{paths}\n\nGovernance is retained.",
                    "Review uninstall", MessageBoxButton.OKCancel, MessageBoxImage.Warning) != MessageBoxResult.OK) return;
            }
            var result = await Client.RequestAsync("removal", new
            {
                id = item.Id, path = item.Root, purge, apply = true, phrase, confirmedPath, token = plan.Str("previewToken")
            });
            await RefreshAsync(item.Id);
            Status.Text = $"{item.Id}  ·  {result.Str("status")}";
        });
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
        });
    }

    private async void Artifacts_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item || Dialogs.PickFile("Choose the workspace-cleanup policy", "JSON policy|*.json") is not { } policy) return;
        await RunAsync(async () =>
        {
            var result = await Client.RequestAsync("artifacts", new { id = item.Id, path = item.Root, policy });
            Dialogs.Report(this, item.Id + " · artifact report", result.Format());
        });
    }

    private void OpenBridge_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is not { } item || client is null) return;
        if (bridgeWindow is { } existing) { existing.Activate(); return; }
        var window = new BridgeWindow(this, client, item);
        bridgeWindow = window;
        window.Closed += (_, _) => bridgeWindow = null;
        window.Show();
    }

    private sealed record WorkspaceFolder(string Path, bool IsRepository)
    {
        public override string ToString() => Path + (IsRepository ? "   ·   Git repository" : "   ·   Git setup available");
    }
}
