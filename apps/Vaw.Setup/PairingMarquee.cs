using System.Collections.Specialized;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Vaw.Setup;

// Keep ordinary row clicks and the keyboard under ListBox control. Only take
// over its mouse capture after an actual drag, or when starting in empty space.
internal sealed class PairingMarquee
{
    private readonly ListBox list;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(35) };
    private ScrollContentPresenter? viewport;
    private ScrollViewer? scroll;
    private AdornerLayer? layer;
    private Outline? outline;
    private Point press, origin, pointer;
    private bool toggle, blank, capturing;
    private HashSet<object> previous = [];

    internal bool IsSelecting => viewport != null;
    internal bool IsDragging { get; private set; }
    internal event EventHandler? Completed;

    internal PairingMarquee(ListBox pairs)
    {
        list = pairs;
        list.PreviewMouseLeftButtonDown += Press;
        list.PreviewMouseMove += Move;
        list.PreviewMouseLeftButtonUp += Release;
        list.LostMouseCapture += (_, _) =>
        {
            if (!capturing && Mouse.Captured != list && Mouse.Captured != viewport) Finish();
        };
        list.PreviewKeyDown += (_, e) =>
        {
            if (e.Key != Key.Escape || !IsDragging) return;
            e.Handled = true;
            Apply(previous);
            Finish();
        };
        list.Unloaded += (_, _) => Finish(false);
        list.IsEnabledChanged += (_, _) => { if (!list.IsEnabled) Finish(false); };
        ((INotifyCollectionChanged)list.Items).CollectionChanged += (_, _) => Finish(false);
        timer.Tick += (_, _) => Scroll();
    }

    private static ScrollContentPresenter? Viewport(DependencyObject element)
    {
        if (element is ScrollContentPresenter presenter) return presenter;
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(element); i++)
            if (Viewport(VisualTreeHelper.GetChild(element, i)) is { } child) return child;
        return null;
    }

    private void Press(object sender, MouseButtonEventArgs e)
    {
        if (e.Handled || e.ClickCount != 1 || list.SelectionMode != SelectionMode.Extended ||
            (Keyboard.Modifiers & ~ModifierKeys.Control) != 0 || list.Items.Count == 0 ||
            Viewport(list) is not { TemplatedParent: ScrollViewer viewer } area) return;
        var point = e.GetPosition(area);
        // This excludes the border, scroll bars, thumb and their repeat buttons.
        if (!new Rect(area.RenderSize).Contains(point)) return;
        Arm(area, viewer, point, Keyboard.Modifiers.HasFlag(ModifierKeys.Control),
            e.OriginalSource is not DependencyObject source || ItemsControl.ContainerFromElement(list, source) is not ListBoxItem);
        if (!blank) return;
        e.Handled = true;
        list.Focus();
        if (!CaptureViewport()) Finish(false);
    }

    private void Arm(ScrollContentPresenter area, ScrollViewer viewer, Point point, bool control, bool empty)
    {
        viewport = area;
        scroll = viewer;
        press = point;
        origin = new(point.X, point.Y + viewer.VerticalOffset);
        previous = list.SelectedItems.Cast<object>().ToHashSet();
        toggle = control;
        blank = empty;
    }

    private bool CaptureViewport()
    {
        capturing = true;
        try { return viewport != null && Mouse.Capture(viewport, CaptureMode.Element); }
        finally { capturing = false; }
    }

    private void Move(object sender, MouseEventArgs e)
    {
        if (viewport == null || scroll == null) return;
        if (e.LeftButton != MouseButtonState.Pressed) { Finish(); return; }
        var point = e.GetPosition(viewport);
        if (!IsDragging)
        {
            if (Math.Abs(point.X - press.X) < SystemParameters.MinimumHorizontalDragDistance &&
                Math.Abs(point.Y - press.Y) < SystemParameters.MinimumVerticalDragDistance) return;
            if (!CaptureViewport()) { Finish(); return; }
        }
        e.Handled = true;
        Drag(point);
    }

    private void Drag(Point point)
    {
        if (viewport == null || scroll == null) return;
        pointer = point;
        if (!IsDragging)
        {
            IsDragging = true;
            layer = AdornerLayer.GetAdornerLayer(viewport);
            layer?.Add(outline = new Outline(viewport) { IsHitTestVisible = false, ClipToBounds = true });
            scroll.ScrollChanged += Scrolled;
        }
        Update();
    }

    private void Scrolled(object sender, ScrollChangedEventArgs e)
    {
        if (e.VerticalChange != 0) Update();
    }

    // Coordinates in the content stay stable as the viewport moves. This
    // also includes rows that scrolled out of sight during the gesture.
    private void Update()
    {
        if (viewport == null || scroll == null || !IsDragging) return;
        double height = viewport.ActualHeight;
        double offset = scroll.VerticalOffset;
        var end = new Point(Math.Clamp(pointer.X, 0, viewport.ActualWidth), Math.Clamp(pointer.Y, 0, height));
        outline?.Show(new Rect(new Point(origin.X, Math.Clamp(origin.Y - offset, 0, height)), end));
        var band = new Rect(origin, new Point(end.X, end.Y + offset));
        var desired = toggle ? new HashSet<object>(previous) : [];
        for (int i = 0; i < list.Items.Count; i++)
        {
            if (list.ItemContainerGenerator.ContainerFromIndex(i) is not ListBoxItem { IsEnabled: true } row) continue;
            var bounds = new Rect(row.TranslatePoint(new Point(), viewport), row.RenderSize);
            bounds.Offset(0, offset);
            if (band.IntersectsWith(bounds) && !desired.Add(list.Items[i])) desired.Remove(list.Items[i]);
        }
        timer.IsEnabled = Step(pointer.Y, height, offset, scroll.ScrollableHeight) != 0;
        Apply(desired);
    }

    private void Apply(HashSet<object> desired)
    {
        var selected = list.SelectedItems.Cast<object>().ToArray();
        foreach (var item in selected.Except(desired)) list.SelectedItems.Remove(item);
        foreach (var item in desired.Except(selected)) list.SelectedItems.Add(item);
    }

    private static double Step(double y, double height, double offset, double maximum)
    {
        double edge = Math.Min(18, height / 4);
        double distance = y < edge ? y - edge : Math.Max(0, y - height + edge);
        double delta = Math.Sign(distance) * Math.Min(30, Math.Ceiling(Math.Abs(distance) / 2));
        return Math.Clamp(offset + delta, 0, maximum) - offset;
    }

    private void Scroll()
    {
        if (viewport == null || scroll == null || !IsDragging) return;
        double offset = scroll.VerticalOffset;
        double delta = Step(pointer.Y, viewport.ActualHeight, offset, scroll.ScrollableHeight);
        if (delta == 0) timer.Stop();
        else scroll.ScrollToVerticalOffset(offset + delta);
    }

    private void Release(object sender, MouseButtonEventArgs e)
    {
        if (viewport == null) return;
        if (IsDragging || blank) e.Handled = true;
        if (blank && !IsDragging && !toggle) list.UnselectAll();
        Finish();
    }

    private void Finish(bool notify = true)
    {
        if (viewport == null) return;
        var area = viewport;
        viewport = null;
        timer.Stop();
        if (outline != null) layer?.Remove(outline);
        if (scroll != null) scroll.ScrollChanged -= Scrolled;
        layer = null;
        outline = null;
        scroll = null;
        IsDragging = false;
        previous.Clear();
        if (area.IsMouseCaptured) area.ReleaseMouseCapture();
        if (notify) Completed?.Invoke(this, EventArgs.Empty);
    }

    private sealed class Outline(FrameworkElement area) : Adorner(area)
    {
        private Rect box;
        private readonly Pen border = new(area.TryFindResource("Accent") as Brush ?? Brushes.Plum, 1);
        private readonly Brush fill = new SolidColorBrush(Color.FromArgb(45, 213, 174, 255));

        internal void Show(Rect value)
        {
            box = value;
            InvalidateVisual();
        }

        protected override void OnRender(DrawingContext context) => context.DrawRectangle(fill, border, box);
    }
}
