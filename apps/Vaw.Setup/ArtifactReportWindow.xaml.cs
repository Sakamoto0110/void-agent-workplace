using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

internal partial class ArtifactReportWindow : Window
{
    private readonly ArtifactReport report;

    public ArtifactReportWindow(ArtifactReport report)
    {
        this.report = report;
        InitializeComponent();
        When.Text = ArtifactReport.LocalTime(report.Source.Str("generatedAt"));
        Policy.Text = $"All projects in policy   ·   {report.Source.Str("policyPath")}";
        Totals.Text = report.Totals;
        if (report.Source.Str("artifactContract") == "void.build-artifacts/1")
            Notice.Text = "Read only. Estimates include protected items. No global sweep.";
        else if (report.Source.Flag("sweepDeletionSuspended"))
            Notice.Text += " Global deletion is suspended.";
        Alerts.Text = report.Alerts switch { 0 => "", 1 => "1 budget alert", var count => $"{count} budget alerts" };
        Views.SelectionChanged += ViewChanged;
        ShowGroups();
    }

    private void ViewChanged(object sender, SelectionChangedEventArgs e)
    {
        if (e.Source == Views) ShowGroups();
    }

    private void ShowGroups()
    {
        if (Views.SelectedItem is not TabItem tab) return;
        var json = Views.SelectedIndex == report.Views.Length;
        Raw.Visibility = json ? Visibility.Visible : Visibility.Collapsed;
        ReportPane.Visibility = json ? Visibility.Collapsed : Visibility.Visible;
        if (json)
        {
            if (Raw.Text.Length == 0) Raw.Text = report.Source.Format();
            return;
        }

        var groups = report.Views[Views.SelectedIndex];
        GroupTitle.Text = $"{tab.Header}   ·   {groups.Length:N0}";
        NoGroups.Visibility = groups.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        Groups.ItemsSource = groups;
        Groups.SelectedIndex = groups.Length > 0 ? 0 : -1;
        if (Groups.SelectedItem != null) Groups.ScrollIntoView(Groups.SelectedItem);
    }

    private void GroupChanged(object sender, SelectionChangedEventArgs e)
    {
        var group = Groups.SelectedItem as ArtifactReport.Group;
        ItemTitle.Text = group == null ? "Artifacts" : $"Artifacts   /   {group.Title}";
        Artifacts.ItemsSource = group?.Items;
        NoItems.Visibility = Artifacts.HasItems ? Visibility.Collapsed : Visibility.Visible;
        Artifacts.SelectedIndex = Artifacts.HasItems ? 0 : -1;
        if (Artifacts.SelectedItem != null) Artifacts.ScrollIntoView(Artifacts.SelectedItem);
    }

    private void ItemChanged(object sender, SelectionChangedEventArgs e)
    {
        Details.ItemsSource = (Artifacts.SelectedItem as ArtifactReport.Artifact)?.Details();
        Inspector.ScrollToTop();
    }
}
