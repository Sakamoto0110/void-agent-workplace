using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace Vaw.Setup;

internal sealed partial class BridgeWindow
{
    private bool ConfirmClaudeEnvironment(string root, string[] projects) =>
        EnvironmentPrompt(root, projects).ShowDialog() == true;

    private Window EnvironmentPrompt(string root, string[] projects)
    {
        var window = Dialogs.WindowFor(this, "Claude Desktop environment", 660, 560);
        window.ShowInTaskbar = false;
        var layout = new DockPanel { Margin = new Thickness(20, 16, 20, 16) };
        var footer = new StackPanel { Margin = new Thickness(0, 12, 0, 0) };
        footer.Children.Add(new TextBlock
        {
            Text = "Have you saved and selected this environment?",
            FontWeight = FontWeights.SemiBold, FontSize = 16
        });
        footer.Children.Add(new TextBlock
        {
            Text = "Yes rechecks the environment. Cancel stops before either chat is created.",
            Style = (Style)FindResource("MutedText"), Margin = new Thickness(0, 3, 0, 12)
        });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        var yes = new Button { Content = "Yes", MinWidth = 88, Margin = new Thickness(0, 0, 8, 0) };
        var cancel = new Button { Content = "Cancel", IsDefault = true, IsCancel = true,
            MinWidth = 88, Margin = new Thickness(0), Style = (Style)FindResource("Primary") };
        yes.Click += (_, _) => window.DialogResult = true;
        buttons.Children.Add(yes);
        buttons.Children.Add(cancel);
        footer.Children.Add(buttons);
        DockPanel.SetDock(footer, Dock.Bottom);
        layout.Children.Add(footer);

        var body = new StackPanel { Margin = new Thickness(0, 0, 6, 0) };
        body.Children.Add(new TextBlock
        {
            Text = "Check your Local environment", FontSize = 22, FontWeight = FontWeights.SemiBold
        });
        body.Children.Add(new TextBlock
        {
            Text = "VAW can only verify environments that Claude Desktop exposes. " +
                "Create or select a saved Local environment in Claude Desktop with these folders.",
            Margin = new Thickness(0, 6, 0, 14)
        });
        void AddPaths(string label, string text)
        {
            body.Children.Add(new TextBlock { Text = label, FontWeight = FontWeights.SemiBold });
            var paths = Dialogs.Readout(text);
            paths.AcceptsReturn = false;
            paths.Margin = new Thickness(0, 4, 0, 12);
            AutomationProperties.SetName(paths, label);
            body.Children.Add(paths);
        }
        AddPaths("Workspace root", root);
        AddPaths($"Additional project folders ({projects.Length})", string.Join(Environment.NewLine, projects));
        body.Children.Add(new TextBlock
        {
            Text = "Keep each project on its current branch and turn off worktrees. Save and select the environment, " +
                "then leave the Code message box empty."
        });
        layout.Children.Add(new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        window.Content = layout;
        FocusManager.SetFocusedElement(window, cancel);
        return window;
    }
}
