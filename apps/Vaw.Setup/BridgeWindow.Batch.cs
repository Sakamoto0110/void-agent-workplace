using System.Windows;
using System.Windows.Controls;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private CancellationTokenSource? batchCancellation;

    private void UpdatePairActions(bool ready)
    {
        var selection = pairs.SelectedItems.Cast<PairRow>().Select(row => row.Pair).ToArray();
        int count = selection.Length;
        bool compatible = !stale && SameStatus(selection);
        bool removable = compatible && selection.All(row => row.Closed || row.Unavailable);
        bool Can(PairAction action) => compatible && selection.All(row => BridgeStore.Eligible(row, action));
        bool canEnd = Can(PairAction.End);
        bool canPing = Can(PairAction.Ping);
        void Set(Button button, bool visible, bool available, string singular, string plural)
        {
            button.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
            button.IsEnabled = ready && available;
            button.Content = count > 1 ? $"{plural} ({count})" : singular;
        }

        Set(removePair, removable, Can(PairAction.Remove),
            "Remove pairing", "Remove");
        Set(endPair, canEnd, canEnd, "End pairing", "End");
        Set(sendPing, canPing && !newChatsTab.IsSelected, canPing, "Send ping", "Send pings");
        sendPing.ToolTip = count > 1 ? "Queue one ping per selected pairing. No desktop prompts will be sent."
            : "Test the selected pairing. An open linked chat may also pick up older requests.";
    }

    private async Task RunPairBatchAsync(PairAction action)
    {
        var selected = pairs.SelectedItems.Cast<PairRow>().ToHashSet();
        var rows = pairRows.Where(selected.Contains).ToArray();
        var items = rows.Select(row => row.Pair).ToArray();
        if (stale || !SameStatus(items)) return;
        int total = items.Length;
        bool many = total > 1;
        string verb = action switch { PairAction.End => "End", PairAction.Remove => "Remove", _ => "Ping" };
        string command = many ? $"{verb} {total} pairings" : $"{verb} pairing";
        string impact = action switch
        {
            PairAction.Remove => "Remove these links from the Bridge and record the removals in History. " +
                "Both chats are preserved. Existing message retention still applies.",
            PairAction.End => "Disconnect both sides. The chats and pairing history will remain. " +
                "A new invitation will be needed to reconnect.",
            _ => "Queue one ping for Claude in each pairing. No desktop prompts will be sent. " +
                "Older requests may arrive first."
        };
        string summary = string.Join("\n\n", rows.Select(row =>
            $"{row.ShortCode}  ·  {row.Title}\n{RepositoryNames(row.Pair)}"));
        if (!Dialogs.Review(this, $"{command}  ·  {target.Id}",
            $"{impact}\n\n{rows[0].Status}  ·  {total} selected\n\n{summary}", command)) return;

        using var cancel = new CancellationTokenSource();
        batchCancellation = cancel;
        try
        {
            feedback.Text = $"{command}  ·  0 of {total}";
            var progress = new Progress<int>(done =>
            {
                if (!closed && batchCancellation == cancel)
                    feedback.Text = $"{command}  ·  {done} of {total}";
            });
            var result = await Store.ApplyPairBatchAsync(target.Id, target.Root, items, action, progress, cancel.Token);
            batchCancellation = null;
            if (closed) return;
            invitation.Clear();
            if (action == PairAction.Remove) preferredPair = null;
            string past = action switch { PairAction.End => "ended", PairAction.Remove => "removed", _ => "queued" };
            string label = action == PairAction.Ping ? "ping" : "pairing";
            if (result.Completed != 1) label += "s";
            string outcome = $"{result.Completed} of {total} {label} {past}.";
            if (result.FailedIds.Length > 0)
            {
                feedback.SetResourceReference(ForegroundProperty, "Warning");
                outcome += $" Skipped or failed: {string.Join(", ", result.FailedIds.Select(ShortId))}.";
            }
            else if (action == PairAction.Remove) outcome += " See History for removal records.";
            feedback.Text = outcome;
            await RefreshAsync();
        }
        finally { batchCancellation = null; }
    }
}
