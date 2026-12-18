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
        { Interval = TimeSpan.FromMinutes(1) };
    private int lifetime;
    private int readRevision;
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
        bool loaded = false;
        void UpdateTimer() => journalTimer.IsEnabled = loaded && AutoRefresh.IsChecked == true;
        AutoRefresh.Checked += (_, _) => UpdateTimer();
        AutoRefresh.Unchecked += (_, _) => UpdateTimer();
        Loaded += (_, _) => { loaded = true; UpdateTimer(); };
        Unloaded += (_, _) =>
        {
            loaded = false;
            UpdateTimer();
            lifetime++;
            readRevision++;
            reading = false;
            gitHubCheck?.Cancel();
            ForgetPlan();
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
        return host != null ? HostedBlock(report, verb) : report.Blocked(verb);
    }

    private void LockControls(bool active)
    {
        active |= Dispatching || preview != null || preparing;
        if (host != null)
        {
            Deploy.Visibility = Visibility.Visible;
            string? reason = active ? "Operation in progress." :
                current is null ? "Read the journal first." : Blocked(current, "run");
            Deploy.IsEnabled = reason == null;
            Deploy.ToolTip = reason ?? "Review the configured request before starting a deployment.";
            CheckGitHub.IsEnabled = gitHubCheck == null && !Dispatching && !preparing;
            SignInGitHub.IsEnabled = CheckGitHub.IsEnabled && SignInGitHub.Visibility == Visibility.Visible;
        }
        Attempts.IsEnabled = !active && Attempts.Items.Count > 1;
        Refresh.IsEnabled = !active || (runningAttempt != null && !reading);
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

    public Task RefreshAsync() => runningAttempt != null ? ObserveAsync() : ReadAsync(current?.Key);
    private async void Refresh_Click(object sender, RoutedEventArgs e) => await RefreshAsync();

    // This timer observes the local journal only. The coordinator owns remote polling.
    internal Task PollJournalAsync() => journalTimer.IsEnabled && !Attempts.IsDropDownOpen
        ? ObserveAsync() : Task.CompletedTask;

    private Task ObserveAsync() => observation is { IsCompleted: false } ? observation
        : observation = ReadAsync(runningAttempt != null ? null : current?.Key, true);

    private async Task ReadAsync(string? key, bool background = false)
    {
        if (reading || preparing || preview != null || Dispatching && runningAttempt == null) return;
        // Manual reads and reviews supersede any pending timer result. Keep the
        // last verified view interactive while a background request is in flight.
        int revision = ++readRevision;
        if (!background)
        {
            reading = true;
            LockControls(true);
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
            if (revision != readRevision || background && Attempts.IsDropDownOpen) return;
            if (runningAttempt != null && answer.Str("key") != runningAttempt) return;
            Observed.Text = $"Journal read at {DateTime.Now:T}";
            if (background && current != null && JsonNode.DeepEquals(current.View, answer)) return;
            var report = new DeploymentReport(answer, scope.Id, key);
            reading = true; // Suppress selection events while replacing the attempt list.
            Attempts.ItemsSource = report.Attempts;
            Attempts.SelectedValue = report.Key;
            var binding = answer["localBinding"] as JsonObject;
            Status.Text = report.Held ? "Owner hold" : report.CanMutate || host != null && report.State != null ? report.Label : binding?.Str("state") switch
            {
                "bound" => "Locally bound",
                "stale" => "Review binding",
                _ => "Owner hold released"
            };
            Status.Foreground = report.Held ? ColorFor("Warning") : StatusBrush(report.Label);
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
            NoticeText(inspectionOnly ? "Inspection only. " + report.Reason :
                host != null ? Guidance(report) : report.Reason,
                report.Held || inspectionOnly ? "Warning" : "Muted");
            current = report;
        }
        catch (Exception ex)
        {
            if (revision != readRevision) return;
            reading = true;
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
            if (revision == readRevision && reading)
            {
                reading = false;
                LockControls(false);
            }
        }
    }

    private async void Perform(object sender, RoutedEventArgs args)
    {
        if (sender is not Button { IsEnabled: true, Tag: string verb } b || !commands.Contains(b) ||
            current is not { } report || reading || Dispatching || Blocked(report, verb) != null) return;
        if (host != null) { await PrepareReview(verb); return; }
        var label = (string)b.Content;
        int revision = lifetime;
        string? failure = null;
        bool submitted = false;
        readRevision++;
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
