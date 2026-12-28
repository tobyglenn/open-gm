using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace OpenGM;

enum Kind { Plain, Primary, Danger }

/// Puts its children in one line, across or down, with the same gap between them. Children marked with Grow share the spare width.
sealed class Box : Panel
{
    public bool Across;
    public double Gap = 8;
    public static readonly DependencyProperty GrowProperty = DependencyProperty.RegisterAttached("Grow", typeof(double), typeof(Box), new PropertyMetadata(0.0));

    private List<UIElement> Shown => Children.Cast<UIElement>().Where(c => c.Visibility != Visibility.Collapsed).ToList();
    private static double Grow(UIElement e) => (double)e.GetValue(GrowProperty);

    /// What each growing child gets. One that reaches its largest width leaves the rest to the others.
    private static Dictionary<UIElement, double> Share(List<UIElement> growing, double room)
    {
        var got = new Dictionary<UIElement, double>(); var left = growing.ToList();
        while (left.Count > 0)
        {
            var each = Math.Max(0, room) / left.Sum(Grow);
            var full = left.Where(e => e is FrameworkElement f && f.MaxWidth < each * Grow(e)).ToList();
            if (full.Count == 0) { foreach (var e in left) got[e] = each * Grow(e); break; }
            foreach (var e in full) { got[e] = ((FrameworkElement)e).MaxWidth; room -= got[e]; left.Remove(e); }
        }
        return got;
    }

    protected override Size MeasureOverride(Size room)
    {
        var all = Shown; double w = 0, h = 0, gaps = Gap * Math.Max(0, all.Count - 1);
        if (!Across)
        {
            foreach (var c in all) { c.Measure(new Size(room.Width, double.PositiveInfinity)); w = Math.Max(w, c.DesiredSize.Width); h += c.DesiredSize.Height; }
            return new Size(w, h + gaps);
        }
        w = gaps;
        var growing = all.Where(c => Grow(c) > 0).ToList();
        foreach (var c in all.Except(growing)) { c.Measure(new Size(Math.Max(0, room.Width - w), room.Height)); w += c.DesiredSize.Width; h = Math.Max(h, c.DesiredSize.Height); }
        var share = double.IsInfinity(room.Width) ? null : Share(growing, room.Width - w);
        foreach (var c in growing) { c.Measure(new Size(share?[c] ?? double.PositiveInfinity, room.Height)); if (share == null) w += c.DesiredSize.Width; h = Math.Max(h, c.DesiredSize.Height); }
        return new Size(growing.Count > 0 && share != null ? room.Width : w, h);
    }

    protected override Size ArrangeOverride(Size size)
    {
        var all = Shown; double at = 0;
        if (!Across) { foreach (var c in all) { c.Arrange(new Rect(0, at, size.Width, c.DesiredSize.Height)); at += c.DesiredSize.Height + Gap; } return size; }
        var growing = all.Where(c => Grow(c) > 0).ToList();
        var share = Share(growing, size.Width - Gap * Math.Max(0, all.Count - 1) - all.Except(growing).Sum(c => c.DesiredSize.Width));
        foreach (var c in all) { var w = share.TryGetValue(c, out var s) ? s : c.DesiredSize.Width; c.Arrange(new Rect(at, 0, w, size.Height)); at += w + Gap; }
        return size;
    }
}

/// Equal columns: a fixed number, or as many as fit.
/// Two cards next to each other, one of them at a set width. They go under each other when the page is too narrow.
sealed class Beside : Panel
{
    public double Side = 300, Least = 860, Gap = 16;
    public int Fixed = 1;
    private bool Under(double w) => w < Least;
    private double Room(int i, double w) => Under(w) ? w : i == Fixed ? Side : w - Side - Gap;

    protected override Size MeasureOverride(Size room)
    {
        double h = 0; var i = 0;
        foreach (UIElement c in Children) { c.Measure(new Size(Room(i++, room.Width), double.PositiveInfinity)); h = Under(room.Width) ? h + c.DesiredSize.Height + (i > 1 ? Gap : 0) : Math.Max(h, c.DesiredSize.Height); }
        return new Size(room.Width, h);
    }
    protected override Size ArrangeOverride(Size size)
    {
        double x = 0, y = 0; var i = 0;
        foreach (UIElement c in Children) { var w = Room(i++, size.Width); c.Arrange(new Rect(x, y, w, c.DesiredSize.Height)); if (Under(size.Width)) y += c.DesiredSize.Height + Gap; else x += w + Gap; }
        return size;
    }
}

sealed class Tiles : Panel
{
    public int Columns;
    public double Least = 300, Gap = 16;
    private int Count(double w) => Columns > 0 ? Columns : double.IsInfinity(w) ? Math.Max(1, Children.Count) : Math.Max(1, (int)((w + Gap) / (Least + Gap)));

    protected override Size MeasureOverride(Size room)
    {
        int n = Count(room.Width); double w = double.IsInfinity(room.Width) ? Least : Math.Max(0, (room.Width - Gap * (n - 1)) / n), h = 0;
        for (var i = 0; i < Children.Count; i += n)
        {
            double row = 0;
            foreach (UIElement c in Children.Cast<UIElement>().Skip(i).Take(n)) { c.Measure(new Size(w, double.PositiveInfinity)); row = Math.Max(row, c.DesiredSize.Height); }
            h += row + (i > 0 ? Gap : 0);
        }
        return new Size(w * n + Gap * (n - 1), h);
    }
    protected override Size ArrangeOverride(Size size)
    {
        int n = Count(size.Width); double w = Math.Max(0, (size.Width - Gap * (n - 1)) / n), y = 0;
        for (var i = 0; i < Children.Count; i += n)
        {
            var row = Children.Cast<UIElement>().Skip(i).Take(n).ToList(); var h = row.Max(c => c.DesiredSize.Height);
            for (var k = 0; k < row.Count; k++) row[k].Arrange(new Rect(k * (w + Gap), y, w, h));
            y += h + Gap;
        }
        return size;
    }
}

/// The pieces every page is made of.
static class Ui
{
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    /// Bahnschrift is the lettering of road signs and engraved plates. For titles and numbers only.
    public static readonly FontFamily Plate = new("Bahnschrift, Segoe UI Variable Display, Segoe UI");
    public const string Up = "\uE70E", Down = "\uE70D", Left = "\uE76B", Right = "\uE76C", More = "\uE712", Star = "\uE734", StarOn = "\uE735", Cross = "\uE711", Tick = "\uE73E", Warn = "\uE7BA", Swap = "\uE8AB", Ring = "\uEA3A", Grip = "\uE76F", Gear = "\uE713", Globe = "\uE774";

    public static string Many(int n, string thing) => $"{n:N0} {thing}{(n == 1 ? "" : "s")}";

    /// Takes an element out of where it was, so it can go into a new page with its text and scroll position.
    public static T Free<T>(T e) where T : UIElement
    {
        switch ((e as FrameworkElement)?.Parent)
        {
            case Panel p: p.Children.Remove(e); break;
            case Decorator d: d.Child = null; break;
            case ContentControl c: c.Content = null; break;
        }
        return e;
    }

    public static Box Col(double gap, params IEnumerable<UIElement?> kids) => Fill(new Box { Gap = gap }, kids);
    public static Box Row(double gap, params IEnumerable<UIElement?> kids) => Fill(new Box { Gap = gap, Across = true }, kids);
    public static Tiles Tile(double least, double gap, params IEnumerable<UIElement?> kids) => Fill(new Tiles { Least = least, Gap = gap }, kids);
    public static Tiles Cols(int n, double gap, params IEnumerable<UIElement?> kids) => Fill(new Tiles { Columns = n, Gap = gap }, kids);
    private static T Fill<T>(T p, IEnumerable<UIElement?> kids) where T : Panel { foreach (var k in kids) if (k != null) p.Children.Add(Free(k)); return p; }

    public static T Grow<T>(this T e, double n = 1) where T : UIElement { e.SetValue(Box.GrowProperty, n); return e; }
    public static T Wide<T>(this T e, double w) where T : FrameworkElement { e.Width = w; return e; }
    public static T Most<T>(this T e, double w) where T : FrameworkElement { e.MaxWidth = w; return e; }
    public static T Mid<T>(this T e) where T : FrameworkElement { e.VerticalAlignment = VerticalAlignment.Center; return e; }
    public static T Top<T>(this T e) where T : FrameworkElement { e.VerticalAlignment = VerticalAlignment.Top; return e; }
    public static T Start<T>(this T e) where T : FrameworkElement { e.HorizontalAlignment = HorizontalAlignment.Left; return e; }
    public static T Name<T>(this T e, string name) where T : DependencyObject { AutomationProperties.SetName(e, name); return e; }
    public static T Tip<T>(this T e, string tip) where T : FrameworkElement { e.ToolTip = tip; return e; }
    public static FrameworkElement Space() => new Border().Grow();

    public static TextBlock Text(string s, double size = 13, string color = "Text", FontWeight? weight = null, bool wrap = true) => new()
    {
        Text = s, FontSize = size, Foreground = Theme.Get(color), FontWeight = weight ?? FontWeights.Normal, TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap, TextTrimming = wrap ? TextTrimming.None : TextTrimming.CharacterEllipsis, LineHeight = wrap ? size * 1.4 : double.NaN,
    };
    public static TextBlock Strong(string s, double size = 13, bool wrap = true) => Text(s, size, weight: FontWeights.SemiBold, wrap: wrap);
    public static TextBlock Dim(string s, double size = 13, bool wrap = true) => Text(s, size, "Muted", wrap: wrap);
    public static TextBlock Heading(string s, double size = 15) => new() { Text = s, FontFamily = Plate, FontSize = size, FontWeight = FontWeights.SemiBold, Foreground = Theme.Get("Text"), TextWrapping = TextWrapping.Wrap };
    public static TextBlock Number(string s, double size, string color = "Text") { var t = Heading(s, size); t.FontWeight = FontWeights.Bold; t.Foreground = Theme.Get(color); t.TextWrapping = TextWrapping.NoWrap; return t; }
    public static TextBlock Icon(string glyph, double size = 11, string color = "Muted") => new() { Text = glyph, FontFamily = Icons, FontSize = size, Foreground = Theme.Get(color), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };

    public static Border Card(string? title, string? sub, params IEnumerable<UIElement?> kids) => new()
    {
        Background = Theme.Get("Card"), BorderBrush = Theme.Faint("Border", 0.7), BorderThickness = new(1), CornerRadius = new(12), Padding = new(18),
        Child = Col(13, [title == null ? null : sub == null ? Heading(title) : Col(3, Heading(title), Dim(sub)), .. kids]),
    };
    public static Border Panel(UIElement inside, double pad = 10, string color = "Alt", double opacity = 0.55, double round = 8) => new() { Background = Theme.Faint(color, opacity), CornerRadius = new(round), Padding = new(pad), Child = Free(inside) };
    public static Border Rule() => new() { Height = 1, Background = Theme.Faint("Border", 0.7), SnapsToDevicePixels = true };

    public static Button Btn(string text, Action act, Kind kind = Kind.Plain, bool small = false, bool on = true)
    {
        var b = Bare(new TextBlock { Text = text, FontSize = small ? 12 : 13, FontWeight = kind == Kind.Plain ? FontWeights.Medium : FontWeights.SemiBold, Foreground = Theme.Get(kind == Kind.Plain ? "Text" : "Ink"), TextTrimming = TextTrimming.CharacterEllipsis }, act).Name(text);
        b.Background = Theme.Get(kind == Kind.Primary ? "Accent" : kind == Kind.Danger ? "Red" : "Alt"); b.Padding = new(small ? 9 : 13, 0, small ? 9 : 13, 1); b.MinHeight = small ? 25 : 31; b.IsEnabled = on;
        return b.Start().Mid();
    }
    public static Button Bare(UIElement content, Action act)
    {
        var b = new Button { Style = (Style)Application.Current.Resources["Btn"], Background = Brushes.Transparent, Content = Free(content), Cursor = Cursors.Hand };
        b.Click += (_, _) => act();
        return b;
    }
    public static Button IconBtn(string glyph, string name, Action act, bool on = true, string color = "Text", bool plain = false)
    {
        var b = Bare(Icon(glyph, plain ? 13 : 11, color), act).Name(name).Tip(name);
        if (!plain) b.Background = Theme.Get("Alt");
        b.MinWidth = b.MinHeight = plain ? 26 : 31; b.IsEnabled = on;
        return b.Mid();
    }

    /// A button that opens a list of actions. An action without a name is a dividing line.
    public static Button Menu(string text, IEnumerable<(string Name, Action Act, bool On)> items, Kind kind = Kind.Plain, bool small = false) => WithMenu(Btn(text, () => { }, kind, small), items);
    public static Button WithMenu(Button b, IEnumerable<(string Name, Action Act, bool On)> items)
    {
        b.Click += (_, _) => { b.ContextMenu = MenuOf(items); b.ContextMenu.PlacementTarget = b; b.ContextMenu.Placement = PlacementMode.Bottom; b.ContextMenu.VerticalOffset = 4; b.ContextMenu.IsOpen = true; };
        return b;
    }
    public static ContextMenu MenuOf(IEnumerable<(string Name, Action Act, bool On)> items)
    {
        var m = new ContextMenu();
        foreach (var (name, act, on) in items)
        {
            if (name.Length == 0) { m.Items.Add(new Separator { Background = Theme.Get("Border"), Margin = new(6, 3, 6, 3) }); continue; }
            var i = new MenuItem { Header = name.Replace("_", "__"), IsEnabled = on }; i.Click += (_, _) => act(); m.Items.Add(i);
        }
        return m;
    }

    public static ComboBox Choice<T>(string label, IEnumerable<(T Value, string Name)> options, T picked, Action<T> change)
    {
        var all = options.ToList(); var c = new ComboBox().Name(label);
        foreach (var (_, name) in all) c.Items.Add(new ComboBoxItem { Content = name });
        c.SelectedIndex = all.FindIndex(o => EqualityComparer<T>.Default.Equals(o.Value, picked));
        c.SelectionChanged += (_, _) => { if (c.SelectedIndex >= 0) change(all[c.SelectedIndex].Value); };
        return c.Start().Mid();
    }

    public static Border Segment<T>(IEnumerable<(T Value, string Name)> options, T picked, Action<T> change) => new()
    {
        Background = Theme.Get("Alt"), CornerRadius = new(8), Padding = new(2),
        Child = Row(2, options.Select(o =>
        {
            var on = EqualityComparer<T>.Default.Equals(o.Value, picked);
            var b = Btn(o.Name, () => change(o.Value), on ? Kind.Primary : Kind.Plain); b.HorizontalAlignment = HorizontalAlignment.Stretch; b.MinHeight = 27; b.Padding = new(8, 0, 8, 1);
            if (!on) b.Background = Brushes.Transparent; else AutomationProperties.SetItemStatus(b, "Selected");
            return b.Grow();
        })),
    };

    /// Choices where any number can be on.
    public static Box Chips<T>(string label, IEnumerable<(T Value, string Name)> options, HashSet<T> picked, int columns, Action changed) => Col(6, Dim(label, 12), Cols(columns, 6, options.Select(o =>
    {
        var on = picked.Contains(o.Value);
        var b = Btn(o.Name, () => { if (!picked.Remove(o.Value)) picked.Add(o.Value); changed(); }, on ? Kind.Primary : Kind.Plain).Name($"{label}: {o.Name}"); b.HorizontalAlignment = HorizontalAlignment.Stretch; b.Padding = new(4, 0, 4, 1);
        AutomationProperties.SetItemStatus(b, on ? "Selected" : "");
        return b;
    })));

    public static CheckBox Switch(string label, bool on, Action<bool> change)
    {
        var c = new CheckBox { Style = (Style)Application.Current.Resources["Switch"], IsChecked = on, Content = label, FontSize = 13 }.Name(label);
        c.Checked += (_, _) => change(true); c.Unchecked += (_, _) => change(false);
        return c;
    }

    public static Box Labeled(string label, FrameworkElement field) { AutomationProperties.SetName(field, label); return Col(5, Dim(label, 12, false), field); }

    /// One entry in a list, with its actions on the right.
    public static Border Entry(string title, string detail, string more, params IEnumerable<UIElement?> actions) =>
        Panel(Row(12, Col(3, Strong(title), detail.Length > 0 ? Dim(detail, 12) : null, more.Length > 0 ? Text(more) : null).Grow(), Row(6, actions).Top()), 12);

    public static Button SignIn() => Btn("Sign in to Speediance", () => Hub.OpenWeb("/settings"), Kind.Primary).Tip("Opens the sign-in page in your browser.");

    /// A plain table. The wide column takes the spare room and may wrap.
    /// Buttons one after another, onto the next line when a line is full.
    public static WrapPanel Wrap(double gap, IEnumerable<FrameworkElement> kids) { var w = new WrapPanel { Margin = new(0, 0, -gap, -gap) }; foreach (var k in kids) { k.Margin = new(0, 0, gap, gap); w.Children.Add(k); } return w; }

    public static Grid Table(string[] heads, IReadOnlyList<string[]> rows, int wide = -1)
    {
        var g = new Grid();
        for (var i = 0; i < heads.Length; i++) g.ColumnDefinitions.Add(new() { Width = wide == -1 || i == wide ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
        void Put(string s, int r, int c, bool head)
        {
            if (g.RowDefinitions.Count <= r) g.RowDefinitions.Add(new() { Height = GridLength.Auto });
            var t = head ? Dim(s, 12, false) : Text(s, 13, wrap: wide == -1 || c == wide); t.Margin = new(0, 3, 18, 4);
            Grid.SetRow(t, r); Grid.SetColumn(t, c); g.Children.Add(t);
        }
        for (var i = 0; i < heads.Length; i++) Put(heads[i], 0, i, true);
        g.RowDefinitions.Add(new() { Height = GridLength.Auto }); var line = Rule(); line.Margin = new(0, 2, 0, 4); Grid.SetRow(line, 1); Grid.SetColumnSpan(line, heads.Length); g.Children.Add(line);
        for (var r = 0; r < rows.Count; r++) for (var i = 0; i < rows[r].Length; i++) Put(rows[r][i], r + 2, i, false);
        return g;
    }

    /// Finished sets in one line, as "10 × 40, 8 × 42.5, L 12 in 20 s".
    public static string Sets(List<J> sets) => string.Join(", ", sets.Select(s =>
    {
        var side = s["side"].Text.Length == 0 ? "" : s["side"].Text + " "; int reps = s["reps"].Int; var sec = s["seconds"].Number;
        return side + (reps > 0 && sec > 0 ? $"{reps} in {s["seconds"].Short} s" : reps > 0 ? $"{reps} × {s["weight"].Short}" : $"{s["seconds"].Short} s");
    }));

    public static IEnumerable<T> Inside<T>(DependencyObject root) where T : DependencyObject
    {
        for (var i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var c = VisualTreeHelper.GetChild(root, i);
            if (c is T t) yield return t;
            foreach (var x in Inside<T>(c)) yield return x;
        }
    }
}
