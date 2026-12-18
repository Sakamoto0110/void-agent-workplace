using System.Windows;
using System.Windows.Controls;

namespace Vaw.Setup;

public partial class NewPairedChats : UserControl
{
    public NewPairedChats()
    {
        InitializeComponent();
        ProjectGrip.Attach(44, 138, Codex, Claude);
        ProjectViewport.SizeChanged += (_, _) => ProjectGrip.SetLimit(ProjectViewport.ActualHeight - 84);
        Separate.Click += (_, _) =>
        {
            bool split = Separate.IsChecked == true;
            SecondColumn.Width = split ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
            Claude.Visibility = split ? Visibility.Visible : Visibility.Collapsed;
            ProjectLabel.Text = split ? "Starting projects" : "Project for both chats";
            if (split && Claude.SelectedItem == null) Claude.SelectedItem = Codex.SelectedItem;
            UpdateSelection();
        };
        Codex.SelectionChanged += (_, _) => UpdateSelection();
        Claude.SelectionChanged += (_, _) => UpdateSelection();
        ChatName.TextChanged += (_, _) => UpdateSelection();
    }

    internal void SetProjects(Installation[] choices, string? preferred)
    {
        Codex.ItemsSource = Claude.ItemsSource = choices;
        Separate.Visibility = choices.Length > 1 ? Visibility.Visible : Visibility.Collapsed;
        Extra.Children.Clear();
        foreach (var project in choices)
        {
            var box = new CheckBox { Tag = project, Content = project.Id, ToolTip = project.Root };
            box.Click += (_, _) => UpdateSelection();
            Extra.Children.Add(box);
        }
        // Do not guess which workspace member the user wants.
        Codex.SelectedItem = choices.Length == 1 ? choices[0] : choices.FirstOrDefault(row =>
            string.Equals(row.Root, preferred, StringComparison.OrdinalIgnoreCase));
        UpdateSelection();
    }

    internal Installation? First => Codex.SelectedItem as Installation;
    internal Installation? Second => Separate.IsChecked == true ? Claude.SelectedItem as Installation : First;
    internal string DefaultName => First == Second ? First?.Id ?? "" : $"{First?.Id} + {Second?.Id}";
    internal Installation[] Selected => Extra.Children.OfType<CheckBox>()
        .Where(box => box.IsChecked == true).Select(box => (Installation)box.Tag).ToArray();

    internal void UpdateSelection()
    {
        bool ready = First != null && Second != null;
        foreach (CheckBox box in Extra.Children)
        {
            bool required = Equals(box.Tag, First) || Equals(box.Tag, Second);
            if (required || box.ReadLocalValue(IsEnabledProperty) is false) box.IsChecked = required;
            box.IsEnabled = !required;
        }
        Create.IsEnabled = ready && Form.IsEnabled;
        Share.Visibility = ready && Codex.Items.Count > (First == Second ? 1 : 2) ? Visibility.Visible : Visibility.Collapsed;
        Locations.Text = !ready ? "Select a registered project by name." :
            First == Second ? First!.Root : $"Codex   {First!.Root}\nClaude   {Second!.Root}";
        Placeholder.Text = ready ? $"Optional · defaults to {DefaultName}" : "Optional · same name in both apps";
        Placeholder.Visibility = ChatName.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        Summary.Text = ready ? "Shared access   " + string.Join("  ·  ", Selected.Select(row => row.Id)) : "";
    }
}
