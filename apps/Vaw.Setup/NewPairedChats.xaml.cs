using System.IO;
using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

public partial class NewPairedChats : UserControl
{
    private bool allowed = true;
    private IReadOnlyDictionary<string, bool>? permissions;
    private string? workspaceRoot;
    private Installation[] members = [];

    internal bool AtWorkspaceRoot => workspaceRoot != null && WorkspaceStart.IsChecked == true;

    internal void SetWorkspace(string? root)
    {
        workspaceRoot = string.IsNullOrWhiteSpace(root) ? null : Path.TrimEndingDirectorySeparator(root);
        WorkspaceStart.IsChecked = false;
        WorkspaceStart.Visibility = workspaceRoot == null ? Visibility.Collapsed : Visibility.Visible;
        UpdateSelection();
    }

    internal void SetAccess(bool enabled, IReadOnlyDictionary<string, bool> access)
    {
        allowed = enabled;
        permissions = access;
        UpdateSelection();
    }

    public NewPairedChats()
    {
        InitializeComponent();
        ProjectGrip.Attach(44, 138, Codex, Claude);
        ProjectViewport.SizeChanged += (_, _) => ProjectGrip.SetLimit(ProjectViewport.ActualHeight - 84);
        WorkspaceStart.Checked += (_, _) => UpdateSelection();
        WorkspaceStart.Unchecked += (_, _) => UpdateSelection();
        Separate.Click += (_, _) => SetSplit();
        Codex.SelectionChanged += (_, _) => UpdateSelection();
        Claude.SelectionChanged += (_, _) => UpdateSelection();
        ChatName.TextChanged += (_, _) => UpdateSelection();
    }

    private void SetSplit()
    {
        bool split = Separate.IsChecked == true;
        SecondColumn.Width = split ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        Claude.Visibility = split ? Visibility.Visible : Visibility.Collapsed;
        ProjectLabel.Text = split ? "Starting folders" : "Starting folder for both chats";
        if (split && Claude.SelectedItem == null) Claude.SelectedItem = Codex.SelectedItem;
        UpdateSelection();
    }

    internal void SetProjects(Installation[] choices, string? preferred)
    {
        members = choices.OrderBy(row => row.Id, StringComparer.OrdinalIgnoreCase).ToArray();
        Codex.ItemsSource = Claude.ItemsSource = choices;
        Separate.Visibility = choices.Length > 1 ? Visibility.Visible : Visibility.Collapsed;
        Extra.Children.Clear();
        foreach (var project in choices)
        {
            var box = new CheckBox { Tag = project, Content = project.Id, ToolTip = project.Root };
            box.Click += (_, _) => UpdateSelection();
            Extra.Children.Add(box);
        }
        // Do not guess which workspace member the user wants.
        Codex.SelectedItem = choices.Length == 1 ? choices[0] : choices.FirstOrDefault(row =>
            string.Equals(row.Root, preferred, StringComparison.OrdinalIgnoreCase));
        if (choices.Length <= 1) Separate.IsChecked = false;
        SetSplit();
    }

    // A workspace start changes the clients' working directory. MCP still joins via a Git checkout.
    internal Installation? First => AtWorkspaceRoot ? members.FirstOrDefault() : Codex.SelectedItem as Installation;
    internal Installation? Second => !AtWorkspaceRoot && Separate.IsChecked == true ? Claude.SelectedItem as Installation : First;
    internal string DefaultName => AtWorkspaceRoot ? Path.GetFileName(workspaceRoot!) :
        First == Second ? First?.Id ?? "" : $"{First?.Id} + {Second?.Id}";
    internal Installation[] Selected => AtWorkspaceRoot ? [.. members] : Extra.Children.OfType<CheckBox>()
        .Where(box => box.IsChecked == true).Select(box => (Installation)box.Tag).ToArray();

    internal void UpdateSelection()
    {
        bool workspace = AtWorkspaceRoot;
        bool ready = First != null && Second != null;
        MemberHeader.Visibility = MemberLists.Visibility = ProjectGrip.Visibility =
            workspace ? Visibility.Collapsed : Visibility.Visible;
        WorkspaceNotice.Visibility = workspace ? Visibility.Visible : Visibility.Collapsed;
        FolderHint.Text = workspace
            ? "VAW selects or creates a Local Claude environment and checks all project folders before starting either chat."
            : "Keep Claude Desktop open while Setup checks the session folders.";
        if (!workspace)
        {
            foreach (CheckBox box in Extra.Children)
            {
                bool required = Equals(box.Tag, First) || Equals(box.Tag, Second);
                if (required || box.ReadLocalValue(IsEnabledProperty) is false) box.IsChecked = required;
                box.IsEnabled = !required;
            }
        }
        var selection = Selected;
        bool grant = allowed && (permissions == null || selection.All(row => permissions.GetValueOrDefault(row.Root)));
        Create.IsEnabled = ready && grant && Form.IsEnabled;
        Share.Visibility = !workspace && ready && Codex.Items.Count > (First == Second ? 1 : 2) ? Visibility.Visible : Visibility.Collapsed;
        Locations.Text = workspace ? $"Starting folder for both chats  ·  {workspaceRoot}" :
            !ready ? "Select a registered project by name." :
            First == Second ? First!.Root : $"Codex   {First!.Root}\nClaude   {Second!.Root}";
        Placeholder.Text = ready ? $"Optional · defaults to {DefaultName}" : "Optional · same name in both apps";
        Placeholder.Visibility = ChatName.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var scope = workspace ? $"All projects ({selection.Length})" : $"Folders for both chats ({selection.Length})";
        Summary.Text = !allowed ? "Allow the Bridge to create chats." :
            !ready ? (workspace ? "No workspace projects available." : "") :
            $"{scope}  ·  " + string.Join("  ·  ", selection.Select(row => row.Id)) +
            (grant ? "" : "\nCheck repository permissions in Connection.");
    }
}
