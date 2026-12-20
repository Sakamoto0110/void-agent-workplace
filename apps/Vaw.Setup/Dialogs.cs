using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Vaw.Setup;

internal sealed record RemovalTarget(string Id, string GovernancePath, string Action, string Details)
{
    public string Effect => Action switch
    {
        "purge" => "Uninstall and delete the entire .governance folder, including tracked files.",
        "delete" => "Uninstall VAW. Keep .governance and remove managed packages and registration files.",
        "detach" => "End workspace access only. Leave this project's files and .governance untouched.",
        _ => throw new InvalidOperationException("Unknown removal action.")
    };
}

internal sealed record PurgeAnswer(string Id, string Phrase, string ConfirmedPath);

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

    private static void RequirePurgeAnswer(Window window, Button accept, string id, string governancePath, TextBox phrase, TextBox path)
    {
        void Update() => accept.IsEnabled = phrase.Text == "PURGE " + id && path.Text == governancePath;
        phrase.TextChanged += (_, _) => Update();
        path.TextChanged += (_, _) => Update();
        accept.Click += (_, _) => window.Tag = new PurgeAnswer(id, phrase.Text, path.Text);
    }

    public static Window RemovalReview(Window owner, string id, bool permanent, string governancePath, string summary)
    {
        string action = permanent ? "Permanent uninstall" : "Uninstall";
        var window = WindowFor(owner, $"{action}  ·  {id}", 690, permanent ? 610 : 480);
        var root = new DockPanel { Margin = new Thickness(18) };
        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        var accept = new Button { Content = action, IsEnabled = !permanent };
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true, IsDefault = true });
        buttons.Children.Add(accept);
        DockPanel.SetDock(buttons, Dock.Bottom);
        root.Children.Add(buttons);
        var form = new StackPanel();
        form.Children.Add(new TextBlock { Text = $"{action} for {id}?", FontSize = 20, FontWeight = FontWeights.SemiBold,
            Margin = new Thickness(0, 0, 0, 8) });
        if (permanent)
        {
            var error = (Brush)owner.FindResource("Error");
            accept.Foreground = error;
            form.Children.Add(new TextBlock { Text = "Permanent deletion cannot be undone.", Foreground = error,
                FontSize = 17, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 6) });
            form.Children.Add(new TextBlock { Text = "This deletes the entire .governance folder, including files tracked by Git.",
                TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10) });
            form.Children.Add(new TextBlock { Text = "Type PURGE " + id });
            var phrase = new TextBox { Margin = new Thickness(0, 4, 0, 10) };
            form.Children.Add(phrase);
            form.Children.Add(new TextBlock { Text = "Confirm the exact folder by typing its full path." });
            form.Children.Add(new TextBlock { Text = governancePath, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) });
            var path = new TextBox { Margin = new Thickness(0, 0, 0, 12) };
            form.Children.Add(path);
            RequirePurgeAnswer(window, accept, id, governancePath, phrase, path);
        }
        var details = Readout(summary);
        details.Height = permanent ? 190 : 320;
        form.Children.Add(details);
        root.Children.Add(new ScrollViewer { Content = form, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        accept.Click += (_, _) => window.DialogResult = true;
        window.Content = root;
        return window;
    }

    public static Window WorkspaceRemovalReview(Window owner, RemovalTarget[] targets)
    {
        bool permanent = targets[0].Action == "purge";
        string action = permanent ? "Permanent uninstall" : "Uninstall";
        var window = WindowFor(owner, $"{action}  ·  {targets[0].Id}", 750, 700);
        var root = new DockPanel { Margin = new Thickness(18) };
        var accent = (Brush)owner.FindResource("Accent");
        var error = (Brush)owner.FindResource("Error");
        var muted = (Brush)owner.FindResource("Muted");
        int projects = targets.Skip(1).Count(t => t.Action != "detach");
        int accessOnly = targets.Length - projects - 1;
        var header = new StackPanel { Margin = new Thickness(0, 0, 0, 12) };
        header.Children.Add(new TextBlock { Text = $"{action} for {targets[0].Id}?", FontSize = 20, FontWeight = FontWeights.SemiBold });
        header.Children.Add(new TextBlock
        {
            Text = $"1 workspace  ·  {projects} project installation{(projects == 1 ? "" : "s")}" +
                (accessOnly > 0 ? $"  ·  {accessOnly} access-only member{(accessOnly == 1 ? "" : "s")}" : ""),
            Foreground = accent, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 5, 0, 6)
        });
        header.Children.Add(new TextBlock
        {
            Text = permanent
                ? "Permanent deletion cannot be undone. Confirming the workspace approves all actions listed below."
                : "All listed installations will be uninstalled together. Each .governance folder will be kept.",
            Foreground = permanent ? error : muted
        });
        DockPanel.SetDock(header, Dock.Top);
        root.Children.Add(header);

        var buttons = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
        var accept = new Button { Content = action, IsEnabled = !permanent, Margin = new Thickness(0) };
        if (permanent) accept.Foreground = error;
        buttons.Children.Add(new Button { Content = "Cancel", IsCancel = true, IsDefault = true, Margin = new Thickness(0, 0, 8, 0) });
        buttons.Children.Add(accept);
        DockPanel.SetDock(buttons, Dock.Bottom);
        root.Children.Add(buttons);

        var cards = new StackPanel();
        foreach (var target in targets)
        {
            var form = new StackPanel();
            string kind = target == targets[0] ? "Workspace" : target.Action == "detach" ? "Access only" : "Project";
            form.Children.Add(new TextBlock { Text = $"{kind}  ·  {target.Id}", FontSize = 16, FontWeight = FontWeights.SemiBold });
            form.Children.Add(new TextBlock { Text = permanent && target.Action == "delete"
                ? "Uninstall VAW and keep .governance. VAW could not verify that it created this folder."
                : target.Effect, Foreground = target.Action == "purge" ? error : muted,
                Margin = new Thickness(0, 4, 0, 4) });
            form.Children.Add(new TextBlock { Text = target.GovernancePath });
            if (target.Details.Length > 0)
                form.Children.Add(new Expander
                {
                    Header = "Managed paths", Content = Readout(target.Details), Foreground = accent,
                    Margin = new Thickness(0, 6, 0, 0)
                });
            if (permanent && target == targets[0])
            {
                var phrase = new TextBox();
                var path = new TextBox();
                form.Children.Add(new Label { Content = "Type PURGE " + target.Id, Target = phrase, Foreground = muted,
                    Padding = new Thickness(0, 8, 0, 4) });
                form.Children.Add(phrase);
                form.Children.Add(new Label { Content = "Type the workspace .governance path shown above", Target = path, Foreground = muted,
                    Padding = new Thickness(0, 0, 0, 4) });
                form.Children.Add(path);
                RequirePurgeAnswer(window, accept, target.Id, target.GovernancePath, phrase, path);
            }
            cards.Children.Add(new Border { Style = (Style)owner.FindResource("Panel"), Padding = new Thickness(14), Child = form });
        }
        accept.Click += (_, _) => window.DialogResult = true;
        root.Children.Add(new ScrollViewer { Content = cards, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        window.Content = root;
        return window;
    }
}
