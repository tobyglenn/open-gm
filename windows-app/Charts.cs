using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace OpenGM;

/// Something the app draws itself.
abstract class Drawn : FrameworkElement
{
    protected FormattedText Letters(string s, double size, Brush b, bool strong = false) =>
        new(s, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, strong ? FontWeights.SemiBold : FontWeights.Normal, FontStretches.Normal), size, b, VisualTreeHelper.GetDpi(this).PixelsPerDip);
    protected static Brush Ghost => Brushes.Transparent;
    /// Rounded only at the end that shows the value.
    protected static Geometry Bar(Rect r, double round, bool sideways)
    {
        round = Math.Min(round, Math.Min(r.Width, r.Height) / (sideways ? 2 : 2)); var g = new StreamGeometry(); using var c = g.Open(); var size = new Size(round, round);
        if (sideways)
        {
            c.BeginFigure(r.TopLeft, true, true); c.LineTo(new(r.Right - round, r.Top), false, false); c.ArcTo(new(r.Right, r.Top + round), size, 0, false, SweepDirection.Clockwise, false, false);
            c.LineTo(new(r.Right, r.Bottom - round), false, false); c.ArcTo(new(r.Right - round, r.Bottom), size, 0, false, SweepDirection.Clockwise, false, false); c.LineTo(r.BottomLeft, false, false);
        }
        else
        {
            c.BeginFigure(r.BottomLeft, true, true); c.LineTo(new(r.Left, r.Top + round), false, false); c.ArcTo(new(r.Left + round, r.Top), size, 0, false, SweepDirection.Clockwise, false, false);
            c.LineTo(new(r.Right - round, r.Top), false, false); c.ArcTo(new(r.Right, r.Top + round), size, 0, false, SweepDirection.Clockwise, false, false); c.LineTo(r.BottomRight, false, false);
        }
        return g;
    }
}

/// A row of weight plates that fills up to the load. The last loaded plate stands taller, like the pin in a stack.
sealed class LoadStack : Drawn
{
    private readonly double part; private readonly string color; private readonly int plates;
    public LoadStack(double part, string color, int plates = 44, double height = 40) { this.part = part; this.color = color; this.plates = plates; Height = height; }
    protected override void OnRender(DrawingContext d)
    {
        var loaded = Math.Min(plates, (int)Math.Round(part * plates, MidpointRounding.AwayFromZero)); double gap = plates > 20 ? 4 : 2, w = Math.Max(1, (ActualWidth - gap * (plates - 1)) / plates);
        for (var i = 0; i < plates; i++) { var h = i == loaded - 1 ? ActualHeight : ActualHeight * 0.7; d.DrawRoundedRectangle(Theme.Get(i < loaded ? color : "Alt"), null, new Rect(i * (w + gap), ActualHeight - h, w, h), 2, 2); }
    }
}

/// Values over time, as a line or as thin bars. Pointing at it shows the exact value.
sealed class Plot : Drawn
{
    private readonly List<(DateTime Day, double Value, string Tip)> points; private readonly bool bars, zero;
    private int near = -1;
    public Plot(IEnumerable<(DateTime Day, double Value, string Tip)> points, string name, double height, bool bars = false, bool zero = false)
    {
        this.points = points.ToList(); this.bars = bars; this.zero = zero || bars; Height = height; this.Name(name);
    }

    /// Three to five round numbers that cover the values.
    public static List<double> Steps(double low, double high)
    {
        if (high <= low) { high = low + Math.Max(1, Math.Abs(low) * 0.1); low -= low == 0 ? 0 : Math.Max(1, Math.Abs(low) * 0.1); }
        double raw = (high - low) / 4, size = Math.Pow(10, Math.Floor(Math.Log10(raw))), step = new[] { 1, 2, 2.5, 5, 10 }.First(m => m * size >= raw * 0.999) * size;
        var all = new List<double>(); for (var v = Math.Floor(low / step + 1e-9) * step; ; v += step) { all.Add(Math.Round(v, 6)); if (v >= high - step * 1e-6) break; }
        return all;
    }

    private (double Left, double Top, double Right, double Bottom, double Low, double High, DateTime First, double Days) Frame(double labels)
    {
        var s = Steps(zero ? 0 : points.Min(p => p.Value), points.Max(p => p.Value)); double pad = bars ? 4 : 0;
        return (labels, 22, ActualWidth - 6, ActualHeight - 22, s[0], s[^1], points[0].Day.AddDays(-pad), Math.Max(1, (points[^1].Day - points[0].Day).TotalDays + 2 * pad));
    }

    protected override void OnRender(DrawingContext d)
    {
        d.DrawRectangle(Ghost, null, new Rect(RenderSize));
        if (points.Count == 0 || ActualWidth < 60) return;
        Brush muted = Theme.Get("Muted"), accent = Theme.Get("Accent"); var steps = Steps(zero ? 0 : points.Min(p => p.Value), points.Max(p => p.Value));
        var labels = steps.Select(v => Letters(v.ToString("#,0.##"), 11, muted)).ToList(); var f = Frame(labels.Max(l => l.Width) + 10);
        double X(DateTime t) => points.Count == 1 ? (f.Left + f.Right) / 2 : f.Left + (t - f.First).TotalDays / f.Days * (f.Right - f.Left);
        double Y(double v) => f.Bottom - (v - f.Low) / (f.High - f.Low) * (f.Bottom - f.Top);
        var line = new Pen(Theme.Faint("Border", 0.6), 1);
        for (var i = 0; i < steps.Count; i++) { var y = Math.Round(Y(steps[i])) + 0.5; d.DrawLine(line, new(f.Left, y), new(f.Right, y)); d.DrawText(labels[i], new(f.Left - 8 - labels[i].Width, y - labels[i].Height / 2)); }

        var last = double.PositiveInfinity;   // dates from the newest back, as many as fit
        var every = bars && points.Count > 1 ? Math.Max(1, (int)Math.Ceiling(66 / Math.Max(1, X(points[1].Day) - X(points[0].Day)))) : 1;
        for (var i = points.Count - 1; i >= 0; i -= every)
        {
            var t = Letters(points[i].Day.ToString("MMM d"), 11, muted); var x = Math.Clamp(X(points[i].Day) - t.Width / 2, f.Left, Math.Max(f.Left, f.Right - t.Width));
            if (x + t.Width + (bars ? 8 : 26) > last) continue;
            d.DrawText(t, new(x, f.Bottom + 5)); last = x;
        }
        if (bars)
        {
            var w = Math.Clamp((f.Right - f.Left) / points.Count * 0.55, 3, 28);
            for (var i = 0; i < points.Count; i++) if (points[i].Value > 0) d.DrawGeometry(near < 0 || near == i ? accent : Theme.Faint("Accent", 0.45), null, Bar(new Rect(X(points[i].Day) - w / 2, Y(points[i].Value), w, f.Bottom - Y(points[i].Value)), 4, false));
        }
        else
        {
            var pen = new Pen(accent, 2) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round, LineJoin = PenLineJoin.Round }; var g = new StreamGeometry();
            using (var c = g.Open()) { c.BeginFigure(new(X(points[0].Day), Y(points[0].Value)), false, false); c.PolyLineTo(points.Skip(1).Select(p => new Point(X(p.Day), Y(p.Value))).ToList(), true, true); }
            d.DrawGeometry(null, pen, g);
            if (points.Count == 1) d.DrawEllipse(accent, null, new(X(points[0].Day), Y(points[0].Value)), 4, 4);
        }
        if (near < 0) return;
        var at = X(points[near].Day);
        if (!bars) { d.DrawLine(new Pen(Theme.Faint("Muted", 0.5), 1), new(at, f.Top), new(at, f.Bottom)); d.DrawEllipse(accent, new Pen(Theme.Get("Card"), 2), new(at, Y(points[near].Value)), 5, 5); }
        var tip = Letters(points[near].Tip, 12, Theme.Get("Text"), true); var box = new Rect(Math.Clamp(at - tip.Width / 2 - 7, 0, Math.Max(0, ActualWidth - tip.Width - 14)), 0, tip.Width + 14, tip.Height + 6);
        d.DrawRoundedRectangle(Theme.Get("Alt"), new Pen(Theme.Get("Border"), 1), box, 5, 5); d.DrawText(tip, new(box.X + 7, 3));
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (points.Count == 0) return;
        var labels = Steps(zero ? 0 : points.Min(p => p.Value), points.Max(p => p.Value)).Max(v => Letters(v.ToString("#,0.##"), 11, Brushes.Black).Width) + 10; var f = Frame(labels);
        var day = f.First.AddDays((e.GetPosition(this).X - f.Left) / Math.Max(1, f.Right - f.Left) * f.Days);
        Point(points.Count == 1 ? 0 : Enumerable.Range(0, points.Count).MinBy(i => Math.Abs((points[i].Day - day).TotalDays)));
    }
    protected override void OnMouseLeave(MouseEventArgs e) => Point(-1);
    public void Point(int i) { if (i != near) { near = i; InvalidateVisual(); } }
}

/// Names with thin bars, longest first.
sealed class RankedBars : Drawn
{
    private readonly List<(string Name, double Value)> rows;
    public RankedBars(IEnumerable<(string Name, double Value)> rows, string unit)
    {
        this.rows = rows.ToList(); Height = this.rows.Count * 25; this.Name(string.Join(", ", this.rows.Select(r => $"{r.Name} {r.Value:N0} {unit}")));
    }
    protected override void OnRender(DrawingContext d)
    {
        var most = Math.Max(1, rows.Count == 0 ? 1 : rows.Max(r => r.Value)); double left = 104, room = Math.Max(10, ActualWidth - left - 50);
        for (var i = 0; i < rows.Count; i++)
        {
            var y = i * 25.0; var name = Letters(rows[i].Name, 13, Theme.Get("Text")); name.MaxTextWidth = left - 8; name.MaxLineCount = 1; name.Trimming = TextTrimming.CharacterEllipsis; var n = Letters(rows[i].Value.ToString("N0"), 13, Theme.Get("Muted"));
            d.DrawText(name, new(0, y + 3)); d.DrawGeometry(Theme.Get("Accent"), null, Bar(new Rect(left, y + 7, Math.Max(3, room * rows[i].Value / most), 10), 4, true)); d.DrawText(n, new(ActualWidth - n.Width, y + 3));
        }
    }
}

/// A year of days, a column per week. The more minutes trained, the stronger the color.
sealed class HeatMap : Drawn
{
    private readonly Dictionary<string, J> days; private readonly DateTime first; private readonly string last; private readonly double most; private readonly Action<string?> point; private string? over;
    public HeatMap(J data, Action<string?> point)
    {
        days = data["days"].Dict; first = J.Date(data["start"].Text) ?? DateTime.Today.AddDays(-364); last = data["end"].Text; most = Math.Max(1, days.Count == 0 ? 1 : days.Values.Max(Minutes)); this.point = point;
        this.Name(Ui.Many(days.Count, "training day") + " in the last 12 months");
    }
    private static double Minutes(J d) => Math.Max(d["minutes"].Number, d["sessions"].Number);
    protected override Size MeasureOverride(Size room) { var w = double.IsInfinity(room.Width) ? 600 : room.Width; return new(w, w / 53 * 7 + 16); }
    protected override void OnRender(DrawingContext d)
    {
        d.DrawRectangle(Ghost, null, new Rect(RenderSize)); var step = ActualWidth / 53; string named = "";
        for (var w = 0; w < 53; w++) for (var k = 0; k < 7; k++)
        {
            var day = first.AddDays(w * 7 + k); var key = J.Iso(day);
            if (string.CompareOrdinal(key, last) > 0) continue;
            var x = days.TryGetValue(key, out var v) ? Minutes(v) / most : 0; var box = new Rect(w * step, 16 + k * step, Math.Max(1, step - 2), Math.Max(1, step - 2));
            d.DrawRoundedRectangle(x == 0 ? Theme.Get("Alt") : Theme.Faint("Accent", 0.19 + 0.65 * Math.Ceiling(x * 4) / 4), over == key ? new Pen(Theme.Get("Text"), 1.5) : null, box, 2, 2);
            var month = day.ToString("MMM");
            if (k != 0 || month == named) continue;
            if (w < 51 && !(named.Length == 0 && day.Day > 14)) d.DrawText(Letters(month, 10, Theme.Get("Muted")), new(box.X, 0));
            named = month;
        }
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        var p = e.GetPosition(this); var step = ActualWidth / 53; string? key = null;
        if (p.Y >= 16 && step > 0) { key = J.Iso(first.AddDays((int)(p.X / step) * 7 + Math.Min(6, (int)((p.Y - 16) / step)))); if (string.CompareOrdinal(key, last) > 0) key = null; }
        Point(key);
    }
    protected override void OnMouseLeave(MouseEventArgs e) => Point(null);
    private void Point(string? key) { if (key != over) { over = key; point(key); InvalidateVisual(); } }
    public string Say(string? key) => key == null ? $"{Ui.Many(days.Count, "training day")}. A stronger color means more minutes." : !days.TryGetValue(key, out var d) ? $"{J.DayOf(key)}: rest" : $"{J.DayOf(key)}: {Ui.Many(d["sessions"].Int, "session")}, {d["minutes"].Count} min";
}
