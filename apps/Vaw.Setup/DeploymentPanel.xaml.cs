using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Vaw.Deployment;

namespace Vaw.Setup;

// Inspection does not dispatch any deployment operation. An action carries the exact
// journal revision the user reviewed, which the coordinator must check again.
internal sealed partial class DeploymentPanel : UserControl
{
    private readonly Installation scope;
    private readonly bool inspectionOnly;
    private readonly Func<string, object, Task<JsonObject>> request;
    private readonly Func<string, string, bool> confirm;
    private readonly Button[] commands;
    private readonly DispatcherTimer journalTimer = new(DispatcherPriority.Background)
        { Interval = TimeSpan.FromSeconds(20) };
    private int lifetime;
    private DeploymentReport? current;
    private bool reading;
    internal bool Dispatching { get; private set; }

    public DeploymentPanel(Installation scope, string subject, bool inspectionOnly,
        Func<string, object, Task<JsonObject>> request, Func<string, string, bool> confirm)
        : this(scope, subject, inspectionOnly, request, confirm,
            stop => Task.Run(() => GitHubCliSession.CheckAsync(stop), stop), SignInAsync) { }

    internal DeploymentPanel(Installation scope, string subject, bool inspectionOnly,
        Func<string, object, Task<JsonObject>> request, Func<string, string, bool> confirm,
        Func<CancellationToken, Task<GitHubCliStatus>> checkGitHub, Func<CancellationToken, Task> signIn)
    {
        InitializeComponent();
        this.scope = scope;
        this.inspectionOnly = inspectionOnly;
        this.request = request;
        this.confirm = confirm;
        this.checkGitHub = checkGitHub;
        this.signIn = signIn;
        commands = [Retry, Resume, Abort, Rollback];
        Subject.Text = (scope.Type == "workspace" ? "Workspace" : "Project") + "   /   " +
            scope.Id + (subject == scope.Id ? "" : "   /   " + subject);
        Pages.Visibility = Visibility.Collapsed;
        journalTimer.Tick += async (_, _) => await PollJournalAsync();
        Loaded += (_, _) => journalTimer.Start();
        Unloaded += (_, _) =>
        {
            journalTimer.Stop();
            lifetime++;
            gitHubCheck?.Cancel();
            current = null;
            LockControls(true);
        };
    }

    private Brush ColorFor(string key) => (Brush)FindResource(key);

    private void NoticeText(string text, string role)
    {
        Notice.Text = text;
        Notice.ToolTip = text;
        Notice.Foreground = ColorFor(role);
    }

    private string? Blocked(DeploymentReport report, string verb)
    {
        if (inspectionOnly) return "This installation allows inspection only.";
        if (scope.State != "resolved" || scope.IsMember || scope.Paused || !scope.SkillsEnabled)
            return "This scope is paused or cannot manage deployments.";
        return report.Blocked(verb);
    }

    private void LockControls(bool active)
    {
        Attempts.IsEnabled = !active && Attempts.Items.Count > 1;
        Refresh.IsEnabled = !active;
        Close.IsEnabled = !Dispatching;
        foreach (var b in commands)
        {
            string? reason = active ? "Operation in progress." :
                current is null ? "No deployment selected." : Blocked(current, (string)b.Tag);
            b.IsEnabled = reason is null;
            b.ToolTip = reason ?? $"Review {b.Content} before submitting.";
            AutomationProperties.SetHelpText(b, (string)b.ToolTip);
        }
    }

    private async void SelectAttempt(object sender, SelectionChangedEventArgs args)
    {
        if (!reading && !Dispatching && Attempts.SelectedValue is string key && key != current?.Key)
            await ReadAsync(key);
    }

    public Task RefreshAsync() => ReadAsync(current?.Key);
    private async void Refresh_Click(object sender, RoutedEventArgs e) => await RefreshAsync();

    // This timer observes the local journal only. The coordinator owns remote polling.
    internal Task PollJournalAsync() => journalTimer.IsEnabled && !Attempts.IsDropDownOpen
        ? ReadAsync(current?.Key, true) : Task.CompletedTask;

    private async Task ReadAsync(string? key, bool background = false)
    {
        if (reading || Dispatching) return;
        int revision = lifetime;
        reading = true;
        LockControls(true);
        if (!background)
        {
            current = null;
            Pages.Visibility = Visibility.Collapsed;
            Empty.Visibility = Visibility.Visible;
            Status.Text = "Inspecting";
            Status.Foreground = ColorFor("Accent");
            EmptyTitle.Text = "Reading deployment journal…";
            EmptyReason.Text = Observed.Text = "";
            NoticeText("Fetching the latest recorded state.", "Muted");
        }
        try
        {
            var input = new JsonObject { ["id"] = scope.Id, ["path"] = scope.Root };
            if (!string.IsNullOrEmpty(key)) input["key"] = key;
            var answer = await request("deployment-view", input);
            if (revision != lifetime) return;
            var report = new DeploymentReport(answer, scope.Id, key);
            Observed.Text = $"Journal read at {DateTime.Now:T}   ·   Refreshes every 20 s";
            if (background && current != null && JsonNode.DeepEquals(current.View, answer)) return;
            Attempts.ItemsSource = report.Attempts;
            Attempts.SelectedValue = report.Key;
            var binding = answer["localBinding"] as JsonObject;
            Status.Text = report.Held ? "Owner hold" : report.CanMutate ? report.Label : binding?.Str("state") switch
            {
                "bound" => "Locally bound",
                "stale" => "Review binding",
                _ => "Owner hold released"
            };
            Status.Foreground = report.Held ? ColorFor("Warning") : !report.CanMutate ? ColorFor("Accent") : StatusBrush(report.Label);
            if (report.State is null)
            {
                Pages.Visibility = Visibility.Collapsed;
                Empty.Visibility = Visibility.Visible;
                EmptyTitle.Text = "No deployment attempts";
                EmptyReason.Text = binding?.Str("state") == "bound" && binding["members"] is JsonArray members
                    ? $"{binding.Str("ownerId")}   ·   {string.Join(", ", members.Select(m => m?.ToString()))}"
                    : "This scope has no recorded deployment. Refresh to read the journal again.";
            }
            else
            {
                Render(report, background && current?.Key == report.Key);
                Pages.Visibility = Visibility.Visible;
                Empty.Visibility = Visibility.Collapsed;
            }
            NoticeText(inspectionOnly ? "Inspection only. " + report.Reason : report.Reason,
                report.Held || inspectionOnly ? "Warning" : "Muted");
            current = report;
        }
        catch (Exception ex)
        {
            if (revision != lifetime) return;
            current = null;
            Observed.Text = "";
            Attempts.ItemsSource = null;
            Pages.Visibility = Visibility.Collapsed;
            Empty.Visibility = Visibility.Visible;
            Status.Text = "Unavailable";
            Status.Foreground = ColorFor("Error");
            EmptyTitle.Text = "Could not read the deployment";
            EmptyReason.Text = ex.Message;
            NoticeText("Actions are blocked until the journal can be verified. Refresh to try again.", "Warning");
        }
        finally
        {
            reading = false;
            if (revision == lifetime) LockControls(false);
            else if (journalTimer.IsEnabled) await PollJournalAsync();
        }
    }

    private async void Perform(object sender, RoutedEventArgs args)
    {
        if (sender is not Button { IsEnabled: true, Tag: string verb } b || !commands.Contains(b) ||
            current is not { } report || reading || Dispatching || Blocked(report, verb) != null) return;
        var label = (string)b.Content;
        int revision = lifetime;
        string? failure = null;
        bool submitted = false;
        Dispatching = true;
        LockControls(true);
        try
        {
            if (!confirm(label, report.Summary(scope.Id, verb)) || revision != lifetime) return;
            submitted = true;
            NoticeText($"Waiting for {label}…", "Accent");
            var result = await request("deployment-action", new
            {
                id = scope.Id, path = scope.Root, key = report.Key, digest = report.Digest, verb
            });
            if (result.Str("status") is "error" or "blocked" or "denied")
                failure = result.Str("message").Length == 0 ? "The coordinator refused the operation." : result.Str("message");
        }
        catch (Exception ex) { failure = ex.Message; }
        finally
        {
            Dispatching = false;
            if (revision != lifetime) await PollJournalAsync();
            else if (submitted) await ReadAsync(report.Key);
            else LockControls(false);
            if (revision == lifetime && failure != null) NoticeText($"Check the journal before retrying. {failure}", "Error");
        }
    }
}
