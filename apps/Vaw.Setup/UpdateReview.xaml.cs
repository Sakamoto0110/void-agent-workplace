using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Vaw.Setup;

internal partial class UpdateReview : Window
{
    private readonly List<CheckBox> additions = [];
    private readonly string[] reviewed;
    private readonly int removals;
    internal bool CanApply { get; }
    internal string[] Choices => additions.Where(c => c.IsChecked == true).Select(c => (string)c.Tag).ToArray();
    internal bool NeedsReview => !reviewed.SequenceEqual(Choices);

    internal UpdateReview(Window owner, Installation item, string version, JsonObject plan)
    {
        InitializeComponent();
        Owner = owner;
        Style = (Style)owner.FindResource(typeof(Window));
        string from = plan.Str("fromVersion"), to = plan.Str("toVersion");
        var agents = plan.Strings("agents");
        TargetName.Text = item.Id;
        TargetLocation.Text = item.Root + (agents.Length == 0 ? "" : "\n" + string.Join("  ·  ", agents));
        Versions.Text = $"VAW {(from.Length > 0 ? from : item.Version)}   →   {(to.Length > 0 ? to : version)}";
        bool current = plan.Str("status") == "current";
        bool reviewable = item.State == "resolved" || item is { State: "broken", Failure.OnlyOlderAdapters: true };
        CanApply = reviewable && !item.IsMember && item.Type == "project" &&
            from == item.Version && to == version && plan.Str("status") == "review" &&
            plan.Flag("canApply") && plan.Str("token").Length > 0;
        NoticeTitle.Text = CanApply ? "Choose new capabilities" : current ? "Already up to date" : "Comparison only";
        Explanation.Text = CanApply
            ? "New capabilities are selected by default. Clear any optional additions you don't want. Applying updates the installed adapters and keeps the previous packages on disk."
            : string.Join("\n", new[] { !reviewable ? "This installation failed its last check. Updates are disabled." : "",
                plan.Str("reason") }.Where(s => s.Length > 0));
        if (!CanApply && !current)
        {
            NoticeTitle.Foreground = (Brush)FindResource("Warning");
            if (Explanation.Text.Length == 0) Explanation.Text = "Refresh Installed and verify this installation before applying an update.";
        }

        Section(plan, "added", "New capabilities");
        Section(plan, "removed", "Removed from this installation");
        Section(plan, "changed", "Version changes");
        var retained = plan.Items("retained").ToArray();
        Unchanged.Visibility = retained.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        Unchanged.Header = $"Unchanged capabilities ({retained.Length})";
        foreach (var row in retained) Retained.Children.Add(Description(row, false));
        reviewed = Choices;
        removals = plan.Items("removed").Count();
        Continue.Visibility = CanApply ? Visibility.Visible : Visibility.Collapsed;
        Cancel.Content = CanApply ? "Cancel" : "Close";
        foreach (var check in additions)
        {
            check.Checked += (_, _) => UpdateTotals();
            check.Unchecked += (_, _) => UpdateTotals();
        }
        UpdateTotals();
        if (item.Type == "workspace" && plan.Str("workspaceCheck") is { Length: > 0 } workspaceStatus)
        {
            Title = "Workspace adapter check";
            if (from == to) Versions.Text = $"VAW {from}";
            NoticeTitle.Text = workspaceStatus switch
            {
                "up_to_date" => "Adapters up to date",
                "update_available" => "Adapter update available",
                _ => "Adapter update blocked"
            };
            if (workspaceStatus == "update_available") NoticeTitle.Foreground = (Brush)FindResource("Accent");
            var command = Dialogs.Readout(plan.Str("checkCommand"));
            Changes.Children.Add(new Label { Content = "Read-only check in PowerShell 7", Target = command,
                Foreground = (Brush)FindResource("Muted") });
            Changes.Children.Add(command);
            Totals.Text = "Workspace check only";
        }
    }

    private void UpdateTotals()
    {
        Totals.Text = CanApply ? $"{Choices.Length} to add   ·   {removals} to remove"
            : $"{additions.Count} new   ·   {removals} removed";
        Continue.Content = NeedsReview ? "Review choices" : "Apply update";
    }

    private void Section(JsonObject plan, string field, string title)
    {
        var rows = plan.Items(field).ToArray();
        if (rows.Length == 0) return;
        var body = new StackPanel();
        var heading = new TextBlock { Text = $"{title} ({rows.Length})", FontWeight = FontWeights.SemiBold, FontSize = 16 };
        if (field == "removed") heading.Foreground = (Brush)FindResource("Warning");
        body.Children.Add(heading);
        foreach (var row in rows)
        {
            var description = Description(row, field == "changed");
            if (field == "added")
            {
                description.Margin = new Thickness(0);
                bool selectable = row.Flag("eligible") && !row.Flag("required");
                var check = new CheckBox { Tag = row.Str("id"), IsChecked = row.Flag("selected"),
                    IsEnabled = CanApply && selectable, Content = description, Margin = new Thickness(0, 7, 0, 0) };
                additions.Add(check);
                body.Children.Add(check);
            }
            else body.Children.Add(description);
        }
        Changes.Children.Add(new Border { Style = (Style)FindResource("Panel"), Padding = new Thickness(13), Child = body });
    }

    private static StackPanel Description(JsonNode row, bool changed)
    {
        string id = row.Str("id"), name = row.Str("title"), version = row.Str("version");
        string versionText = changed ? $"{row.Str("oldVersion")} → {version}" : version;
        var body = new StackPanel { Margin = new Thickness(0, 6, 0, 0) };
        body.Children.Add(new TextBlock { Text = $"{id}  /  {versionText}" + (row.Flag("required") ? "  ·  Required" : "") });
        foreach (var detail in new[] { name == id ? "" : name, row.Str("reason") }.Where(s => s.Length > 0))
        {
            var note = new TextBlock { Text = detail, FontSize = 13 };
            note.SetResourceReference(ForegroundProperty, "Muted");
            body.Children.Add(note);
        }
        return body;
    }

    private void Continue_Click(object sender, RoutedEventArgs e)
    {
        if (CanApply) DialogResult = true;
    }
}
