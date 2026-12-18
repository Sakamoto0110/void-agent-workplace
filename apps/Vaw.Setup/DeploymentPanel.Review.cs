using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using static Vaw.Setup.DeploymentReport;

namespace Vaw.Setup;

internal sealed partial class DeploymentPanel
{
    private void ShowPlan(JsonObject review, DeploymentReport report)
    {
        foreach (var body in new[] { SummaryBody, SourceBody, PinBody, EffectsBody })
        {
            body.Children.Clear();
            if (body.Parent is ScrollViewer area) area.ScrollToTop();
        }
        var plan = review["plan"]!;
        var policy = review["policy"]!;
        var request = review["request"]!;
        string verb = plan.Str("operation");
        bool recovery = plan.Flag("recovery");
        bool publish = !recovery && verb == "resume" && review.Str("journalStatus") == "AWAITING_APPROVAL";
        bool granted = review.Str("approvalState") == "available";
        string action = publish ? "Publish releases" : verb switch
        {
            "run" => "Deploy", "retry" => "Retry CI", "rollback" => "Roll back",
            "abort" => "Abort", _ => recovery ? "Resume recovery" : "Resume"
        };
        var info = Card(SummaryBody, $"{action}   /   {plan.Str("attempt")}", "Review");
        string description = recovery ? "Restore the previous selection and reconcile affected branches and releases. Published files may already have been downloaded." :
            publish ? "Publish the integrated GitHub releases and activate the reviewed package set after all checks pass." :
            verb switch
            {
                "run" => "Push the proposed branches, open pull requests and merge after required checks. Publication requires a separate review of the integrated packages.",
                "retry" => "Retry eligible CI failures and continue this attempt on the same inputs.",
                "abort" => "Stop this attempt if the host confirms it can be abandoned safely.",
                _ when plan["snapshot"] != null => "Reconcile outstanding work and continue the previously approved release and activation.",
                _ => "Resume the selected attempt from the verified journal. Publication requires a separate review."
            };
        info.Children.Add(Text(description, "Muted"));
        Line(info, "GitHub", $"@{signedIn?.Login}   ·   {Value(plan, "accountId")}   ·   github.com");
        Line(info, "Installation", $"{scope.Id}   ·   {scope.Type}   ·   prior generation {Value(request, "expectedGeneration")}");
        Line(info, "Plan SHA-256", review.Str("planSha256"), true);
        if (plan["snapshot"] != null) Line(info, "Integrated snapshot", plan.Str("snapshot"), true);
        if (verb != "run" && report.State is { } stateAtReview)
        {
            Line(info, "Recorded state", report.Label);
            if (stateAtReview.Str("intent") is { Length: > 0 } intent) Line(info, "Pending operation", intent);
            if (stateAtReview.Str("error") is { Length: > 0 } reason) info.Children.Add(Text(reason, "Warning"));
        }
        var members = policy.Items("members").ToArray();
        var projects = Card(SummaryBody, "GitHub destinations", $"{members.Length} repositories");
        foreach (var member in members)
        {
            string id = member.Str("id");
            var source = request.Items("sources").Single(s => s.Str("id") == id);
            var destination = review.Items("destinations").Single(d => d.Str("member") == id);
            var repo = destination["repository"];
            var retained = member["retainRelease"];
            var package = review["snapshot"]?["packages"]?[id];
            string head = package?.Str("commit") ?? source.Str("head");
            string label = retained != null ? "Keep release" : recovery ? "Reconcile" : publish ? "Publish" :
                verb == "abort" ? "Stop" : "Candidate";
            var row = new Grid { Margin = new Thickness(0, 4, 0, 4) };
            string[] columns = [repo.Str("fullName"), member.Str("baseBranch"), source.Str("version"),
                head[..Math.Min(head.Length, 10)], label];
            int[] widths = [38, 13, 13, 18, 18];
            for (int i = 0; i < columns.Length; i++)
            {
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(widths[i], GridUnitType.Star) });
                var cell = Text(columns[i], i == 4 ? "Accent" : i == 1 || i == 3 ? "Muted" : "Ink", 14, i is 0 or 2);
                cell.ToolTip = i == 3 ? head : columns[i];
                Grid.SetColumn(cell, i);
                row.Children.Add(cell);
            }
            projects.Children.Add(row);

            var item = Card(SourceBody, repo.Str("fullName"), $"ID {Value(repo, "id")}");
            Line(item, "Source", source.Str("head"), true);
            Line(item, "Base", $"{member.Str("baseBranch")}   {source.Str("base")}", true);
            if (retained != null)
                Line(item, "Retain", $"{retained.Str("tag")}   {retained.Str("commit")}", true);
            else Line(item, "Proposed ref", $"{source.Str("topic")}   ·   {member.Str("mergeMethod")}");
            Line(item, "Required checks", string.Join("   ·   ", member.Items("checks").Select(c => c.Str("name"))));
            if (member.Str("ciExemption").Length > 0) Line(item, "Exemption", member.Str("ciExemption"));
            foreach (var workflow in destination.Items("workflows"))
            {
                Line(item, workflow.Str("path"), $"ID {Value(workflow,"id")}   ·   publisher {Value(workflow,"publisherId")}   ·   " +
                    $"{workflow.Str("candidateEvent")} → {workflow.Str("integratedEvent")}");
                Line(item, "Workflow blob", workflow.Str("blob"), true);
            }
            if (recovery)
            {
                var state = report.State!;
                var previous = state["prior"]?["snapshot"]?["packages"]?[id];
                var restore = Card(EffectsBody, member.Str("repository"), label);
                Line(restore, "Integrated commit", Value(state["plans"]?[id], "integratedSha", "No recorded merge"), true);
                Line(restore, "Previous base", source.Str("base"), true);
                Line(restore, "Prior package", $"{Value(previous, "version")}   {Value(previous, "commit")}", true);
                Line(restore, "Release", Value(state["releases"]?[id], "tag", "No new release recorded"));
                Line(restore, "Prior release", Value(state["previousReleases"]?[id], "tag"));
            }
            else if (package != null)
            {
                var output = Card(EffectsBody, member.Str("repository"), package.Str("version"));
                Line(output, "Commit", package.Str("commit"), true);
                Line(output, "Tree", package.Str("tree"), true);
                foreach (var build in package.Items("builds"))
                {
                    Line(output, "Build", $"{build.Str("platform")}   ·   {build.Str("configuration")}   ·   {build.Str("toolchain")}");
                    foreach (var file in build.Items("artifacts"))
                        Line(output, file.Str("path"), file.Str("sha256"), true);
                }
            }
        }

        var pins = Card(PinBody, "Installation and request");
        Line(pins, "Owner root", plan.Str("root"), true);
        Line(pins, "Previous snapshot", request.Str("previousSnapshot"), true);
        Line(pins, "Request", plan.Str("requestSha256"), true);
        Line(pins, "Policy", plan.Str("policySha256"), true);
        Line(pins, "Host controls", plan.Str("controlsSha256"), true);
        Line(pins, "Journal", Value(plan, "journalDigest", "New attempt"), true);
        var recipes = Card(PinBody, "Recipe pins");
        foreach (var pin in policy.Items("recipes"))
        {
            recipes.Children.Add(Text(pin.Str("path"), "Muted", 13));
            Line(recipes, "SHA-256", pin.Str("sha256"), true);
        }
        EffectsTab.Header = recovery ? "Recovery" : "Packages";
        EffectsTab.Visibility = EffectsBody.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        ReviewPages.SelectedIndex = 0;
        ApprovalMessage.Text = granted ? $"Approved for one start until {LocalTime(review.Str("approvalExpiresAt"))}. The host will recheck this plan." :
            "This approval covers one start of the displayed operation. Any change requires a new review.";
        Consent.IsChecked = false;
        Consent.Visibility = granted ? Visibility.Collapsed : Visibility.Visible;
        SubmitPlan.Content = granted ? action : $"Approve & {action}";
        SubmitPlan.IsEnabled = granted;
        preview = review;
        JournalArea.Visibility = JournalFooter.Visibility = Visibility.Collapsed;
        ReviewArea.Visibility = Visibility.Visible;
        Status.Text = granted ? "Approved" : "Review required";
        Status.Foreground = ColorFor("Accent");
        Observed.Text = "Plan prepared at " + DateTime.Now.ToString("T");
    }
}
