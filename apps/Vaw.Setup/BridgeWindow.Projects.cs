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
    private Dictionary<string, bool> memberAccess = new(Paths);
    private readonly Button selectAll = new() { Content = "Select all" };
    private readonly Button clearSelection = new() { Content = "Clear" };

    private void AddProjectPicker(StackPanel body)
    {
        if (target.Type != "workspace")
        {
            body.Children.Add(new TextBlock { Text = "Repository for a new invitation", FontWeight = FontWeights.SemiBold });
            projects.Height = double.NaN;
            projects.Margin = new Thickness(0, 5, 0, 8);
            body.Children.Add(projects);
            return;
        }

        var heading = new DockPanel { LastChildFill = false };
        heading.Children.Add(new TextBlock { Text = "New invitation scope", FontWeight = FontWeights.SemiBold,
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
            ClearClaudeChats();
            invitation.Clear();
            UpdateProjectSelection();
        };
        projects.Margin = new Thickness(0, 0, 0, 7);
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
                finally { await RefreshAsync(); }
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
            toggle.IsEnabled = !stale && enabled.IsChecked == true;
            toggle.IsChecked = memberAccess.GetValueOrDefault((string)toggle.Tag);
        }
    }

    private void UpdateProjectSelection()
    {
        var selected = ProjectSelection();
        selectionCount.Text = $"{selected.Length} of {projects.Items.Count} selected";
        clearSelection.IsEnabled = !working && selected.Length > 0;
        selectAll.IsEnabled = !working && selected.Length < projects.Items.Count;
        var row = pairs.SelectedItem as PairRow;
        var pair = row?.Pair;
        bool ready = !closed && !stale && !working;
        enabled.IsEnabled = ready;
        access.IsEnabled = !stale;
        bool allowed = !stale && enabled.IsChecked == true && selected.Length > 0 &&
            selected.All(root => memberAccess.GetValueOrDefault(root));
        if (!allowed && claudeChats.ItemsSource != null) ClearClaudeChats();
        bool canInvite = ready && allowed;
        if (ready && selected.Length > 0 && !canInvite) selectionCount.Text += "  ·  Access blocked";
        createInvitation.IsEnabled = canInvite;
        findChats.IsEnabled = canInvite;
        link.IsEnabled = canInvite && claudeChats.SelectedItem is ClaudeChat;
        copyInvitation.IsEnabled = canInvite && pair != null && pair.Id == preferredPair && CanCopy(pair) &&
            !string.IsNullOrEmpty(invitation.Text) && SameProjects(pair.Projects, selected);
        bool removable = !stale && pair is { Unavailable: true } or { Closed: true };
        removePair.Visibility = removable ? Visibility.Visible : Visibility.Collapsed;
        removePair.IsEnabled = ready && removable && pair is { CodexListening: false, ClaudeListening: false };
        endPair.Visibility = stale || pair == null || removable ? Visibility.Collapsed : Visibility.Visible;
        sendPing.Visibility = stale || pair == null || newChatsTab.IsSelected ? Visibility.Collapsed : Visibility.Visible;
        endPair.IsEnabled = ready && !removable && pair is { Closed: false, Starting: false };
        copyTest.IsEnabled = ready && pair is { Enabled: true, Codex: not null, Claude: not null };
        sendPing.IsEnabled = ready && pair is { Enabled: true, Claude: not null };
        bool saved = !stale && row?.Launch != null && pair is { Enabled: true };
        newChats.Reopen.Visibility = newChats.CheckFolders.Visibility = saved ? Visibility.Visible : Visibility.Collapsed;
        newChats.Reopen.IsEnabled = newChats.CheckFolders.IsEnabled = ready && saved;
        ShowFolderCheck(saved ? row!.Launch!.PairId : null);
        newChats.UpdateSelection();
        if (!ready) newChats.Create.IsEnabled = false;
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
