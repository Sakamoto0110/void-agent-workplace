using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace Vaw.Setup;

internal sealed partial class AdministrationPanel : UserControl
{
    private readonly bool inspectionOnly;
    private readonly Dictionary<Installation, Installation> originals = new(ReferenceEqualityComparer.Instance);
    internal event Action<Installation, string>? Requested;

    public AdministrationPanel(Installation[] entries, Installation? selected, bool inspectionOnly)
    {
        InitializeComponent();
        this.inspectionOnly = inspectionOnly;
        var resolved = entries.Where(row => row.State == "resolved").ToArray();
        foreach (var item in resolved)
        {
            int children = resolved.Count(row => row.OwnerId == item.Id);
            originals.Add(item with { Expanded = false, ChildCount = children }, item);
        }

        var navigation = new ScopeNavigator(AdministrationProjects, Search, Total);
        AdministrationProjects.SelectionChanged += (_, _) => UpdateDetails();
        navigation.Bind(originals.Keys.ToArray(), selected?.Id);
        UpdateDetails();
    }

    private void UpdateDetails()
    {
        var row = AdministrationProjects.SelectedItem as Installation;
        Mode.Text = inspectionOnly ? "Inspection only" : row?.Version is { Length: > 0 } version ? $"VAW {version}" : "VAW";
        Details.Visibility = row is null ? Visibility.Collapsed : Visibility.Visible;
        Empty.Visibility = row is null ? Visibility.Visible : Visibility.Collapsed;
        Empty.Text = originals.Count == 0 ? "No resolved installations are available." : "No matches. Try a different name or path.";
        if (row is null) return;
        Details.ScrollToTop();
        bool workspace = row.Type == "workspace";
        Context.Text = row.IsMember ? $"{row.OwnerId}   /   Project" : workspace ? "Workspace" : "Standalone project";
        Title.Text = row.Id;
        State.Text = row.StateLabel;
        Indicator.Fill = row.Paused || !row.SkillsEnabled || row.Setup == "incomplete" ? (Brush)FindResource("Warning")
            : row.Setup.Length == 0 ? (Brush)FindResource("Muted") : Brushes.MediumAquamarine;
        Profile.Text = workspace ? $"{row.ChildCount} available project{(row.ChildCount == 1 ? "" : "s")}"
            : row.Profile.Length > 0 ? $"Profile   {row.Profile}" : "No linked profile";
        Location.Text = row.Root;
        Restrictions.Visibility = row.Policy.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        Restrictions.Text = $"Effective restrictions: {row.Policy}";
        ActionsTitle.Text = workspace ? "Workspace actions" : "Project actions";
        AutomationProperties.SetHelpText(Policies, inspectionOnly ? "View policies in inspection mode."
            : workspace ? "Manage restrictions inherited by member projects." : "Manage project restrictions and skill visibility.");
        Edit.IsEnabled = !inspectionOnly && !workspace && row.Type == "project" && row.Setup != "workspace";
        AutomationProperties.SetHelpText(Edit, inspectionOnly ? "Profile editing is unavailable in inspection mode."
            : workspace ? "Select an independently managed project to edit its profile."
            : row.Setup == "workspace" ? "The workspace manages this profile. Use Policies for project rules."
            : "Review and customize this project's profile.");
    }

    private void Choose(object sender, RoutedEventArgs e)
    {
        if (sender is Button { IsEnabled: true, Content: string action } &&
            AdministrationProjects.SelectedItem is Installation row && originals.TryGetValue(row, out var original))
            Requested?.Invoke(original, action);
    }
}
