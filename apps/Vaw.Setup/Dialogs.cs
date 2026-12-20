using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Vaw.Setup;

internal static class Dialogs
{
    public static string? PickFolder(string title, string current = "")
    {
        var dialog = new Microsoft.Win32.OpenFolderDialog { Title = title };
        if (System.IO.Directory.Exists(current)) dialog.InitialDirectory = current;
        return dialog.ShowDialog() == true ? dialog.FolderName : null;
    }

    public static string? PickFile(string title, string filter)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog { Title = title, Filter = filter, CheckFileExists = true };
        return dialog.ShowDialog() == true ? dialog.FileName : null;
    }

    public static Window WindowFor(Window owner, string title, double width = 700, double height = 520)
    {
        return new Window
        {
            Title = title, Owner = owner, Width = width, Height = height, MinHeight = 300, MinWidth = 420,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, FontFamily = new FontFamily("Segoe UI"), FontSize = 14,
            Background = (Brush)owner.FindResource("Background"), Foreground = (Brush)owner.FindResource("Ink")
        };
    }

    public static void Report(Window owner, string title, string content)
    {
        var window = WindowFor(owner, title);
        var root = new DockPanel { Margin = new Thickness(19) };
        var close = new Button { Content = "Close", IsCancel = true, HorizontalAlignment = HorizontalAlignment.Right };
        DockPanel.SetDock(close, Dock.Bottom);
        root.Children.Add(close);
        root.Children.Add(Readout(content));
        window.Content = root;
        window.ShowDialog();
    }

    public static bool Review(Window owner, string title, string content, string action)
    {
        var window = WindowFor(owner, title);
        var root = new DockPanel { Margin = new Thickness(19) };
        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var accept = new Button { Content = action };
        accept.Click += (_, _) => window.DialogResult = true;
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true });
        buttons.Children.Add(accept);
        DockPanel.SetDock(buttons, Dock.Bottom);
        root.Children.Add(buttons);
        root.Children.Add(Readout(content));
        window.Content = root;
        return window.ShowDialog() == true;
    }

    public static TextBox Readout(string value) => new()
    {
        Text = value, IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, AcceptsReturn = true, Margin = new Thickness(0, 0, 0, 8)
    };

    public static (string Phrase, string Path)? ConfirmPurge(Window owner, string id, string governancePath, string summary)
    {
        var window = WindowFor(owner, "Permanent uninstall");
        var root = new DockPanel { Margin = new Thickness(18) };
        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var cancel = new Button { Content = "Cancel", IsCancel = true, IsDefault = true };
        var purge = new Button { Content = "Permanent uninstall", IsEnabled = false, Foreground = (Brush)owner.FindResource("Error") };
        buttons.Children.Add(cancel);
        buttons.Children.Add(purge);
        DockPanel.SetDock(buttons, Dock.Bottom);
        root.Children.Add(buttons);
        var form = new StackPanel();
        form.Children.Add(new TextBlock { Text = "This cannot be undone.", FontSize = 19, Foreground = (Brush)owner.FindResource("Error"),
            FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 6) });
        form.Children.Add(new TextBlock { Text = "This deletes the entire .governance folder, including files tracked by Git.",
            FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
        form.Children.Add(new TextBlock { Text = "Type PURGE " + id });
        var phrase = new TextBox();
        form.Children.Add(phrase);
        form.Children.Add(new TextBlock { Text = "Type the full path shown below." });
        form.Children.Add(new TextBlock { Text = governancePath, Margin = new Thickness(0, 4, 0, 4) });
        var path = new TextBox();
        form.Children.Add(path);
        var details = Readout(summary);
        details.Height = 150;
        form.Children.Add(details);
        root.Children.Add(new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        void Update() => purge.IsEnabled = phrase.Text == "PURGE " + id && path.Text == governancePath;
        phrase.TextChanged += (_, _) => Update();
        path.TextChanged += (_, _) => Update();
        purge.Click += (_, _) => window.DialogResult = true;
        window.Content = root;
        return window.ShowDialog() == true ? (phrase.Text, path.Text) : null;
    }
}
