using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;
using Vaw.Data;

namespace Vaw.Setup;

public partial class DataLabWindow : Window
{
    private readonly LabBrowser browser;
    private readonly Func<string, string, string, CancellationToken, Task<LabView>> read;
    private CancellationTokenSource? query;
    private CancellationTokenSource? writing;
    private LabView? view;
    private bool resetting;
    internal Task Activity { get; private set; } = Task.CompletedTask;

    internal DataLabWindow(LabBrowser browser,
        Func<string, string, string, CancellationToken, Task<LabView>>? read = null)
    {
        this.browser = browser;
        this.read = read ?? browser.ReadAsync;
        InitializeComponent();
        Scopes.ItemsSource = browser.Scopes;
        Scopes.SelectedIndex = 0;
    }

    private string Scope => (string)Scopes.SelectedItem;
    private string Tab => (string)((TabItem)Views.SelectedItem).Header;

    protected override void OnClosed(EventArgs e)
    {
        query?.Cancel();
        writing?.Cancel();
        base.OnClosed(e);
    }

    private void Selection_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (!IsInitialized || Scopes.SelectedItem == null || Views.SelectedItem == null) return;
        resetting = true;
        Filter.Clear();
        resetting = false;
        Hint.Text = Tab switch
        {
            "Documents" => "Find a heading or identifier, e.g. deployment/1",
            "Usage" => "Filter by run, turn, request or step",
            "Logs" => "Filter by severity, code or operation",
            "Catalog" => "Filter by name, source or revision",
            _ => "Filter by pair, workspace or platform"
        };
        Activity = RefreshAsync();
    }

    private void Filter_Changed(object sender, TextChangedEventArgs e)
    {
        if (!IsInitialized || resetting) return;
        ClearView();
        Query.Content = Filter.Text.Length == 0 ? "Refresh" : Tab == "Documents" ? "Search" : "Filter";
        Status.Text = $"{Scope}  /  {Tab}";
        Empty.Text = "Press Enter to update the results.";
    }

    private void Filter_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter) return;
        e.Handled = true;
        Activity = RefreshAsync();
    }

    private void Query_Click(object sender, RoutedEventArgs e) => Activity = RefreshAsync();

    private void ClearView()
    {
        var previous = query;
        query = null;
        previous?.Cancel();
        CancelRead.Visibility = Visibility.Collapsed;
        view = null;
        CloseReview();
        Results.ItemsSource = null;
        DetailTitle.Text = "Record details";
        Passage.Text = Location.Text = Retention.Text = Updated.Text = Notice.Text = Receipt.Text = "";
        Details.ItemsSource = null;
        Passage.Visibility = Notice.Visibility = Receipt.Visibility = Visibility.Collapsed;
    }

    private void CancelRead_Click(object sender, RoutedEventArgs e)
    {
        ClearView();
        Status.Text = $"{Scope}  /  {Tab}";
        Empty.Text = "Query cancelled.";
    }

    private async Task RefreshAsync()
    {
        ClearView();
        using var current = new CancellationTokenSource();
        query = current;
        CancelRead.Visibility = Visibility.Visible;
        Status.Text = $"{Scope}  /  {Tab}";
        Query.Content = "Refresh";
        Empty.Text = "Loading…";
        try
        {
            var next = await read(Scope, Tab, Filter.Text.Trim(), current.Token);
            // Re-selecting the original store is still a different read.
            if (query != current || current.IsCancellationRequested) return;
            view = next;
            Status.Text = Describe(next);
            Updated.Text = $"Schema {next.Schema}   ·   Refreshed {next.Observed.LocalDateTime:g}";
            Location.Text = next.Path;
            Retention.Text = next.Retention;
            Notice.Text = next.Notice;
            Notice.Visibility = string.IsNullOrEmpty(next.Notice) ? Visibility.Collapsed : Visibility.Visible;
            Empty.Text = next.Rows.Length == 0 ? "No matching records." : "";
            Results.ItemsSource = next.Rows.Select(row => DescribeRow(next, row)).ToArray();
            if (next.Rows.Length > 0)
            {
                Results.SelectedIndex = 0;
                Results.ScrollIntoView(Results.SelectedItem);
                Preview.IsEnabled = true;
            }
        }
        catch (OperationCanceledException) when (current.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (query != current) return;
            ClearView();
            Status.Text = $"{Scope}  /  {Tab}  ·  Unavailable";
            Notice.Text = ex.Message;
            Notice.Visibility = Visibility.Visible;
            Empty.Text = "Could not read this store.";
        }
        finally
        {
            if (query == current)
            {
                query = null;
                CancelRead.Visibility = Visibility.Collapsed;
            }
        }
    }

    private static string Describe(LabView snapshot) =>
        $"{snapshot.Scope}  /  {snapshot.Tab}  ·  {snapshot.Rows.Length:N0} " +
        (snapshot.Rows.Length == 1 ? "record" : "records");

    private sealed record Row(string Title, string Badge, string Summary, string[] Cells);

    private static Row DescribeRow(LabView snapshot, string[] cells)
    {
        string Get(string name)
        {
            int i = Array.FindIndex(snapshot.Columns, key => key.Equals(name, StringComparison.OrdinalIgnoreCase));
            return i < 0 ? "" : cells[i];
        }
        string Join(params string[] names) => string.Join("   ·   ", names.Select(Get).Where(s => s.Length > 0));
        string Usage()
        {
            var summary = new List<string> { Get("operation") };
            void Add(string column, string suffix)
            {
                if (Get(column) is { Length: > 0 } value) summary.Add(value + suffix);
            }
            Add("tokens", " tokens");
            Add("input_tokens", " in");
            Add("output_tokens", " out");
            Add("elapsed_ms", " ms");
            if (Get("retry_of") is { Length: > 0 } previous) summary.Add("Retry of " + previous);
            Add("status", "");
            return string.Join("   ·   ", summary);
        }
        return snapshot.Tab switch
        {
            "Documents" => new(Get("Heading"), Get("Type"), Join("Path", "Location"), cells),
            "Logs" => new(Get("code"), Get("severity"), Join("installation", "component", "operation"), cells),
            "Catalog" => new(Join("name", "version"), Get("source_state"), Join("type", "source"), cells),
            "Bridge" => new(Get("pair"), Get("platform"), Join("installation", "workspace", "project"), cells),
            _ => new(Join("level", "sample"), Get("source"), Usage(), cells)
        };
    }

    private void Result_Changed(object sender, SelectionChangedEventArgs e)
    {
        if (view == null || Results.SelectedItem is not Row row) return;
        DetailTitle.Text = row.Title;
        var fields = new List<KeyValuePair<string, string>>();
        foreach (var (key, value) in view.Columns.Zip(row.Cells))
        {
            if (Tab == "Documents" && key == "Text")
            {
                Passage.Text = value;
                Passage.Visibility = Visibility.Visible;
                continue;
            }
            string label = key switch
            {
                "operation" when Tab == "Usage" => "Operation (run)",
                "elapsed_ms" => "Elapsed (ms)",
                "duration_ms" => "Duration (ms)",
                _ => CultureInfo.InvariantCulture.TextInfo.ToTitleCase(key.Replace('_', ' '))
            };
            fields.Add(new(label, value.Length == 0 ? "—" : value));
        }
        Details.ItemsSource = fields;
        Inspector.ScrollToTop();
    }

    private void Preview_Click(object sender, RoutedEventArgs e)
    {
        if (view == null) return;
        Preview.IsEnabled = false;
        Review.Visibility = Visibility.Visible;
        ListPanel.Visibility = RecordPanel.Visibility = Receipt.Visibility = Visibility.Collapsed;
        ExportScope.Text = Describe(view);
        ExportFilter.Text = view.Filter.Length == 0 ? "All displayed rows" : $"Current filter  ·  {view.Filter}";
        Sensitive.Text = view.Sensitive.Length == 0 ? "None identified" : string.Join(", ", view.Sensitive);
        ReviewScroll.ScrollToTop();
        Destination.Focus();
    }

    private void CloseReview()
    {
        Preview.IsEnabled = view?.Rows.Length > 0;
        Review.Visibility = Visibility.Collapsed;
        ListPanel.Visibility = RecordPanel.Visibility = Visibility.Visible;
        ExportStatus.Text = ExportScope.Text = Sensitive.Text = ExportFilter.Text = "";
        Destination.Clear();
    }

    private void CancelExport_Click(object sender, RoutedEventArgs e)
    {
        if (writing != null) writing.Cancel();
        else CloseReview();
    }

    private void Browse_Click(object sender, RoutedEventArgs e)
    {
        var picker = new SaveFileDialog
        {
            Title = "Choose a new JSON file", Filter = "JSON files (*.json)|*.json",
            DefaultExt = ".json", OverwritePrompt = false, AddToRecent = false
        };
        if (picker.ShowDialog(this) == true) Destination.Text = picker.FileName;
    }

    private void Destination_Changed(object sender, TextChangedEventArgs e)
    {
        string file = Destination.Text.Trim();
        Confirm.IsEnabled = Path.IsPathFullyQualified(file) && file.EndsWith(".json", StringComparison.OrdinalIgnoreCase);
        FullDestination.Text = Confirm.IsEnabled || file.Length == 0 ? file : "Choose an absolute path ending in .json.";
        ExportStatus.Text = "";
    }

    private void Confirm_Click(object sender, RoutedEventArgs e) => Activity = ExportAsync();

    private async Task ExportAsync()
    {
        if (view == null || writing != null || !Confirm.IsEnabled) return;
        string file = Destination.Text.Trim();
        using var current = new CancellationTokenSource();
        writing = current;
        Scopes.IsEnabled = Views.IsEnabled = Filter.IsEnabled = Query.IsEnabled = false;
        Destination.IsEnabled = Browse.IsEnabled = Confirm.IsEnabled = false;
        ExportStatus.Text = "Writing JSON…";
        try
        {
            await browser.ExportAsync(view, file, current.Token);
            CloseReview();
            Receipt.Text = $"Saved {Describe(view)} to {file}";
            Receipt.Visibility = Visibility.Visible;
        }
        catch (OperationCanceledException) when (current.IsCancellationRequested) { CloseReview(); }
        catch (Exception ex) { ExportStatus.Text = ex.Message; }
        finally
        {
            writing = null;
            Scopes.IsEnabled = Views.IsEnabled = Filter.IsEnabled = Query.IsEnabled = true;
            Destination.IsEnabled = Browse.IsEnabled = true;
            Confirm.IsEnabled = Review.Visibility == Visibility.Visible;
        }
    }
}
