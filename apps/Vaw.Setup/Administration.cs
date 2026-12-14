using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

public partial class MainWindow
{
    private async void Advanced_Click(object sender, RoutedEventArgs e)
    {
        if (client is null) { Settings_Click(sender, e); return; }
        if (!fresh) await RunAsync(() => RefreshAsync());
        if (!fresh || Installations.ItemsSource is not Installation[] entries) return;
        var items = entries.Where(row => row.State == "resolved").OrderBy(row => row.Id).ToArray();
        var window = Dialogs.WindowFor(this, "VAW administration", 640, 510);
        var pane = new DockPanel { Margin = new Thickness(22) };
        var heading = new StackPanel();
        heading.Children.Add(new TextBlock { Text = "Manage an installation", FontSize = 22, FontWeight = FontWeights.SemiBold });
        heading.Children.Add(new TextBlock { Text = items.Length == 0 ? "Discover a project in Setup to get started." :
            "Edit a project profile, review its policies or inspect activity. Review and apply skill changes in Setup.",
            Style = (Style)FindResource("MutedText"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 7, 0, 14) });
        DockPanel.SetDock(heading, Dock.Top);
        pane.Children.Add(heading);
        var actions = new WrapPanel { Margin = new Thickness(0, 12, 0, 0) };
        DockPanel.SetDock(actions, Dock.Bottom);
        pane.Children.Add(actions);
        var list = new ListBox { Name = "AdministrationProjects" };
        foreach (var item in items)
        {
            var label = new StackPanel { Margin = new Thickness(6) };
            label.Children.Add(new TextBlock { Text = $"{item.Id}   ·   {item.Summary}", FontWeight = FontWeights.SemiBold });
            label.Children.Add(new TextBlock { Text = item.Root, Style = (Style)FindResource("MutedText"), TextWrapping = TextWrapping.Wrap });
            list.Items.Add(new ListBoxItem { Content = label, Tag = item });
        }
        pane.Children.Add(list);
        string choice = "";
        Button ActionButton(string text)
        {
            var button = new Button { Content = text, IsEnabled = items.Length > 0 };
            button.Click += (_, _) => { choice = text; window.DialogResult = true; };
            actions.Children.Add(button);
            return button;
        }
        var profile = ActionButton("Edit profile");
        profile.Style = (Style)FindResource("Primary");
        ActionButton("Configuration");
        ActionButton("Policies");
        ActionButton("Activity");
        list.SelectionChanged += (_, _) =>
        {
            profile.IsEnabled = list.SelectedItem is ListBoxItem { Tag: Installation { Type: "project" } };
        };
        profile.IsEnabled = false;
        if (items.Length > 0) list.SelectedIndex = Math.Max(0, Array.IndexOf(items, Selected));
        window.Content = pane;
        if (window.ShowDialog() != true || list.SelectedItem is not ListBoxItem { Tag: Installation project }) return;
        ScopeSearch.Clear();
        Installations.SelectedItem = project;
        MainTabs.SelectedItem = InstalledTab;
        switch (choice)
        {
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
                });
                break;
        }
    }
}
