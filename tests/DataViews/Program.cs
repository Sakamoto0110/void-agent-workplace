using System.Collections.Concurrent;
using System.IO;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Vaw.Data;
using Vaw.Setup;

// Pump only test continuations on the STA. Starting the WPF dispatcher would
// also run Setup startup. Leave native windows, pickers and registrations alone.
internal sealed class OfflineApp : SynchronizationContext
{
    private readonly BlockingCollection<Action> work = [];

    public override void Post(SendOrPostCallback callback, object? state) => work.Add(() => callback(state));

    [STAThread]
    public static void Main(string[] args)
    {
        if (args is not [var root, var output] || !Path.IsPathFullyQualified(root) ||
            !Path.IsPathFullyQualified(output) || Path.Exists(output) ||
            Path.GetFullPath(output).StartsWith(Path.TrimEndingDirectorySeparator(Path.GetFullPath(root)) + Path.DirectorySeparatorChar,
                StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("Use DataViews <absolute laboratory> <new absolute output directory>.");
        Directory.CreateDirectory(output);
        var settings = Path.Combine(output, "unexpected-settings");
        Environment.SetEnvironmentVariable("VAW_SETUP_SETTINGS_DIR", settings);
        var app = new App();
        app.InitializeComponent();
        var context = new OfflineApp();
        SetSynchronizationContext(context);
        Task test = Verify(root, output);
        while (!test.IsCompleted)
        {
            if (!context.work.TryTake(out var action, TimeSpan.FromSeconds(30))) throw new TimeoutException();
            action();
        }
        test.GetAwaiter().GetResult();
        Check(!Path.Exists(settings));
        Console.WriteLine("PASS Setup lab entry, late reads, cancellation, T13 details, filtered export and search");
    }

    private static void Check(bool ok, [CallerArgumentExpression(nameof(ok))] string? test = null)
    {
        if (!ok) throw new InvalidDataException("DataViews failed: " + test);
    }

    private static void Click(Button button)
    {
        Check(button.IsEnabled && button.Visibility == Visibility.Visible);
        button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    }

    private static async Task CheckLateReads(LabBrowser browser)
    {
        var original = await browser.ReadAsync("global", "Logs", "", default);
        TaskCompletionSource<LabView>? pending = null;
        CancellationToken delayed = default;
        Task<LabView> Read(string scope, string tab, string filter, CancellationToken token)
        {
            if (pending == null) return browser.ReadAsync(scope, tab, filter, token);
            delayed = token;
            return pending.Task;
        }

        var window = new DataLabWindow(browser, Read);
        await window.Activity;
        Check(window.Results.Items.Count == original.Rows.Length && window.Preview.IsEnabled);
        Check(window.Location.Text == original.Path && window.Updated.Text.Contains($"Schema {original.Schema}"));
        var late = pending = new(TaskCreationOptions.RunContinuationsAsynchronously);
        Click(window.Query);
        var first = window.Activity;
        var oldRead = delayed;
        pending = new(TaskCreationOptions.RunContinuationsAsynchronously);
        window.Scopes.SelectedItem = "team";
        Check(oldRead.IsCancellationRequested && window.Results.Items.Count == 0 && window.Location.Text == "");
        pending.SetResult(await browser.ReadAsync("team", "Logs", "", delayed));
        pending = null;
        await window.Activity;
        late.SetResult(original);
        await first;
        Check(window.Status.Text.StartsWith("team") && window.Location.Text != original.Path);

        pending = new(TaskCreationOptions.RunContinuationsAsynchronously);
        Click(window.Query);
        var cancelled = window.Activity;
        Click(window.CancelRead);
        Check(delayed.IsCancellationRequested);
        pending.SetException(new IOException("Late lock failure"));
        pending = null;
        await cancelled;
        Check(window.Empty.Text == "Query cancelled." && window.Notice.Text == "" && !window.Preview.IsEnabled);
        pending = new(TaskCreationOptions.RunContinuationsAsynchronously);
        Click(window.Query);
        pending.SetException(new IOException("The team store is locked."));
        pending = null;
        await window.Activity;
        Check(window.Notice.Text.Contains("locked") && !window.Preview.IsEnabled);
    }

    private static async Task Verify(string root, string output)
    {
        var app = (App)Application.Current;
        string[][] invalid = [[], ["--data-lab"], ["--data-lab", "relative"], [root], ["--data-lab", root, "extra"]];
        foreach (var args in invalid)
        {
            try { app.PrepareLaboratory(args); }
            catch (ArgumentException) { continue; }
            throw new InvalidDataException("Accepted invalid laboratory startup arguments.");
        }
        var browser = new LabBrowser(root);
        var window = app.PrepareLaboratory(["--data-lab", root]);
        Check(app.MainWindow == window && app.StartupUri == null && app.Windows.Count == 1);
        var content = (UIElement)window.Content;
        window.Content = null;
        var canvas = new Border { Background = window.Background, Child = content };
        TextElement.SetForeground(canvas, window.Foreground);
        TextElement.SetFontSize(canvas, window.FontSize);
        TextElement.SetFontFamily(canvas, window.FontFamily);
        void Capture(string name, int width = 1024, int height = 690)
        {
            Check(!window.IsVisible && !window.IsLoaded);
            canvas.Measure(new Size(width, height));
            canvas.Arrange(new Rect(0, 0, width, height));
            canvas.UpdateLayout();
            var pixels = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
            pixels.Render(canvas);
            var png = new PngBitmapEncoder();
            png.Frames.Add(BitmapFrame.Create(pixels));
            using var file = File.Open(Path.Combine(output, name + ".png"), FileMode.CreateNew);
            png.Save(file);
        }
        async Task Select(string tab)
        {
            window.Views.SelectedItem = window.Views.Items.Cast<TabItem>().Single(item => (string)item.Header == tab);
            await window.Activity;
        }
        async Task Search(string text)
        {
            window.Filter.Text = text;
            Check(!window.Preview.IsEnabled && window.Results.Items.Count == 0);
            Click(window.Query);
            await window.Activity;
        }
        string Field(string key) => window.Details.Items.Cast<KeyValuePair<string, string>>()
            .Single(row => row.Key == key).Value;

        await window.Activity;
        Check(window.Preview.IsEnabled && window.Results.Items.Count > 0);
        await CheckLateReads(browser);
        window.Scopes.SelectedItem = "team";
        await window.Activity;
        Check(Field("Installation") == "team");
        await Search("missing-log-9930");
        Check(window.Empty.Text == "No matching records." && window.Notice.Text != "The team store is locked.");
        await Search("work.completed");
        Check(Field("Code") == "work.completed");
        Capture("logs", 754, 530);
        await Select("Catalog");
        Check(Field("Source").Length > 1 && Field("Revision").Length > 1);
        Capture("catalog");
        await Select("Bridge");
        Check(Field("Workspace") == "suite" && Field("Project") == "—");
        await Select("Usage");
        await Search("pilot-01");
        var usage = await browser.ReadAsync("team", "Usage", "pilot-01", default);
        Check(window.Results.Items.Count == 9 && usage.Rows.Length == 9);
        // BrowserCases independently reconciles this projection against the original
        // report and T05. Check every displayed cell, including a measured zero.
        for (int i = 0; i < usage.Rows.Length; i++)
        {
            window.Results.SelectedIndex = i;
            var displayed = window.Details.Items.Cast<KeyValuePair<string, string>>().Select(pair => pair.Value);
            Check(displayed.SequenceEqual(usage.Rows[i].Select(value => value == "" ? "—" : value)));
        }
        window.Results.SelectedIndex = 3;
        Check(Field("Level") == "turn" && Field("Input Tokens") == "145" && Field("Output Tokens") == "30");
        Capture("usage");
        window.Results.SelectedIndex = 5;
        Check(Field("Sample") == "r2" && Field("Retry Of") == "r1" && Field("Attempt") == "2");
        canvas.UpdateLayout();
        var retry = (FrameworkElement)window.Details.ItemContainerGenerator.ContainerFromIndex(11);
        var last = (FrameworkElement)window.Details.ItemContainerGenerator.ContainerFromIndex(window.Details.Items.Count - 1);
        last.BringIntoView();
        canvas.UpdateLayout();
        Capture("retry");
        Check(window.Inspector.VerticalOffset > 0 && retry.TranslatePoint(new Point(), window.Inspector).Y >= 0 &&
              last.TranslatePoint(new Point(0, last.ActualHeight), window.Inspector).Y <= window.Inspector.ViewportHeight + 1);
        await Search("expand");
        Check(window.Results.Items.Count == 1 && Field("Source") == "Unavailable" && Field("Elapsed (ms)") == "9");

        string destination = Path.Combine(output, "usage.json");
        void Review()
        {
            Click(window.Preview);
            window.Destination.Text = destination;
            Check(window.ExportScope.Text.Contains("team") && window.ExportScope.Text.Contains("Usage"));
            Check(window.Sensitive.Text.Contains("operation") && window.FullDestination.Text == destination);
        }
        Review();
        Capture("review", 754, 530);
        Check(window.Confirm.TranslatePoint(new Point(0, window.Confirm.ActualHeight), canvas).Y < canvas.ActualHeight);
        Click(window.CancelExport);
        Check(!File.Exists(destination) && window.Review.Visibility == Visibility.Collapsed);
        Review();
        Click(window.Confirm);
        await window.Activity;
        var json = JsonSerializer.Deserialize<LabView>(File.ReadAllText(destination), JsonSerializerOptions.Web)!;
        Check(json is { Scope: "team", Tab: "Usage", Filter: "expand", Rows.Length: 1 });
        Check(json.Rows[0][Array.IndexOf(json.Columns, "sample")] == "expand");
        Check(!Directory.EnumerateFiles(output, "*.tmp").Any());

        window.Scopes.SelectedItem = "standalone";
        await window.Activity;
        Check(window.Results.Items.Count == 0 && window.Details.Items.Count == 0 && window.Receipt.Text == "");
        window.Scopes.SelectedItem = "global";
        await window.Activity;
        await Select("Documents");
        await Search("deployment/1");
        Check(window.Results.Items.Count > 0 && window.Passage.Visibility == Visibility.Visible);
        Check(Field("Path") == "contracts/deployment/deployment.md" && window.Passage.Text.Length > 0);
        Capture("documents");
        window.Scopes.SelectedItem = "team";
        Check(window.Passage.Text == "" && window.Details.Items.Count == 0 && !window.Preview.IsEnabled);
        await window.Activity;
        Check(window.Results.Items.Count == 0 && window.Notice.Text.Length > 0);
        Check(!window.IsVisible && !window.IsLoaded);
    }
}
