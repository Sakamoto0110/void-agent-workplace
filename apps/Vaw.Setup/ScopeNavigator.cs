using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace Vaw.Setup;

// The dialog uses its own rows and collection view. A cancelled search must not change Installed.
internal sealed class ScopeNavigator
{
    private readonly ListBox list;
    private readonly TextBox search;
    private readonly TextBlock count;
    private readonly HashSet<string> expanded = new(StringComparer.Ordinal);

    public ScopeNavigator(ListBox list, TextBox search, TextBlock count)
    {
        this.list = list;
        this.search = search;
        this.count = count;
        search.TextChanged += (_, _) => Filter();
        list.PreviewMouseLeftButtonUp += (_, e) =>
        {
            if (e.OriginalSource is DependencyObject hit &&
                ItemsControl.ContainerFromElement(list, hit) is ListBoxItem { Content: Installation { HasChildren: true } parent })
                Expand(parent, !parent.Expanded);
        };
        list.PreviewKeyDown += (_, e) =>
        {
            if (list.SelectedItem is not Installation { HasChildren: true } parent ||
                e.Key is not (Key.Left or Key.Right or Key.Enter)) return;
            Expand(parent, e.Key == Key.Enter ? !parent.Expanded : e.Key == Key.Right);
            e.Handled = true;
        };
    }

    public void Bind(Installation[] entries, string? selectedId)
    {
        if (entries.FirstOrDefault(r => r.Id == selectedId) is { IsMember: true } member) expanded.Add(member.OwnerId);
        list.ItemsSource = entries;
        Filter();
        if (search.Text.Trim().Length == 0 && list.Items.OfType<Installation>().FirstOrDefault(r => r.Id == selectedId) is { } selected)
            list.SelectedItem = selected;
        if (list.SelectedItem != null) list.ScrollIntoView(list.SelectedItem);
    }

    public void Expand(Installation parent, bool expand)
    {
        search.Clear();
        if (expand) expanded.Add(parent.Id); else expanded.Remove(parent.Id);
        list.SelectedItem = parent;
        Filter();
    }

    public void Select(Installation row)
    {
        search.Clear();
        if (row.IsMember && list.ItemsSource is Installation[] entries &&
            entries.FirstOrDefault(item => item.Id == row.OwnerId) is { } parent) Expand(parent, true);
        list.SelectedItem = row;
        list.ScrollIntoView(row);
    }

    public void Filter()
    {
        if (list.ItemsSource is not Installation[] entries) return;
        string filter = search.Text.Trim();
        int roots = entries.Count(item => !item.IsMember);
        int members = entries.Length - roots;
        if (filter.Length == 0)
        {
            if (list.SelectedItem is Installation { IsMember: true } member) expanded.Add(member.OwnerId);
            foreach (var parent in entries.Where(row => row.HasChildren)) parent.Expanded = expanded.Contains(parent.Id);
            var ownersPresent = entries.Where(row => row.HasChildren).Select(row => row.Id).ToHashSet();
            list.Items.Filter = row => row is Installation item &&
                (!item.IsMember || !ownersPresent.Contains(item.OwnerId) || expanded.Contains(item.OwnerId));
            count.Text = $"{roots} installation{(roots == 1 ? "" : "s")}  ·  {members} member{(members == 1 ? "" : "s")}";
            if (list.SelectedIndex < 0 && list.Items.Count > 0) list.SelectedIndex = 0;
            return;
        }

        // A shared directory can contain the full ID of one particular project.
        var hits = entries.Where(r => $"{r.Id} {r.Profile} {r.Summary}".Contains(filter, StringComparison.OrdinalIgnoreCase)).ToArray();
        if (hits.Length == 0)
            hits = entries.Where(r => r.Root.Contains(filter, StringComparison.OrdinalIgnoreCase)).ToArray();
        var owners = hits.Where(r => r.IsMember).Select(r => r.OwnerId).ToHashSet();
        foreach (var parent in entries.Where(row => row.HasChildren)) parent.Expanded = owners.Contains(parent.Id);
        list.Items.Filter = row => row is Installation item && (hits.Contains(item) || owners.Contains(item.Id));
        count.Text = $"{hits.Length} of {entries.Length} match the filter";
        if (list.SelectedItem is not Installation current || !hits.Contains(current))
            list.SelectedItem = hits.FirstOrDefault();
        if (list.SelectedItem != null) list.ScrollIntoView(list.SelectedItem);
    }
}
