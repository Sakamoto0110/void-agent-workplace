using System.Windows;
using System.Windows.Media;

namespace Vaw.Setup;

internal sealed class TransportArrow(int from, int to, Brush color, bool observed, bool waiting) : FrameworkElement
{
    protected override void OnRender(DrawingContext drawing)
    {
        base.OnRender(drawing);
        double width = RenderSize.Width;
        if (width < 32) return;

        double height = RenderSize.Height / 2;
        double start = width * (from + 0.5) / 3;
        double end = width * (to + 0.5) / 3;
        double sign = Math.Sign(end - start);
        var rail = new Pen((Brush)FindResource("Line"), 1);
        drawing.DrawLine(rail, new Point(width / 6, height), new Point(width * 5 / 6, height));
        for (int lane = 0; lane < 3; lane++)
            drawing.DrawEllipse(rail.Brush, null, new Point(width * (lane + 0.5) / 3, height), 2.1, 2.1);

        var trace = new Pen(color, observed || waiting ? 2 : 1.15);
        if (!observed) trace.DashStyle = DashStyles.Dash;
        double point = end - sign * 4;
        drawing.DrawLine(trace, new Point(start, height), new Point(point, height));
        var arrow = new StreamGeometry();
        using (var geometry = arrow.Open())
        {
            geometry.BeginFigure(new Point(point, height), true, true);
            geometry.LineTo(new Point(point - sign * 6, height - 3.2), true, false);
            geometry.LineTo(new Point(point - sign * 6, height + 3.2), true, false);
        }
        drawing.DrawGeometry(color, null, arrow);
        drawing.DrawEllipse(color, null, new Point(start, height), 3.1, 3.1);
    }
}
