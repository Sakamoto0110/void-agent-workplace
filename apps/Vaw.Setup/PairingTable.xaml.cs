using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace Vaw.Setup;

internal partial class PairingTable : UserControl
{
    internal event Action? SortChanged;
    internal string? SortColumn { get; private set; }
    internal bool Descending { get; private set; }

    public PairingTable()
    {
        InitializeComponent();
        // Align the ID column with the viewport when a scrollbar appears.
        Rows.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, e) =>
        {
            if (e.ViewportWidth > 0) Columns.Width = e.ViewportWidth;
        }));
        foreach (var button in new[] { Status, Projects, ID })
        {
            AutomationProperties.SetName(button, button.Name);
            button.ToolTip = $"Sort by {button.Name}";
            button.Click += (_, _) =>
            {
                Descending = SortColumn == button.Name && !Descending;
                SortColumn = button.Name;
                foreach (var column in new[] { Status, Projects, ID })
                {
                    bool active = button == column;
                    column.Tag = active ? "sorted" : null;
                    column.Content = active ? column.Name + (Descending ? "  ↓" : "  ↑") : column.Name;
                    AutomationProperties.SetItemStatus(column, !active ? "Unsorted" : Descending ? "Descending" : "Ascending");
                }
                SortChanged?.Invoke();
            };
        }
    }
}
