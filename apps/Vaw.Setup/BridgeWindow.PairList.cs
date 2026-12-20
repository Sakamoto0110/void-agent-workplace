using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Threading;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private readonly ObservableCollection<PairRow> pairRows = [];
    private readonly DispatcherTimer selectionDelay = new() { Interval = TimeSpan.FromMilliseconds(120) };
    private DateTimeOffset lastObserved;
    private bool selectionCleared;
    private PairRow? SinglePair => pairs.SelectedItems.Count == 1 ? pairs.SelectedItem as PairRow : null;

    private void ConfigurePairList()
    {
        pairCount.ToolTip = System.Windows.Automation.AutomationProperties.GetHelpText(pairs);
        pairs.Visibility = Visibility.Collapsed;
        pairingTable.SetBinding(VisibilityProperty, new Binding(nameof(Visibility)) { Source = pairs });
        pairs.ItemsSource = pairRows;
        pairingTable.SortChanged += () =>
        {
            refreshing = true;
            try { OrderRows(pairRows.ToArray()); }
            finally { refreshing = false; }
        };
        pairs.SelectionChanged += (_, _) =>
        {
            if (refreshing || closed) return;
            revision++;
            reading?.Cancel();
            selectionDelay.Stop();
            preferredPair = SinglePair?.Pair.Id;
            selectionCleared = pairs.SelectedItems.Count == 0;
            invitation.Clear();
            ClearHistory();
            ShowPairSelection();
            UpdateProjectSelection();
            if (!marquee.IsSelecting) FinishPairSelection();
        };
        marquee.Completed += (_, _) =>
        {
            if (!refreshing && !closed) FinishPairSelection();
        };
        // A changing selection is not a command. Never disable the list or
        // reload the installation for each mouse move or Shift+Arrow.
        selectionDelay.Tick += async (_, _) =>
        {
            selectionDelay.Stop();
            if (working || closed || refreshing || marquee.IsSelecting || SinglePair == null || !IsLoaded) return;
            try { await ReadStatusAsync(automatic: true); }
            catch (Exception error) { if (!closed) ShowError(error); }
        };
    }

    private void FinishPairSelection()
    {
        if (working || SinglePair is not { } selected) return;
        SelectProjects(selected.Pair.Projects);
        selectionDelay.Start();
    }

    private void SelectOnly(PairRow selected)
    {
        if (SinglePair == selected) return;
        if (pairs.SelectedItems.Count > 1) pairs.UnselectAll();
        pairs.SelectedItem = selected;
    }

    private void OrderRows(IReadOnlyList<PairRow> source)
    {
        Func<PairRow, string>? key = pairingTable.SortColumn switch
        {
            "Status" => row => row.Status,
            "Projects" => row => row.Title,
            "ID" => row => row.Pair.Id,
            _ => null
        };
        var order = key == null ? source : (pairingTable.Descending
                ? source.OrderByDescending(key, StringComparer.OrdinalIgnoreCase)
                : source.OrderBy(key, StringComparer.OrdinalIgnoreCase))
            .ThenBy(row => row.Pair.Id, StringComparer.Ordinal).ToArray();
        for (int i = 0; i < order.Count; i++)
        {
            if (i < pairRows.Count && pairRows[i] == order[i]) continue;
            int current = pairRows.IndexOf(order[i]);
            if (current < 0) pairRows.Insert(i, order[i]);
            else pairRows.Move(current, i);
        }
    }

    private void SyncPairList(PairRow[] rows, string? requested)
    {
        int previousCount = pairs.SelectedItems.Count;
        var existing = pairRows.ToDictionary(row => row.Pair.Id);
        var next = new List<PairRow>(rows.Length);
        foreach (var row in rows)
        {
            if (existing.Remove(row.Pair.Id, out var item))
            {
                item.Update(row);
                next.Add(item);
            }
            else next.Add(row);
        }
        foreach (var removed in existing.Values) pairRows.Remove(removed);
        OrderRows(next);

        // Multi-selection belongs to the user. A new invitation or a newly
        // created pair is the only operation that explicitly replaces it.
        if (previousCount > 1 && (preferredPair == null || requested != preferredPair))
        {
            selectionCleared = pairs.SelectedItems.Count == 0;
            preferredPair = SinglePair?.Pair.Id;
            return;
        }
        var current = pairRows.FirstOrDefault(row => row.Pair.Id == requested);
        if (current == null)
        {
            pairs.UnselectAll();
            if (previousCount > 0 || preferredPair != null) selectionCleared = true;
            preferredPair = null;
        }
        else if (SinglePair != current)
        {
            SelectOnly(current);
            selectionCleared = false;
            pairs.ScrollIntoView(current);
        }
    }

    private static bool SameStatus(Pairing[] rows) => rows.Length > 0 &&
        rows.All(row => ActiveLabel(row) == ActiveLabel(rows[0]));

    private void ShowPairSelection()
    {
        int count = pairs.SelectedItems.Count;
        pairCount.Text = pairRows.Count == 0 ? "No pairings yet" : count > 1
            ? $"Pairings  ·  {count} of {pairRows.Count} selected"
            : $"Pairings  ·  {pairRows.Count}    ·    Observed {lastObserved:HH:mm:ss}";
        if (count <= 1)
        {
            ShowPair(SinglePair);
            return;
        }

        var selected = pairs.SelectedItems.Cast<PairRow>().ToArray();
        ClearRoles();
        bool same = SameStatus(selected.Select(row => row.Pair).ToArray());
        codexStatus.Text = same ? selected[0].Status : "Mixed statuses";
        claudeStatus.Text = $"{count} pairings selected";
        int repositories = selected.SelectMany(row => row.Pair.Projects).Distinct(Paths).Count();
        state.Text = same ? $"{repositories} {(repositories == 1 ? "repository" : "repositories")}  ·  Select one pairing to inspect its traffic."
            : "Select pairings with the same status to use group actions.";
        state.ToolTip = null;
        System.Windows.Automation.AutomationProperties.SetHelpText(state, state.Text);
        historyDetails.Text = "Select one pairing to inspect its history.";
    }
}
