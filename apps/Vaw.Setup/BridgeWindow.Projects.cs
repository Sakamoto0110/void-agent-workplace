using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;
    private readonly TextBlock selectionCount = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly Expander access = new() { Header = "Repository permissions" };
    private readonly StackPanel permissions = new();
    private readonly Button selectAll = new() { Content = "Select all" };
    private readonly Button clearSelection = new() { Content = "Clear" };

    private void AddProjectPicker(StackPanel body)
    {
        if (target.Type != "workspace")
        {
            body.Children.Add(new TextBlock { Text = "Repository", FontWeight = FontWeights.SemiBold });
            body.Children.Add(projects);
            return;
        }

        var heading = new DockPanel { LastChildFill = false };
        heading.Children.Add(new TextBlock { Text = "Repositories for one invitation", FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) });
        heading.Children.Add(selectionCount);
        foreach (var button in new[] { clearSelection, selectAll })
        {
            DockPanel.SetDock(button, Dock.Right);
            button.Margin = new Thickness(6, 0, 0, 4);
            button.Padding = new Thickness(10, 3, 10, 3);
            heading.Children.Add(button);
        }
        selectAll.Click += (_, _) => projects.SelectAll();
        clearSelection.Click += (_, _) => projects.UnselectAll();
        body.Children.Add(heading);

        // The ListBox owns selection so a click anywhere in a row or Space works.
        projects.SelectionMode = SelectionMode.Multiple;
        projects.Height = double.NaN;
        projects.MaxHeight = 150;
        AutomationProperties.SetName(projects, "Repositories for this invitation");
        var row = new Style(typeof(ListBoxItem), (Style)FindResource(typeof(ListBoxItem)));
        row.Setters.Add(new Setter(PaddingProperty, new Thickness(6, 4, 6, 4)));
        projects.ItemContainerStyle = row;
        var check = new FrameworkElementFactory(typeof(CheckBox));
        check.SetValue(IsHitTestVisibleProperty, false);
        check.SetValue(FocusableProperty, false);
        check.SetValue(MarginProperty, new Thickness(0));
        check.SetBinding(CheckBox.ContentProperty, new Binding());
        check.SetBinding(CheckBox.IsCheckedProperty, new Binding(nameof(ListBoxItem.IsSelected))
        {
            RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1),
            Mode = BindingMode.OneWay
        });
        projects.ItemTemplate = new DataTemplate { VisualTree = check };
        projects.SelectionChanged += (_, _) =>
        {
            invitation.Clear();
            UpdateProjectSelection();
        };
        body.Children.Add(projects);
        access.Content = permissions;
        access.Expanded += (_, _) => UpdateMember();
        body.Children.Add(access);
        UpdateProjectSelection();
    }

    private void SetWorkspaceProjects(string[] roots)
    {
        projects.ItemsSource = roots;
        permissions.Children.Clear();
        foreach (string root in roots)
        {
            var toggle = new CheckBox { Content = $"Enable Bridge for {root}", Tag = root };
            toggle.Click += async (_, _) => await RunAsync(async () =>
            {
                bool allow = toggle.IsChecked == true;
                try { await Task.Run(() => store.SetEnabled(target.Id, target.Root, allow, root)); }
                finally { UpdateMember(); }
                await RefreshAsync();
            });
            permissions.Children.Add(toggle);
        }
        UpdateProjectSelection();
    }

    private void UpdateMember()
    {
        if (!access.IsExpanded) return;
        foreach (CheckBox toggle in permissions.Children)
        {
            toggle.IsEnabled = enabled.IsChecked == true;
            toggle.IsChecked = store.IsEnabled(target.Id, target.Root, (string)toggle.Tag);
        }
    }

    private void UpdateProjectSelection()
    {
        var selected = ProjectSelection();
        selectionCount.Text = $"{selected.Length} of {projects.Items.Count} selected";
        clearSelection.IsEnabled = !working && selected.Length > 0;
        selectAll.IsEnabled = !working && selected.Length < projects.Items.Count;
        sendPing.IsEnabled = !working && pairs.SelectedItem is PairRow { Pair: { Enabled: true, Claude: not null } pair } &&
            SameProjects(pair.Projects, selected);
    }

    private string[] ProjectSelection()
    {
        if (projects.SelectionMode == SelectionMode.Single) return projects.SelectedItem is string path ? [path] : [];
        return projects.SelectedItems.Cast<string>().ToArray();
    }

    private string[] SelectedProjects()
    {
        var roots = ProjectSelection();
        if (roots.Length == 0) throw new InvalidOperationException("Select at least one repository.");
        return roots;
    }

    private static bool SameProjects(IReadOnlyList<string> expected, IReadOnlyList<string> actual) =>
        expected.Count == actual.Count && expected.Count > 0 && expected.ToHashSet(Paths).SetEquals(actual);

    private bool SelectProjects(IReadOnlyList<string> roots)
    {
        var matches = projects.Items.Cast<string>().Where(path => roots.Contains(path, Paths)).ToArray();
        if (!SameProjects(roots, matches))
        {
            projects.UnselectAll();
            invitation.Clear();
            feedback.Text = "A repository is unavailable. Refresh the workspace before continuing.";
            return false;
        }
        if (SameProjects(matches, ProjectSelection())) return true;
        projects.UnselectAll();
        if (projects.SelectionMode == SelectionMode.Single) projects.SelectedItem = matches.Single();
        else foreach (var path in matches) projects.SelectedItems.Add(path);
        return true;
    }
}
