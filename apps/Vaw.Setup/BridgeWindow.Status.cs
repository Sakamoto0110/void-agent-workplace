using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Vaw.Bridge;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private CancellationTokenSource? reading;

    private sealed class PairRow(Pairing pair, PairedChatResult? launch) : INotifyPropertyChanged
    {
        public Pairing Pair { get; private set; } = pair;
        public PairedChatResult? Launch { get; private set; } = launch;
        public bool LinkedTo(string? project) => Pair.Enabled && (Pair.Codex != null || Pair.Claude != null) &&
            project != null && Pair.Projects.Contains(project, Paths);

        private string Title => Launch?.Title ?? Pair.SavedTitle ?? (Pair.Projects.Count > 1
            ? $"{Path.GetFileName(Pair.Projects[0])} + {Pair.Projects.Count - 1} more" : RepositoryNames(Pair));
        public string Label => $"{ActiveLabel(Pair)}  ·  {Title}  ·  {ShortId(Pair.Id)}";
        public string Details => $"Pairing {Pair.Id}\nCodex  {Pair.Codex ?? "—"}\nClaude  {Pair.Claude ?? "—"}\n" +
            $"Repositories\n{string.Join("\n", Pair.Projects)}\nHistory  ·  {(Pair.KeepText ? "Includes text" : "Metadata only")}  ·  {Pair.Days} days";

        public event PropertyChangedEventHandler? PropertyChanged;
        public void Update(PairRow current)
        {
            string previousLabel = Label;
            string previousDetails = Details;
            Pair = current.Pair;
            Launch = current.Launch;
            if (previousLabel != Label) PropertyChanged?.Invoke(this, new(nameof(Label)));
            if (previousDetails != Details) PropertyChanged?.Invoke(this, new(nameof(Details)));
        }
    }

    private static string ShortId(string id) => id[..Math.Min(id.Length, 8)];
    private static string RepositoryNames(Pairing pair) => string.Join("  ·  ", pair.Projects.Select(path => Path.GetFileName(path)));
    private static string ActiveLabel(Pairing row) => row.Closed ? "Closed" :
        row.Starting ? "Starting chats" :
        row.Expired ? "Invitation expired" :
        !row.Enabled ? "Access blocked" :
        row.Codex is not null && row.Claude is not null ? "Both joined" :
        row.Claude is not null ? "Waiting for Codex" :
        row.Codex is not null ? "Waiting for Claude" : "Awaiting both chats";

    private static string LastSeen(string? value) => DateTimeOffset.TryParse(value, out var time)
        ? time.ToLocalTime().ToString("g") : "No contact yet";

    private static bool CanCopy(Pairing pair) => pair.Enabled && (pair.Codex is null || pair.Claude is null) &&
        DateTimeOffset.TryParse(pair.InviteUntil, out var until) && until > DateTimeOffset.UtcNow;

    private sealed record StatusSnapshot(bool Allowed, Dictionary<string, bool> Permissions, PairRow[] Rows, string? Selection,
        IReadOnlyList<Exchange> History, IReadOnlyList<BridgeFailure> Errors)
    {
        // Format retained message bodies off the dispatcher with the rest of the read.
        public string HistoryText { get; } = Rows.FirstOrDefault(r => r.Pair.Id == Selection)?.Pair is { } pair
            ? FormatHistory(pair, History, Errors) : "";
    }

    private StatusSnapshot ReadStatus(string? selected, string? member, string[] roots, bool automatic, CancellationToken token)
    {
        var list = automatic ? store.ListForDisplay(target.Id, target.Root, token) : store.RefreshList(target.Id, target.Root, token);
        token.ThrowIfCancellationRequested();
        var launches = store.LaunchedChats(list);
        PairRow[] rows = list.Select(pair => new PairRow(pair, launches.GetValueOrDefault(pair.Id))).ToArray();
        // An explicit member selection must never silently target another member's pairing.
        var current = selected is not null ? rows.FirstOrDefault(row => row.Pair.Id == selected)
            : member is not null ? rows.FirstOrDefault(row => row.LinkedTo(member))
            : rows.FirstOrDefault(row => row.Pair.Enabled) ?? rows.FirstOrDefault();
        bool allow = store.IsEnabled(target.Id, target.Root);
        var permissions = roots.ToDictionary(root => root,
            root => allow && (target.Type != "workspace" || store.IsEnabled(target.Id, target.Root, root)), Paths);
        if (current is null) return new(allow, permissions, rows, null, [], []);
        var pair = current.Pair;
        token.ThrowIfCancellationRequested();
        if (pair.Enabled) store.CollectDesktopReplies(target.Id, pair.Id, token);
        return new(allow, permissions, rows, pair.Id, store.History(target.Id, pair.Id), store.Failures(target.Id, pair.Id));
    }

    private Task RefreshAsync() => ReadStatusAsync(automatic: false);

    private async Task ReadStatusAsync(bool automatic)
    {
        if (closed) return;
        int token = ++revision;
        reading?.Cancel();
        using var cancel = new CancellationTokenSource();
        reading = cancel;
        var selected = preferredPair ?? (pairs.SelectedItem as PairRow)?.Pair.Id;
        var member = focusedMember;
        string[] roots = projects.Items.Cast<string>().ToArray();
        try
        {
            var snapshot = await Task.Run(() => ReadStatus(selected, member, roots, automatic, cancel.Token), cancel.Token);
            if (closed || token != revision) return;
            if (stale && automatic)
            {
                feedback.Text = "";
                feedback.ClearValue(ForegroundProperty);
            }
            ApplyStatus(snapshot);
        }
        catch
        {
            if (closed || token != revision) return;
            InvalidateStatus();
            throw;
        }
        finally { if (reading == cancel) reading = null; }
    }

    private void InvalidateStatus()
    {
        stale = true;
        newChats.SetAccess(false, memberAccess);
        pairCount.Text = "Status unavailable";
        pairs.Visibility = Visibility.Collapsed;
        state.Text = "Refresh to check permissions and saved pairings.";
        state.ToolTip = null;
        AutomationProperties.SetHelpText(state, "");
        historyDetails.Text = "Pairing status unavailable.";
        codexStatus.Text = claudeStatus.Text = "";
        invitation.Clear();
        ClearHistory();
        UpdateProjectSelection();
    }

    private void ApplyStatus(StatusSnapshot snapshot)
    {
        refreshing = true;
        try
        {
            stale = false;
            enabled.IsChecked = snapshot.Allowed;
            memberAccess = snapshot.Permissions;
            UpdateMember();
            var existing = pairs.Items.OfType<PairRow>().ToArray();
            // Preserve selection, scroll position and keyboard focus on timer ticks.
            if (existing.Select(row => row.Pair.Id).SequenceEqual(snapshot.Rows.Select(row => row.Pair.Id)))
            {
                for (int index = 0; index < existing.Length; index++) existing[index].Update(snapshot.Rows[index]);
            }
            else pairs.ItemsSource = snapshot.Rows;
            pairCount.Text = snapshot.Rows.Length == 0 ? "No pairings yet" : $"Pairings  ·  {snapshot.Rows.Length}";
            pairs.Visibility = snapshot.Rows.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            var current = pairs.Items.OfType<PairRow>().FirstOrDefault(row => row.Pair.Id == snapshot.Selection);
            bool changed = pairs.SelectedItem != current;
            pairs.SelectedItem = current;
            if (changed && current != null) pairs.ScrollIntoView(current);
            if (current is null || !CanCopy(current.Pair) || current.Pair.Id != preferredPair) invitation.Clear();
            newChats.Reopen.Visibility = current?.Launch == null ? Visibility.Collapsed : Visibility.Visible;
            newChats.Reopen.Content = current?.Pair.Projects.Count > 1
                ? "Reopen chats + restore Claude folders" : "Reopen chats";
            newChats.SetAccess(snapshot.Allowed, memberAccess);
            ShowPair(current);
            UpdateProjectSelection();
            if (current == null) ClearHistory();
            else ShowHistory(current.Pair, snapshot);
        }
        finally { refreshing = false; }
    }

    private void ShowPair(PairRow? current)
    {
        if (current == null)
        {
            codexStatus.Text = claudeStatus.Text = "";
            state.Text = enabled.IsChecked != true ? "Allow the Bridge to link conversations in this installation."
                : pairs.Items.Count > 0 ? "Select a pairing to inspect its repositories and traffic."
                : "Use New chats to create both conversations or invite existing chats below.";
            state.ToolTip = null;
            AutomationProperties.SetHelpText(state, "");
            AutomationProperties.SetHelpText(codexStatus, "");
            AutomationProperties.SetHelpText(claudeStatus, "");
            historyDetails.Text = "Select a pairing for its recent history.";
            return;
        }
        var p = current.Pair;
        void Role(TextBlock label, string name, string? chat, string? checkout, bool listening, string? seen)
        {
            string status = chat is null ? "Not joined" : !p.Enabled ? "Last checkout" :
                listening ? "Listening" : "Joined";
            var directory = current.Launch?.WorkspaceRoot ?? checkout;
            string path = directory is null ? "" : $"  ·  {Path.GetFileName(directory)}";
            label.Text = $"{name}  ·  {status}{path}";
            string detail = $"{name}  ·  {status}\nChat  {chat ?? "—"}\nStarting folder  {directory ?? "—"}\nBridge checkout  {checkout ?? "—"}\nLast contact  {LastSeen(seen)}";
            if (p.Enabled && chat != null)
                detail += listening ? "\nA Bridge wait is in progress." : "\nThis chat joined earlier. No active listener was observed.";
            label.ToolTip = detail;
            AutomationProperties.SetHelpText(label, detail);
        }
        Role(codexStatus, "Codex", p.Codex, p.CodexCheckout, p.CodexListening, p.CodexSeen);
        Role(claudeStatus, "Claude", p.Claude, p.ClaudeCheckout, p.ClaudeListening, p.ClaudeSeen);
        string heading = p.Enabled ? "Shared" : "Pairing scope";
        state.Text = $"{heading}  ·  {p.Projects.Count} {(p.Projects.Count == 1 ? "repository" : "repositories")}  ·  {RepositoryNames(p)}";
        historyDetails.Text = $"Pairing {ShortId(p.Id)}  ·  {(p.KeepText ? "Includes text" : "Metadata only")}  ·  {p.Days} days";
        state.ToolTip = current.Details;
        AutomationProperties.SetHelpText(state, current.Details);
    }

    private void ClearHistory()
    {
        messages.Text = lastSnapshot = "";
        diagnostics.Update(null, [], [], DateTimeOffset.Now);
        mcpControl.UpdateActivity(null, [], 0);
    }

    private void ShowHistory(Pairing pair, StatusSnapshot snapshot)
    {
        diagnostics.Update(pair, snapshot.History, snapshot.Errors, DateTimeOffset.Now);
        mcpControl.UpdateActivity(pair, snapshot.History, snapshot.Errors.Count);
        if (testPair == pair.Id && snapshot.History.FirstOrDefault(row => row.Id == testId) is { } test && pair.Enabled)
        {
            feedback.Text = test.Collected is not null ? "Round trip confirmed. Codex collected the Claude reply."
                : test.Replied is not null ? "Claude replied. Waiting for Codex to collect the reply."
                : test.Read is not null ? "Test read by Claude. Awaiting response." : "Test sent. Awaiting the Claude chat.";
            if (test.Collected != null) testId = testPair = null;
        }
        if (snapshot.HistoryText != lastSnapshot) messages.Text = lastSnapshot = snapshot.HistoryText;
    }

    private static string FormatHistory(Pairing pair, IReadOnlyList<Exchange> history, IReadOnlyList<BridgeFailure> errors)
    {
        string currentText = string.Join("\n\n", history.Select(row =>
            $"{LastSeen(row.Queued)}  ·  {(row.SetupProbe ? "VAW Setup" : row.Sender)} → {(row.Sender == "codex" ? "claude" : "codex")}  ·  " +
            BridgeDiagnostics.ExchangeStatus(row, pair) +
            (pair.KeepText && row.Question is not null ? $"\n{row.Question}" : "") +
            (pair.KeepText && row.Answer is not null ? $"\nReply: {row.Answer}" : "")));
        if (errors.Count > 0)
            currentText += "\n\nErrors\n" + string.Join("\n", errors.Select(error =>
                $"{LastSeen(error.Time)} · {error.Role} · {error.Operation}: {error.Detail}"));
        return currentText;
    }
}
