using System.IO;
using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

public partial class MainWindow
{
    private async void Advanced_Click(object sender, RoutedEventArgs e)
    {
        if (client is null) { Settings_Click(sender, e); return; }
        if (!fresh) await RunAsync(() => RefreshAsync(), loading: true);
        if (!fresh || Installations.ItemsSource is not Installation[] entries) return;
        var window = Dialogs.WindowFor(this, "VAW administration", 920, 675);
        window.MinWidth = 700;
        window.MinHeight = 460;
        var panel = new AdministrationPanel(entries, Selected, inspectionOnly);
        Installation? project = null;
        string choice = "";
        panel.Requested += (row, action) =>
        {
            project = row;
            choice = action;
            window.DialogResult = true;
        };
        window.Content = panel;
        window.PreviewKeyDown += (_, key) =>
        {
            if (key.Key == System.Windows.Input.Key.Escape) window.DialogResult = false;
        };
        if (window.ShowDialog() != true || project is null) return;
        SelectScope(project);
        MainTabs.SelectedItem = InstalledTab;
        switch (choice)
        {
            case "Deployments":
                var scope = project.IsMember
                    ? entries.FirstOrDefault(x => x.Id == project.OwnerId && x.State == "resolved" && x.Type == "workspace")
                    : project;
                if (scope is null)
                {
                    Dialogs.Report(this, "Deployments", "Resolve the owning workspace before inspecting this member.");
                    break;
                }
                var deployments = Dialogs.WindowFor(this, "VAW deployments", 1060, 780);
                deployments.MinWidth = 720;
                deployments.MinHeight = 500;
                var page = DeploymentPanel.ForInstallation(Client, scope, project.Id, inspectionOnly);
                page.AutoRefresh.IsChecked = settings.DeploymentAutoRefresh;
                page.AutoRefresh.Click += (_, _) =>
                {
                    settings = settings with { DeploymentAutoRefresh = page.AutoRefresh.IsChecked == true };
                    try { settings.Write(); }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                    {
                        Status.Text = "Could not save the auto-refresh preference. " + ex.Message;
                    }
                };
                deployments.Content = page;
                deployments.Loaded += async (_, _) => await Task.WhenAll(page.RefreshAsync(), page.RefreshGitHubAsync());
                deployments.Closing += (_, args) => args.Cancel = page.Dispatching;
                deployments.PreviewKeyDown += (_, key) =>
                {
                    if (key.Key == System.Windows.Input.Key.Escape && !page.Dispatching) deployments.Close();
                };
                deployments.ShowDialog();
                break;
            case "Activity": ProjectActivity_Click(sender, e); break;
            case "Policies": Policy_Click(sender, e); break;
            case "Configuration": ReviewConfiguration_Click(sender, e); break;
            case "Edit profile":
                await RunAsync(async () =>
                {
                    var review = await Client.RequestAsync("review-configuration", new { id = project.Id, path = project.Root });
                    var member = review.Items("members").SingleOrDefault();
                    if (member?["edit"] is not null) await EditProfileAsync(project, member);
                    else if (project.Setup.Length == 0 && member?["adapters"]?.AsArray().Count is not > 0)
                    {
                        ProjectType.IsChecked = true;
                        TargetPath.Text = project.Root;
                        ActivationId.Text = project.Id;
                        ProfileId.Clear();
                        ProfilesPath.Clear();
                        BindingsPath.Clear();
                        RemoteName.Clear();
                        CodexDestination.Clear();
                        ClaudeDestination.Clear();
                        ReplaceAdapters.IsChecked = LocalBinding.IsChecked = EnableProjectBridge.IsChecked = false;
                        assistedBinding = null;
                        draftRoot = null;
                        MainTabs.SelectedItem = SetupTab;
                        await DiscoverAsync();
                        if (HasProjectPlan) Customize_Click(new Button { Tag = "skills" }, e);
                    }
                    else throw new InvalidOperationException("This configuration requires workspace management or a verified installation receipt. Open Configuration for details.");
                }, loading: true);
                break;
        }
    }
}
