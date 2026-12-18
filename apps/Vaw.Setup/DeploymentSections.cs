using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using static Vaw.Setup.DeploymentReport;

namespace Vaw.Setup;

internal sealed partial class DeploymentPanel
{
    private Brush StatusBrush(string status) => status.Replace('_', ' ').ToUpperInvariant() switch
    {
        "FAILED" or "FAILURE" or "CI FAILED" or "TIMED OUT" or "ERROR" or "RECOVERY REQUIRED" or "BLOCKED" => ColorFor("Error"),
        "PASSED" or "SUCCESS" or "COMPLETED" or "VERIFIED" or "ROLLED BACK" => Brushes.MediumAquamarine,
        "PENDING" or "QUEUED" or "CANCELLED" or "PR PENDING" or "CI PENDING" or "CI ATTENTION" or "INTERRUPTED" or
            "BUILD PENDING" or "AWAITING APPROVAL" or "RECOVERING" or "ROLLING BACK" => ColorFor("Warning"),
        _ => ColorFor("Accent")
    };

    private TextBlock Text(string value, string role = "Ink", int size = 14, bool strong = false) => new()
    {
        Text = value, Foreground = ColorFor(role), FontSize = size,
        FontWeight = strong ? FontWeights.SemiBold : FontWeights.Normal,
        VerticalAlignment = VerticalAlignment.Center,
        TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 2)
    };

    private StackPanel Card(Panel parent, string title, string? badge = null)
    {
        var content = new StackPanel();
        var heading = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
        if (!string.IsNullOrEmpty(badge))
        {
            var label = Text(badge.Replace('_', ' '), "Accent", 13, true);
            label.Foreground = StatusBrush(badge);
            var chip = new Border { CornerRadius = new CornerRadius(5), Background = ColorFor("Field"),
                Padding = new Thickness(9, 1, 9, 1), Margin = new Thickness(12, 0, 0, 0), Child = label };
            DockPanel.SetDock(chip, Dock.Right);
            heading.Children.Add(chip);
        }
        heading.Children.Add(Text(title, "Ink", 17, true));
        content.Children.Add(heading);
        parent.Children.Add(new Border { Child = content, Background = ColorFor("Surface"),
            BorderBrush = ColorFor("Divider"), BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8),
            Padding = new Thickness(16, 12, 16, 13), Margin = new Thickness(0, 0, 0, 10) });
        return content;
    }

    private void Line(Panel panel, string title, string value, bool copy = false)
    {
        var fields = new Grid { Margin = new Thickness(0, 2, 0, 2) };
        fields.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(157) });
        fields.ColumnDefinitions.Add(new ColumnDefinition());
        var key = Text(title, "Muted", 13);
        key.VerticalAlignment = VerticalAlignment.Top;
        fields.Children.Add(key);
        FrameworkElement data = copy && value != "—" ? new TextBox
        {
            Text = value, Background = Brushes.Transparent, BorderThickness = new Thickness(0), Foreground = ColorFor("Ink"),
            Padding = new Thickness(0), Margin = new Thickness(0, 1, 0, 1), Style = null, MinHeight = 0,
            FontFamily = new FontFamily("Consolas"), FontSize = 13, TextWrapping = TextWrapping.Wrap,
            IsReadOnly = true, IsReadOnlyCaretVisible = true, ToolTip = "Select and copy",
        } : Text(value);
        System.Windows.Automation.AutomationProperties.SetName(data, title);
        Grid.SetColumn(data, 1);
        fields.Children.Add(data);
        panel.Children.Add(fields);
    }

    private static string Join(JsonNode? node, string key, string fallback = "—") =>
        node.Strings(key) is { Length: > 0 } list ? string.Join("  ·  ", list) : fallback;

    private static IEnumerable<KeyValuePair<string, JsonNode?>> Pairs(JsonNode? node) =>
        node is JsonObject map ? map : Enumerable.Empty<KeyValuePair<string, JsonNode?>>();

    private static string Result(JsonObject state, JsonNode member)
    {
        string id = member.Str("id");
        var expected = member.Items("checks").ToArray();
        if (expected.Length == 0) return member.Str("ciExemption").Length > 0 ? "Exempt" : "Pending";
        var plan = state["plans"]?[id];
        bool post = state["integrated"]?[id] != null;
        string key = $"{(post ? "post" : "pre")}/{id}/{Value(state, "retries")}";
        var checks = state["checks"].Items(key).ToArray();
        var head = plan.Str(post ? "integratedSha" : "sourceSha");
        var results = new HashSet<string>();
        foreach (var c in expected)
        {
            var runs = checks.Where(x => c.Str("name") == x.Str("name")).ToArray();
            if (runs.Length == 0) { results.Add("Pending"); continue; }
            var run = runs[0];
            if (runs.Length != 1 || head.Length == 0 || run.Str("head") != head ||
                run.Str("base").Length == 0 || run.Str("base") != plan.Str("baseSha") ||
                run.Str("publisher") != c.Str("publisher") || run.Str("workflow") != c.Str("workflow") ||
                !int.TryParse(Value(run, "attempt"), out int n) || n < 1 ||
                string.IsNullOrWhiteSpace(run.Str("run")) || string.IsNullOrWhiteSpace(run.Str("evidence")))
                return "Unverified";
            results.Add(run.Str("state") switch
            {
                "running" or "in_progress" => "Running",
                "queued" or "requested" => "Queued",
                "pending" or "waiting" => "Pending",
                "timed_out" => "Timed out",
                "cancelled" => "Cancelled",
                "success" => "Passed",
                _ => "Failed"
            });
        }
        return new[] { "Failed", "Timed out", "Cancelled", "Running", "Queued", "Pending", "Passed" }.First(results.Contains);
    }

    private static string VisibilityLabel(JsonObject state, JsonNode member)
    {
        string id = member.Str("id");
        if (member["retainRelease"] != null)
            return state.Str("status") is "COMPLETED" or "ROLLED_BACK" ? "Retained" : "Keep existing";
        if (state.Str("status") == "ROLLED_BACK") return "Rolled back";
        return Value(state["releases"]?[id], "visibility", state["drafts"]?[id] != null ? "Draft" : "Unpublished");
    }

    private static string LocalStamp(string value) => DateTimeOffset.TryParse(value, out var time)
        ? time.ToLocalTime().ToString("G") : value;

    private static string WaitLabel(string kind) => kind switch
    {
        "missing" => "awaiting first result", "unavailable" => "provider unavailable",
        "workflow_running" => "waiting for prerequisites", "workflow_queued" => "waiting for workflow",
        "running" => "running", "queued" => "queued", _ => kind
    };

    private void Render(DeploymentReport report, bool retainPosition)
    {
        foreach (var body in new[] { Overview, Projects, Builds, Releases, Recovery, History })
        {
            body.Children.Clear();
            if (!retainPosition && body.Parent is ScrollViewer area) area.ScrollToTop();
        }
        var state = report.State!;
        var policy = state["policy"]!;
        var input = state["request"];
        var overview = Card(Overview, report.Key, report.Label);
        var waits = Pairs(state["ciWaits"]).Select(w => w.Value).OfType<JsonObject>().ToArray();
        if (state.Str("status") == "CI_PENDING" && waits.Length > 0)
        {
            var summary = string.Join("   ·   ", waits.GroupBy(w => w.Str("kind"))
                .Select(group => $"{group.Count()} {WaitLabel(group.Key)}"));
            Line(overview, "CI checks", summary);
            overview.ToolTip = state.Str("error");
            if (waits.Any(w => w.Str("level") is "warning" or "attention"))
                overview.Children.Add(Text("Check the wait deadlines in Build & CI.", "Warning"));
        }
        else if (state.Str("error") is { Length: > 0 } error)
        {
            var role = state.Str("status") is "PR_PENDING" or "CI_PENDING" or "CI_ATTENTION" or "BUILD_PENDING" ? "Warning" : "Error";
            overview.Children.Add(Text(error, role, 14, true));
        }
        if (state.Str("status") == "CI_PENDING" && state.Str("nextCiPollAt") is { Length: > 0 } poll)
            Line(overview, "Next CI poll", LocalStamp(poll));
        Line(overview, "Current phase", Value(state, "phase").Replace('_', ' '));
        var previous = Value(state["prior"], "generation");
        var activated = Value(state, "selectedGeneration", "");
        var generation = activated.Length > 0 ? $"Prior {previous}   →   Activated {activated}" :
            $"Prior {previous}   ·   No activation receipt";
        Line(overview, "Generation", generation);
        Line(overview, "Release approval", Value(state["approval"], "authority", "Pending"));
        var graph = Card(Overview, "Project dependencies");
        var members = policy.Items("members").ToArray();
        if (members.Length == 0) graph.Children.Add(Text("This attempt has no member graph.", "Warning"));
        foreach (var member in members)
        {
            string id = member.Str("id");
            string ci = Result(state, member);
            var row = new Grid { Margin = new Thickness(0, 6, 0, 6) };
            foreach (int width in new[] { 3, 4, 2, 2 })
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(width, GridUnitType.Star) });
            var fields = new[] {
                Text(id, "Ink", 14, true),
                Text(member.Strings("dependsOn").Length > 0 ? "←  " + Join(member, "dependsOn") : "Independent", "Muted", 13),
                Text("CI   " + ci, "Ink", 13, true),
                Text(VisibilityLabel(state, member), "Muted", 13)
            };
            fields[2].Foreground = StatusBrush(ci);
            for (int i = 0; i < fields.Length; i++)
            {
                fields[i].Margin = new Thickness(0, 2, 10, 2);
                Grid.SetColumn(fields[i], i);
                row.Children.Add(fields[i]);
            }
            graph.Children.Add(row);
            ShowSource(state, member);
            ShowCI(state, member, ci);
            ShowRelease(state, member);
        }
        var details = Card(Overview, "Policy and identity");
        Line(details, "Previous snapshot", Value(input, "previousSnapshot"), true);
        if (state["approval"] != null) Line(details, "Approved snapshot", Value(state["approval"], "snapshot"), true);
        Line(details, "Policy", $"{Value(policy, "mode")}   ·   Revision {Value(policy, "revision")}");
        Line(details, "Policy digest", Value(input, "policyHash"), true);
        Line(details, "Scope restrictions", scope.Policy.Length > 0 ? scope.Policy : "No additional restrictions recorded");
        Line(details, "Pending operation", Value(state, "intent", "None recorded"));
        Line(details, "CI retries", $"{Value(state, "retries")} of {Value(policy, "maxRetries")}");
        var adoption = Card(Releases, "Consumer adoption");
        foreach (var row in policy.Items("consumers"))
        {
            Line(adoption, row.Str("id"), Join(row, "products"));
            Line(adoption, "Recorded snapshot", Value(state["adoption"], row.Str("id"), "Pending inspection"), true);
        }
        adoption.Children.Add(Text("Receipts describe the last observation. Recheck running consumers before promotion.", "Muted", 13));
        ShowRecovery(report);
        ShowHistory(report);
    }

    private void ShowSource(JsonObject state, JsonNode member)
    {
        var id = member.Str("id");
        var source = state["request"].Items("sources").FirstOrDefault(x => x.Str("id") == id);
        var plan = state["plans"]?[id];
        var pr = state["pulls"]?[id];
        var body = Card(Projects, id, pr == null ? "No PR" : $"PR #{Value(pr, "number")}   {Value(pr, "state")}");
        Line(body, "Repository", Value(member, "repository"));
        Line(body, "Delivery", $"{Value(source, "topic")}  →  {Value(member, "baseBranch")}   ·   {Value(member, "mergeMethod")}");
        Line(body, "Depends on", Join(member, "dependsOn", "Independent"));
        Line(body, "Source SHA", Value(source, "head"), true);
        Line(body, "Base SHA", Value(source, "base"), true);
        Line(body, "PR head", Value(pr, "head"), true);
        if (plan?["treeSha"] != null) Line(body, "Planned tree SHA", Value(plan, "treeSha"), true);
        Line(body, "Candidate commits", Join(plan, "commits"), true);
        Line(body, "Integration plan", Join(plan, "integratedCommits"), true);
        Line(body, "Integrated source", Value(state["integrated"]?[id], "commit", "Pending verification"), true);
        Line(body, "Tree", Value(state["integrated"]?[id], "tree"), true);
        if (state["reversions"]?[id] != null) Line(body, "Compensation", Value(state["reversions"], id), true);
    }

    private void ShowCI(JsonObject state, JsonNode member, string ci)
    {
        var id = member.Str("id");
        var body = Card(Builds, id, ci);
        if (state.Str("status") is "CI_PENDING" or "CI_ATTENTION")
        {
            foreach (var wait in Pairs(state["ciWaits"]).Select(w => w.Value).OfType<JsonObject>()
                .Where(w => w.Str("member") == id))
            {
                var color = wait.Str("level") is "warning" or "attention" ? "Warning" : "Accent";
                body.Children.Add(Text($"{wait.Str("check")}   ·   {WaitLabel(wait.Str("kind"))}", color, 14, true));
                Line(body, "Wait window", $"{LocalStamp(wait.Str("since"))}   →   {LocalStamp(wait.Str("deadline"))}");
            }
        }
        Line(body, "Platforms", Join(member, "platforms"));
        Line(body, "Configurations", Join(member, "configurations"));
        Line(body, "Required suites", Join(member, "tests"));
        if (member.Str("ciExemption") is { Length: > 0 } exemption) Line(body, "Exemption", exemption);
        foreach (var requirement in member.Items("checks"))
            Line(body, "Expected check", $"{Value(requirement, "publisher")}  /  {Value(requirement, "workflow")}  /  {Value(requirement, "name")}");
        foreach (var pair in Pairs(state["checks"]).Where(x => x.Key.StartsWith($"pre/{id}/", StringComparison.Ordinal)
            || x.Key.StartsWith($"post/{id}/", StringComparison.Ordinal)))
        foreach (var check in pair.Value?.AsArray().OfType<JsonNode>() ?? [])
        {
            var stageName = pair.Key.StartsWith("post/", StringComparison.Ordinal) ? "Integrated" : "Candidate";
            body.Children.Add(Text($"{stageName}   ·   {Value(check, "name")}   ·   {Value(check, "state")}", "Accent", 15, true));
            Line(body, "Publisher / workflow", $"{Value(check,"publisher")}  /  {Value(check,"workflow")}");
            Line(body, "Run / attempt", $"{Value(check,"run")}  /  {Value(check,"attempt")}");
            Line(body, "Checked head", Value(check, "head"), true);
            Line(body, "Checked base", Value(check, "base"), true);
            if (check["hosted"] is JsonObject hosted)
            {
                Line(body, "GitHub event", Value(hosted, "event"));
                Line(body, "Repo / workflow ID", $"{Value(hosted, "repositoryId")}  /  {Value(hosted, "workflowId")}");
                Line(body, "Job / check ID", $"{Value(hosted, "jobId")}  /  {Value(hosted, "checkId")}");
                Line(body, "Workflow head SHA", Value(hosted, "workflowHead"), true);
                if (hosted["previewSha"] != null)
                    Line(body, "PR preview SHA", Value(hosted, "previewSha"), true);
                Line(body, "Tested commit SHA", Value(hosted, "checkedSha"), true);
                Line(body, "Tested tree SHA", Value(hosted, "tree"), true);
            }
            Line(body, "Check evidence", Value(check, "evidence"), true);
        }
        foreach (var stage in new[] { "candidates", "integrated" })
        {
            var label = stage == "candidates" ? "Candidate" : "Integrated";
            var package = state[stage]?[id];
            if (package == null) { Line(body, label, "No package proof"); continue; }
            foreach (var build in package.Items("builds"))
            {
                body.Children.Add(Text($"{label}  /  {Value(build,"platform")}  /  {Value(build,"configuration")}", "Accent", 15, true));
                Line(body, "Toolchain", Value(build, "toolchain"));
                Line(body, "Completed tests", Join(build, "tests"));
                if (build["abi"] != null) Line(body, "ABI", Value(build, "abi"));
                Line(body, "Build evidence", Value(build["evidence"], "path"), true);
                Line(body, "Evidence SHA-256", Value(build["evidence"], "sha256"), true);
                foreach (var used in Pairs(build["consumed"])) Line(body, "Input  /  " + used.Key, used.Value?.ToString() ?? "—", true);
                foreach (var dependency in Pairs(build["resolved"]))
                {
                    Line(body, "Resolved version", $"{dependency.Key}   ·   {Value(dependency.Value, "version")}");
                    Line(body, "Dependency SHA", Value(dependency.Value, "commit"), true);
                    foreach (var artifact in dependency.Value.Items("inputs"))
                        Line(body, Value(artifact, "path"), Value(artifact, "sha256"), true);
                }
                foreach (var file in build.Items("artifacts"))
                {
                    Line(body, "Output", Value(file,"path"), true);
                    Line(body, "Output SHA-256", Value(file,"sha256"), true);
                }
            }
        }
    }

    private void ShowRelease(JsonObject state, JsonNode member)
    {
        var id = member.Str("id");
        var release = state["releases"]?[id];
        var draft = state["drafts"]?[id];
        var prior = state["previousReleases"]?[id];
        var body = Card(Releases, Value(member, "package", id), VisibilityLabel(state, member));
        Line(body, "Project", id);
        Line(body, "Previous version", Value(prior, "version", "No prior release"));
        if (member["retainRelease"] is { } pin)
        {
            Line(body, "Keep release", $"{Value(pin, "tag")}   ·   {Value(pin, "id")}");
            Line(body, "Tagged commit", Value(pin, "commit"), true);
            Line(body, "CI commit", Value(state["plans"]?[id], "sourceSha"), true);
        }
        else Line(body, "Candidate version", Value(state["candidates"]?[id], "version"));
        if (draft != null) Receipt("Draft receipt", draft);
        if (release != null) Receipt("Release receipt", release);
        void Receipt(string label, JsonNode proof)
        {
            Line(body, label, $"{Value(proof, "version")}   ·   {Value(proof, "tag")}   ·   {Value(proof, "id")}");
            Line(body, "Target SHA", Value(proof, "target"), true);
            Line(body, "Package digest", Value(proof, "digest"), true);
            foreach (var asset in Pairs(proof["assets"])) Line(body, asset.Key, asset.Value?.ToString() ?? "—", true);
        }
    }

    private void ShowRecovery(DeploymentReport report)
    {
        var state = report.State!;
        var steps = report.View.Items("preview").ToArray();
        var head = Card(Recovery, "Recovery preview", state.Flag("recovering") ? "Recovering" : "Inspection");
        Line(head, "Target snapshot", Value(state["request"], "previousSnapshot"), true);
        Line(head, "Pending effect", Value(state, "intent", "None recorded"));
        if (steps.Length == 0) head.Children.Add(Text("No recovery steps are available.", "Muted"));
        foreach (var step in steps)
        {
            head.Children.Add(Text($"{Value(step,"project")}   ·   {Value(step,"action")}", "Accent", 15, true));
            Line(head, "From", Value(step, "from"), true);
            Line(head, "To", Value(step, "to"), true);
        }
        var permissions = Card(Recovery, "Action availability");
        foreach (var command in commands)
            Line(permissions, (string)command.Content, Blocked(report, (string)command.Tag) ?? "Available after review");
        var receipts = Card(Recovery, "Effect receipts");
        if (!Pairs(state["receipts"]).Any()) receipts.Children.Add(Text("No receipts recorded.", "Muted"));
        foreach (var item in Pairs(state["receipts"])) Line(receipts, item.Key, item.Value?.ToString() ?? "—", true);
    }

    private void ShowHistory(DeploymentReport report)
    {
        var body = Card(History, "Deployment journal", report.View.Flag("verified") ? "Verified" : "Unverified");
        Line(body, "Revision digest", report.Digest, true);
        var rows = report.View.Items("events").Reverse().ToArray();
        if (rows.Length == 0) body.Children.Add(Text("No event records are available.", "Muted"));
        foreach (var entry in rows)
        {
            body.Children.Add(Text($"#{Value(entry,"sequence")}    {Value(entry,"event")}   ·   {Value(entry,"status")}", "Ink", 14, true));
            body.Children.Add(Text($"{LocalStamp(Value(entry,"at"))}    {Value(entry,"phase")}", "Muted", 13));
        }
    }
}
