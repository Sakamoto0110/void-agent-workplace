using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using Vaw.Bridge;

namespace Vaw.Setup;

public partial class BridgeDiagnostics : UserControl
{
    private static readonly Brush CodexColor = FixedBrush(0x9C, 0xE8, 0xD3);
    private static readonly Brush ClaudeColor = FixedBrush(0xCA, 0xBC, 0xFF);
    private static readonly Brush WaitingColor = FixedBrush(0xF1, 0xC8, 0x79);
    private static readonly Brush ErrorColor = FixedBrush(0xFF, 0xAA, 0xAA);
    private static readonly Brush UnobservedColor = FixedBrush(0x63, 0x70, 0x7B);

    private Exchange[] recent = [];
    private BridgeFailure[] currentErrors = [];
    private string? pairId;
    private bool rebinding;

    public BridgeDiagnostics() => InitializeComponent();

    internal void Update(Pairing? pair, IReadOnlyList<Exchange> history,
        IReadOnlyList<BridgeFailure> errors, DateTimeOffset observedAt)
    {
        bool changedPair = pair?.Id != pairId;
        pairId = pair?.Id;
        RefreshedAt.Text = pair is null ? "" : $"Observed {observedAt.ToLocalTime():HH:mm:ss}";
        Exchange[] metadata = history.Select(row => row with { Question = null, Answer = null }).ToArray();
        if (changedPair || !recent.SequenceEqual(metadata))
        {
            recent = metadata;
            QueuedCount.Text = recent.Count(row => row.Read is null && row.Replied is null && row.Collected is null).ToString();
            WaitingCount.Text = recent.Count(row => row.Read is not null && row.Replied is null && row.Collected is null).ToString();
            ReplyCount.Text = recent.Count(row => row.Replied is not null && row.Collected is null).ToString();
            CompleteCount.Text = recent.Count(row => row.Collected is not null).ToString();
            BindTraffic(changedPair);
        }
        if (changedPair || !currentErrors.SequenceEqual(errors))
        {
            currentErrors = errors.ToArray();
            ErrorPanel.Header = $"Bridge errors ({currentErrors.Length})";
            ErrorPanel.Visibility = currentErrors.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
            Errors.ItemsSource = currentErrors.Select(error =>
                new ErrorRow($"{Clock(error.Time)}  ·  {Role(error.Role)}  ·  {error.Operation}", error.Detail)).ToArray();
        }
    }

    private void Direction_Changed(object sender, RoutedEventArgs e)
    {
        if (IsLoaded) BindTraffic(resetSelection: false);
    }

    private void Follow_Click(object sender, RoutedEventArgs e)
    {
        if (FollowNewest.IsChecked == true) BindTraffic(resetSelection: true);
    }

    private void Traffic_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (rebinding) return;
        if (Traffic.SelectedIndex > 0) FollowNewest.IsChecked = false;
        ShowTrace();
    }

    private void BindTraffic(bool resetSelection)
    {
        string? keep = resetSelection || FollowNewest.IsChecked == true ? null : (Traffic.SelectedItem as TrafficRow)?.Exchange.Id;
        string? direction = CodexTraffic.IsChecked == true ? "codex" : ClaudeTraffic.IsChecked == true ? "claude" : null;
        TrafficRow[] rows = recent.Where(row => direction is null || row.Sender == direction)
            .Select(row => new TrafficRow(row)).ToArray();
        rebinding = true;
        try
        {
            Traffic.ItemsSource = rows;
            Traffic.SelectedItem = rows.FirstOrDefault(row => row.Exchange.Id == keep) ?? rows.FirstOrDefault();
            if (FollowNewest.IsChecked == true && Traffic.SelectedItem is { } newest) Traffic.ScrollIntoView(newest);
        }
        finally { rebinding = false; }
        ShowTrace();
    }

    private void ShowTrace()
    {
        var row = Traffic.SelectedItem as TrafficRow;
        Trace.Visibility = row is null ? Visibility.Collapsed : Visibility.Visible;
        TraceEmpty.Visibility = row is null ? Visibility.Visible : Visibility.Collapsed;
        if (row is null)
        {
            EmptyText.Text = pairId is null ? "Select a pairing to monitor MCP traffic."
                : recent.Length == 0 ? "Waiting for the first exchange on this pairing."
                : "There are no recent exchanges in this direction.";
            TraceStages.Children.Clear();
            return;
        }

        Exchange exchange = row.Exchange;
        TraceDirection.Text = row.Direction;
        TraceDirection.Foreground = row.DirectionColor;
        TraceOrigin.Text = exchange.SetupProbe ? "VAW Setup" : "Codex";
        TraceStatus.Text = row.Status;
        TraceStatus.Foreground = exchange.ProbeResult == "unexpected" ? ErrorColor
            : exchange.Collected is null ? WaitingColor : CodexColor;
        TraceId.Text = exchange.Id;
        TraceTiming.Text = $"Time to read  {Elapsed(exchange.Queued, exchange.Read)}   ·   Round trip  {Elapsed(exchange.Queued, exchange.Collected)}";
        int sender = exchange.Sender == "codex" ? 0 : 2;
        int receiver = 2 - sender;
        var stages = new[]
        {
            (Label: "Request transmitted", Time: (string?)exchange.Queued, From: sender, To: 1),
            (Label: "Request received", Time: exchange.Read, From: 1, To: receiver),
            (Label: "Reply transmitted", Time: exchange.Replied, From: receiver, To: 1),
            (Label: "Reply received", Time: exchange.Collected, From: 1, To: sender)
        };
        int lastObserved = Array.FindLastIndex(stages, stage => stage.Time is not null);
        TraceStages.Children.Clear();
        for (int index = 0; index < stages.Length; index++)
        {
            var stage = stages[index];
            bool waiting = stage.Time is null && index == lastObserved + 1;
            string detail = stage.Time is not null ? Clock(stage.Time, precise: true)
                : index < lastObserved ? "No event recorded" : waiting ? "Waiting" : "Pending";
            Brush color = stage.Time is not null ? (stage.To > stage.From ? CodexColor : ClaudeColor)
                : waiting ? WaitingColor : UnobservedColor;
            TraceStages.Children.Add(Stage(stage.Label, detail, stage.From, stage.To, color, stage.Time is not null, waiting));
        }
    }

    private static FrameworkElement Stage(string title, string detail, int from, int to, Brush color, bool observed, bool waiting)
    {
        var row = new DockPanel { LastChildFill = true, Margin = new Thickness(0, 2, 0, 2) };
        var label = new DockPanel();
        var time = new TextBlock { Text = detail, FontSize = 11, Foreground = color };
        DockPanel.SetDock(time, Dock.Right);
        label.Children.Add(time);
        label.Children.Add(new TextBlock { Text = title, FontSize = 12 });
        DockPanel.SetDock(label, Dock.Top);
        row.Children.Add(label);
        row.Children.Add(new TransportArrow(from, to, color, observed, waiting) { Height = 21, IsHitTestVisible = false });
        AutomationProperties.SetName(row, $"{title} · {detail}");
        return row;
    }

    private static Brush FixedBrush(byte red, byte green, byte blue)
    {
        var brush = new SolidColorBrush(Color.FromRgb(red, green, blue));
        brush.Freeze();
        return brush;
    }

    private static string Role(string role) => role == "codex" ? "Codex" : role == "claude" ? "Claude" : role;

    private static string Clock(string? value, bool precise = false) => DateTimeOffset.TryParse(value, out var date)
        ? date.ToLocalTime().ToString(precise ? "HH:mm:ss.fff" : "HH:mm:ss") : "—";

    private static string Elapsed(string start, string? end)
    {
        if (!DateTimeOffset.TryParse(start, out var from) || !DateTimeOffset.TryParse(end, out var to) || to < from)
            return "—";
        TimeSpan elapsed = to - from;
        if (elapsed.TotalMinutes >= 1) return $"{(int)elapsed.TotalMinutes}m {elapsed.Seconds}s";
        return elapsed.TotalSeconds >= 1 ? $"{elapsed.TotalSeconds:0.0}s" : $"{elapsed.TotalMilliseconds:0}ms";
    }

    private sealed record ErrorRow(string Heading, string Detail);

    private sealed record TrafficRow(Exchange Exchange)
    {
        public string Direction => Exchange.SetupProbe ? "VAW Setup → Claude"
            : Exchange.Sender == "codex" ? "Codex → Claude" : "Claude → Codex";
        public Brush DirectionColor => Exchange.Sender == "codex" ? CodexColor : ClaudeColor;
        public string Status => Exchange.ProbeResult == "ack" ? "ACK confirmed"
            : Exchange.ProbeResult == "unexpected" ? "Unexpected reply"
            : Exchange.Collected is not null ? "Round trip complete"
            : Exchange.Replied is not null ? "Reply waiting for read"
            : Exchange.Read is not null ? "Awaiting reply" : "Waiting for read";
        public string ShortCaption => $"{Clock(Exchange.Queued)}  ·  {Exchange.Id[..Math.Min(8, Exchange.Id.Length)]}";
        public string AccessibleName => $"{Direction} · {Status} · {ShortCaption}";
        public override string ToString() => AccessibleName;
    }
}
