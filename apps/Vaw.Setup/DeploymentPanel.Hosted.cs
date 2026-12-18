using System.IO;
using System.Text.Json.Nodes;
using System.Windows;
using Vaw.Deployment;
using static Vaw.Setup.DeploymentReport;

namespace Vaw.Setup;

internal sealed partial class DeploymentPanel
{
    private DeploymentHost? host;
    private GitHubCliStatus? signedIn;
    private JsonObject? preview;
    private string? runningAttempt;
    private bool preparing;
    private Task? observation;

    internal static DeploymentPanel ForInstallation(VawClient client, Installation scope, string subject, bool inspectionOnly)
    {
        // The production surface never dispatches through the simulation gateway.
        var panel = new DeploymentPanel(scope, subject, inspectionOnly, client.RequestAsync, (_, _) => false);
        if (!inspectionOnly) panel.host = new DeploymentHost(client, scope);
        return panel;
    }

    private string? HostedBlock(DeploymentReport report, string verb)
    {
        var view = report.View;
        if (report.Held || view.Str("hostedExecution") != "github_cli" ||
            view["localBinding"].Str("state") != "bound" || view["localBinding"].Str("ownerId") != scope.Id)
            return report.Reason;
        if (signedIn == null) return "Verify GitHub CLI sign-in first.";
        if (report.State != null && !view.Flag("verified")) return "Refresh to verify the latest journal revision.";
        string status = report.State.Str("status");
        bool terminal = status is "COMPLETED" or "ABORTED" or "ROLLED_BACK" or "SUPERSEDED";
        if (verb == "run") return view.Items("attempts").Any(row =>
            row.Str("status") is not ("COMPLETED" or "ABORTED" or "ROLLED_BACK" or "SUPERSEDED"))
            ? "Finish the current attempt before starting a new one." : null;
        if (report.State is not { } state) return "Select a recorded attempt.";
        bool recovering = state.Flag("recovering");
        return verb switch
        {
            "resume" when !terminal => null,
            "retry" when !recovering && status == "CI_FAILED" &&
                int.TryParse(Value(state, "retries"), out int count) &&
                int.TryParse(Value(state["policy"], "maxRetries"), out int limit) && count < limit => null,
            "abort" when !terminal && !recovering && status != "BUILD_PENDING" &&
                (state["intent"] == null || state.Str("intent").StartsWith("qualify-candidate/", StringComparison.Ordinal)) &&
                !Pairs(state["receipts"]).Any(p => p.Key.Split('/')[0] is "push" or "merge" or "publish") => null,
            "rollback" when !terminal || status == "COMPLETED" => null,
            _ => $"Unavailable in {report.Label}."
        };
    }

    private string Guidance(DeploymentReport report)
    {
        if (report.Held || report.View.Str("hostedExecution") != "github_cli" || report.State != null && !report.View.Flag("verified"))
            return report.Reason;
        return report.State.Str("status") switch
        {
            "BUILD_PENDING" => "Seal the requested integrated build, then review Resume. The attempt remains reserved.",
            "AWAITING_APPROVAL" => "Review the integrated packages with Resume before publishing.",
            "CI_FAILED" => "Inspect Build & CI before retrying or rolling back.",
            "RECOVERY_REQUIRED" when report.State.Flag("recovering") =>
                "Recovery stopped. Review the latest effects and resume the rollback.",
            "RECOVERY_REQUIRED" => "Check the pending operation against GitHub. Review Resume to reconcile it, or review Rollback.",
            "COMPLETED" => "Deployment completed. See Releases for package receipts and History for the delivery record.",
            "ROLLED_BACK" => "Rollback completed. See Recovery for the restored selection.",
            _ when runningAttempt != null => "Monitoring the local journal. The host owns GitHub checks and CI waits.",
            _ when report.State == null => "Deploy opens a read-only review of the installation request. Each operation needs its own approval.",
            _ => "Review the selected attempt before continuing. Each operation requires its own approval."
        };
    }

    private async void ReviewStart(object sender, RoutedEventArgs args)
    {
        if (Deploy.IsEnabled) await PrepareReview("run");
    }

    private async Task PrepareReview(string verb)
    {
        if (host == null || reading || preparing || Dispatching || preview != null ||
            current is not { } report || Blocked(report, verb) != null) return;
        int revision = lifetime;
        readRevision++;
        preparing = true;
        LockControls(true);
        NoticeText("Loading the plan and checking GitHub identity…", "Accent");
        try
        {
            var result = await host.PrepareAsync(verb);
            if (revision != lifetime) return;
            var plan = result["plan"]!;
            if (plan["accountId"]?.GetValue<long>() != signedIn?.AccountId ||
                (verb != "run" && (plan.Str("attempt") != report.Key || plan.Str("journalDigest") != report.Digest ||
                    result.Str("journalStatus") != report.State.Str("status"))))
                throw new InvalidDataException("The account or selected attempt changed. Refresh and review again.");
            ShowPlan(result, report);
        }
        catch (Exception ex)
        {
            if (revision == lifetime) NoticeText($"Review unavailable. {ex.Message}", "Error");
        }
        finally
        {
            preparing = false;
            if (revision == lifetime) LockControls(false);
        }
    }

    private void ConsentChanged(object sender, RoutedEventArgs args)
    {
        if (SubmitPlan != null)
            SubmitPlan.IsEnabled = !Dispatching && preview != null &&
                (preview.Str("approvalState") == "available" || Consent.IsChecked == true);
    }

    private void ForgetPlan()
    {
        preview = null;
        Consent.IsChecked = false;
        SubmitPlan.IsEnabled = false;
        ReviewArea.Visibility = Visibility.Collapsed;
        JournalArea.Visibility = JournalFooter.Visibility = Visibility.Visible;
    }

    private async void DiscardReview(object sender, RoutedEventArgs args)
    {
        if (Dispatching) return;
        ForgetPlan();
        await RefreshAsync();
    }

    private async void SubmitReview(object sender, RoutedEventArgs args)
    {
        if (host == null || preview is not { } reviewed || !SubmitPlan.IsEnabled || reading ||
            preparing || Dispatching || current is not { } report) return;
        var plan = reviewed["plan"]!;
        var verb = plan.Str("operation");
        bool granted = reviewed.Str("approvalState") == "available";
        if (!granted && Consent.IsChecked != true || Blocked(report, verb) != null) return;
        int revision = lifetime;
        string key = plan.Str("attempt");
        string digest = reviewed.Str("planSha256");
        string reference = granted ? "" : $"VAW Setup owner review / {verb} / {digest}";
        Dispatching = true;
        runningAttempt = key;
        ForgetPlan();
        LockControls(true);
        Pages.SelectedIndex = 0;
        Status.Text = "Starting";
        Status.Foreground = ColorFor("Accent");
        Observed.Text = "Submitted at " + DateTime.Now.ToString("T");
        ProgressLabel.Text = $"Working…    {key}    ·    {verb}    ·    Keep this window open";
        ProgressLabel.Visibility = Visibility.Visible;
        NoticeText("Checking the reviewed plan and approval before starting…", "Accent");
        if (verb == "run")
        {
            EmptyTitle.Text = "Waiting for the first journal entry…";
            EmptyReason.Text = "The host is checking the selected baseline and remote releases.";
            Pages.Visibility = Visibility.Collapsed;
            Empty.Visibility = Visibility.Visible;
        }
        JsonObject? outcome = null;
        string? error = null;
        try { outcome = await host.ExecuteAsync(verb, digest, reference); }
        catch (Exception ex) { error = ex.Message; }
        finally
        {
            // Drain an in-flight automatic refresh before taking the final reading.
            if (observation != null) await observation;
            runningAttempt = null;
            Dispatching = false;
            ProgressLabel.Visibility = Visibility.Collapsed;
            if (revision == lifetime)
            {
                await ReadAsync(outcome != null ? key : null);
                if (error != null) NoticeText($"Check the journal before retrying. {error}", "Error");
                else if (outcome != null && current != null && (outcome.Str("digest") != current.Digest ||
                    outcome.Str("status") != current.State.Str("status") || !current.View.Flag("verified")))
                    NoticeText("The host result and latest verified journal differ. Refresh before continuing.", "Warning");
            }
        }
    }
}
