using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

namespace Vaw.Setup;

public partial class ListHeightGrip : Thumb
{
    private ListBox[] lists = [];
    private double minimum;
    private double maximum;
    private double preferred = double.NaN;
    private double automaticLimit;

    public ListHeightGrip()
    {
        InitializeComponent();
        DragDelta += (_, e) => Resize(lists[0].ActualHeight + e.VerticalChange);
        MouseDoubleClick += (_, e) => { Fit(); e.Handled = true; };
    }

    internal void Attach(double minimumHeight, double initialLimit, params ListBox[] targets)
    {
        lists = targets;
        minimum = minimumHeight;
        automaticLimit = initialLimit;
        foreach (var list in lists)
        {
            // Keep the selected checkout visible when the form first appears or shrinks.
            // Avoid moving the list during periodic updates to a row's status.
            list.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler(Reveal));
            list.SelectionChanged += (_, _) =>
            {
                if (list.SelectionMode == SelectionMode.Single && list.SelectedItem is { } selected) list.ScrollIntoView(selected);
            };
        }
        SetLimit(initialLimit);
    }

    private static void Reveal(object sender, ScrollChangedEventArgs args)
    {
        var list = (ListBox)sender;
        int index = list.SelectedIndex;
        if (index < 0 || args.ViewportHeightChange == 0 ||
            args.OriginalSource is not ScrollViewer { CanContentScroll: true } viewer ||
            viewer.ExtentHeight != list.Items.Count) return;
        if (index < viewer.VerticalOffset || index >= viewer.VerticalOffset + viewer.ViewportHeight)
            viewer.ScrollToVerticalOffset(index);
    }

    internal void SetLimit(double available)
    {
        maximum = Math.Max(minimum, Math.Floor(available));
        // A temporary viewport constraint must not discard the user's preferred height.
        foreach (var list in lists)
        {
            list.MinHeight = minimum;
            list.MaxHeight = double.IsNaN(preferred) ? Math.Min(automaticLimit, maximum) : maximum;
            list.Height = preferred;
        }
    }

    private void Resize(double value)
    {
        preferred = Math.Clamp(value, minimum, maximum);
        SetLimit(maximum);
    }

    private void Fit()
    {
        preferred = double.NaN;
        automaticLimit = double.PositiveInfinity;
        SetLimit(maximum);
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        double step = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? 1 : 12;
        switch (e.Key)
        {
            case Key.Up: Resize(lists[0].ActualHeight - step); break;
            case Key.Down: Resize(lists[0].ActualHeight + step); break;
            case Key.Home: Resize(minimum); break;
            case Key.End: Resize(maximum); break;
            case Key.Enter: case Key.Space: Fit(); break;
            default: base.OnKeyDown(e); return;
        }
        e.Handled = true;
    }
}
