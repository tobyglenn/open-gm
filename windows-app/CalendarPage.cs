using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;

namespace OpenGM;

/// The training month: what is planned, what was done, and workouts to drag onto a day.
sealed class CalendarPage : Section
{
    private DateTime month = new(DateTime.Today.Year, DateTime.Today.Month, 1); private string picked = J.Iso(DateTime.Today); private readonly Dictionary<string, string> sets = [];
    private static string Today => J.Iso(DateTime.Today);
    private static bool Before(string a, string b) => string.CompareOrdinal(a, b) < 0;
    private string Path => "calendar?month=" + J.Iso(month)[..7];

    public override async Task Load()
    {
        await hub.Load("account");
        if (hub.Connected) await hub.Load(Path, "workouts"); else await hub.Load(Path);
        await LoadSets();
    }
    private async Task LoadSets()
    {
        foreach (var x in hub[Path]["days"][picked]["done"].List.Where(x => x["source"].Text == "speediance" && !sets.ContainsKey(x["id"].Text)))
            try { sets[x["id"].Text] = string.Join("\n", (await hub.Api("history/sessions/" + Hub.Esc(x["id"].Text)))["exercises"].List.Select(e => $"{e["name"].Text}: {Ui.Sets(e["sets"].List)}")); } catch (HubError) { continue; }
        Draw();
    }
    private void Pick(string day) { picked = day; Draw(); Run(LoadSets); }
    private void Turn(DateTime to) { month = to; picked = Today.StartsWith(J.Iso(to)[..7]) ? Today : J.Iso(to); Draw(); Run(Load); }

    // Changing the plan

    private void SelectDate(string day)
    {
        var date = J.Date(day) ?? throw new HubError("Choose a valid date.");
        picked = day;
        month = new(date.Year, date.Month, 1);
    }

    private static async Task Schedule(string code, string day, bool on = true, string? from = null)
    {
        var answer = await hub.Api("calendar", "POST", new { date = day, code, scheduled = on, from_date = from });
        if (!answer["saved"].Bool) throw new HubError("Speediance did not confirm the calendar change. Refresh before trying again.");
    }
    private void Add(string code, string day) => Run(async () => { await Schedule(code, day); SelectDate(day); hub.Say($"Added to {J.DayOf(day)}."); await Load(); });
    private void Move(string code, string from, string to) => Run(async () =>
    {
        var past = Before(from, Today);
        try { await Schedule(code, to, from: past ? null : from); }
        catch (HubError) { await Load(); throw; }
        SelectDate(to); hub.Say(past ? $"Added to {J.DayOf(to)}." : $"Moved to {J.DayOf(to)}."); await Load();
    });

    /// What was dragged: "new|code|" from the list, or "move|code|day" from another day.
    public bool Drop(string text, string day)
    {
        var p = text.Split('|'); if (p.Length != 3 || p[0] is not ("new" or "move") || p[1].Length == 0) return false;
        if (Before(day, Today)) { hub.Say("Pick today or a later day.", true); return false; }
        if (!hub.Connected || J.Date(day) == null) return false;
        if (p[0] == "new")
        {
            if (!hub["workouts"]["workouts"].List.Any(w => w["code"].Text == p[1])) return false;
            Add(p[1], day);
        }
        else if (p[2] != day)
        {
            var planned = hub[Path]["days"][p[2]]["planned"].List;
            if (!planned.Any(w => w["yours"].Bool && w["code"].Text == p[1] && w["status"].Text != "done")) return false;
            Move(p[1], p[2], day);
        }
        return true;
    }
    private static T Draggable<T>(T e, string what, Action? click = null) where T : FrameworkElement
    {
        Point? start = null; e.Cursor = Cursors.Hand;
        e.MouseLeftButtonDown += (_, m) => { start = m.GetPosition(null); if (click != null) m.Handled = true; };
        e.MouseLeftButtonUp += (_, m) =>
        {
            var pressed = start != null;
            start = null;
            if (pressed && click != null) { m.Handled = true; click(); }
        };
        e.MouseLeave += (_, _) => start = null;
        e.MouseMove += (_, m) => { if (start is { } s && m.LeftButton == MouseButtonState.Pressed && (m.GetPosition(null) - s).Length > 5) { start = null; DragDrop.DoDragDrop(e, what, DragDropEffects.Move | DragDropEffects.Copy); } };
        return e;
    }
    private static Border WorkoutRow(J w)
    {
        var name = w["name"].Text;
        var code = w["code"].Text;
        var row = new Border
        {
            Background = Theme.Get("Alt"), CornerRadius = new(7), Padding = new(10, 7, 10, 7), Focusable = true,
            Child = Ui.Row(8, Ui.Icon(Ui.Grip, 11), Ui.Text(name, weight: FontWeights.Medium, wrap: false).Grow(),
                Ui.Dim(w["minutes"].Count + " min", 12, false).Mid(), Ui.Icon(Ui.Right))
        };
        if (code.Length == 0) { row.IsEnabled = false; return row; }
        void Preview() => WorkoutPreview.Show(code, name);
        row.KeyDown += (_, e) => { if (e.Key is Key.Enter or Key.Space) { e.Handled = true; Preview(); } };
        return Draggable(row, $"new|{code}|", Preview).Name($"View exercises in {name}").Tip($"View exercises in {name}");
    }

    public static (string Icon, string Word, string Color) Mark(J p) => p["status"].Text switch
    {
        "done" => (Ui.Tick, "Done", "Green"), "different" => (Ui.Swap, "You did something else", "Amber"), "missed" => (Ui.Cross, "Missed", "Red"), _ => (Ui.Ring, p["yours"].Bool ? "Planned" : "Planned by a Speediance program", "Muted"),
    };

    public override FrameworkElement Build()
    {
        var data = hub[Path]; var all = data["days"].Dict; var list = hub["workouts"]["workouts"].List;
        var names = CultureInfo.CurrentCulture.DateTimeFormat.AbbreviatedDayNames; int first = Prefs.Now.WeekStart, lead = ((int)month.DayOfWeek - first + 7) % 7;
        var head = Ui.Row(8, Ui.Heading(month.ToString("MMMM yyyy"), 20).Mid(), Ui.Space(),
            Ui.Btn("Today", () => Turn(new(DateTime.Today.Year, DateTime.Today.Month, 1))), Ui.IconBtn(Ui.Left, "Previous month", () => Turn(month.AddMonths(-1))), Ui.IconBtn(Ui.Right, "Next month", () => Turn(month.AddMonths(1))));
        var grid = Ui.Cols(7, 4, [.. Enumerable.Range(0, 7).Select(i => Ui.Dim(names[(first + i) % 7], 12).With(t => t.Margin = new(7, 0, 0, 0))), .. Enumerable.Range(0, lead).Select(_ => new Border()),
            .. Enumerable.Range(1, DateTime.DaysInMonth(month.Year, month.Month)).Select(n => { var day = J.Iso(month.AddDays(n - 1)); return (UIElement)Cell(day, all.GetValueOrDefault(day)); })]);
        UIElement workouts = Ui.Card("Your workouts", list.Count == 0 ? null : "Click to see exercises or drag onto a day.", [
            hub.Loaded("account") && !hub.Connected ? Ui.Dim("Sign in to Speediance to plan your workouts.") : null,
            hub.Loaded("account") && !hub.Connected ? Ui.SignIn() : null,
            hub.Loaded("workouts") && list.Count == 0 ? Ui.Dim("No workouts yet.") : null,
            .. list.Select(WorkoutRow),
            Ui.Btn("Edit workouts", () => Open("workouts"))]);
        UIElement left = Ui.Card(null, null, head, grid, Ui.Row(12, Ui.Dim(Summary(all)).Mid().Grow(), Ui.Choice("First day of the week", [(1, "Starts Monday"), (0, "Starts Sunday")], first, v => { Prefs.Now.WeekStart = v; Prefs.Now.Save(); Draw(); })));
        var sides = new Beside { Side = 270 }; sides.Children.Add(left); sides.Children.Add(Ui.Col(16, Detail(all.GetValueOrDefault(picked), data["unit"].Text, list), workouts)); return Page(null, sides);
    }

    private Button Cell(string day, J d)
    {
        bool today = day == Today, chosen = day == picked; var plans = d["planned"].List.Where(p => p["status"].Text != "done");   // a plan that was done shows once, as done
        var rows = d["done"].List.Select(x => (Title: x["title"].Text, Icon: Ui.Tick, Word: "done", Color: "Green", Drag: (string?)null))
            .Concat(plans.Select(p => { var m = Mark(p); return (Title: p["title"].Text, Icon: m.Icon, Word: m.Word.ToLower(), Color: m.Color, Drag: p["yours"].Bool && p["code"].Exists ? $"move|{p["code"].Text}|{day}" : (string?)null); })).ToList();
        var number = new Border { MinWidth = 20, Height = 20, CornerRadius = new(5), Background = today ? Theme.Get("Accent") : null, HorizontalAlignment = HorizontalAlignment.Left, Child = Ui.Text(int.Parse(day[8..]).ToString(), 12, today ? "Ink" : "Muted", today ? FontWeights.Bold : FontWeights.Medium, false).With(t => { t.HorizontalAlignment = HorizontalAlignment.Center; t.VerticalAlignment = VerticalAlignment.Center; }) };
        var lines = rows.Take(rows.Count > 3 ? 2 : 3).Select(r =>
        {
            var line = new Border { Background = Theme.Get("Alt"), CornerRadius = new(4), Height = 19, Padding = new(4, 0, 2, 0), Child = Ui.Row(3, Ui.Icon(r.Icon, 8, r.Color), Ui.Text(r.Title, 11, wrap: false).Mid().Grow()) }.Tip(r.Title);
            return r.Drag == null ? line : Draggable(line, r.Drag, () => Pick(day));
        });
        var body = Ui.Col(3, [number, .. lines, rows.Count > 3 ? Ui.Dim($"{rows.Count - 2} more", 11, false) : null]); body.VerticalAlignment = VerticalAlignment.Top;
        var b = Ui.Bare(body, () => Pick(day)).Name(J.DayOf(day) + (rows.Count == 0 ? ", nothing" : string.Concat(rows.Select(r => $", {r.Title} {r.Word}")))); var calm = Theme.Faint("Detail", 0.6);
        b.Height = 98; b.Padding = new(4); b.HorizontalContentAlignment = HorizontalAlignment.Stretch; b.VerticalContentAlignment = VerticalAlignment.Top; b.Background = calm; b.BorderThickness = new(chosen ? 1.5 : 1); b.BorderBrush = chosen ? Theme.Get("Accent") : Theme.Faint("Border", 0.6);
        AutomationProperties.SetItemStatus(b, chosen ? "Selected" : ""); b.AllowDrop = true;
        b.DragEnter += (_, _) => b.Background = Theme.Faint("Accent", 0.22); b.DragLeave += (_, _) => b.Background = calm;
        b.Drop += (_, e) => { b.Background = calm; e.Handled = true; if (e.Data.GetData(DataFormats.StringFormat) is string s) Drop(s, day); };
        return b;
    }

    private Border Detail(J d, string unit, List<J> workouts)
    {
        var plans = d["planned"].List; var done = d["done"].List; var ahead = !Before(picked, Today); var day = J.Date(picked)!.Value;
        var parts = new List<UIElement?> { plans.Count + done.Count == 0 ? Ui.Dim(ahead ? "Nothing planned yet." : "Nothing planned or done.") : null };
        foreach (var p in plans)
        {
            var m = Mark(p); var code = p["code"].Text; var yours = p["yours"].Bool && code.Length > 0; var from = picked; UIElement? act = null;
            if (yours && ahead && p["status"].Text != "done")
                act = Ui.Row(6, Ui.Menu("Move to", Enumerable.Range(1, 7).Select(n => (day.AddDays(n).ToString("dddd, MMM d"), (Action)(() => Move(code, from, J.Iso(day.AddDays(n)))), true)), small: true),
                    Ui.Btn("Take off", () => hub.Ask($"Take {p["title"].Text} off {J.DayOf(from)}?", "Take it off", async () => { await Schedule(code, from, false); hub.Say("Taken off the calendar."); await Load(); }), small: true));
            else if (yours && p["status"].Text == "missed") act = Ui.Btn("Do it today", () => Add(code, Today), small: true);
            var title = p["title"].Text;
            var preview = yours || (code.Length > 0 && workouts.Any(w => w["code"].Text == code));
            parts.Add(Ui.Panel(Ui.Col(7, preview ? WorkoutPreview.Link(code, title, Ui.Strong(title)) : Ui.Strong(title),
                Ui.Row(6, Ui.Icon(m.Icon, 10, m.Color), Ui.Text(m.Word, 12, m.Color).Grow()), act)));
        }
        foreach (var x in done)
        {
            var facts = string.Join(", ", new[] { x["duration_min"].Number > 0 ? x["duration_min"].Count + " min" : "", x["volume"].Number > 0 ? $"{x["volume"].Count} {unit}" : "", x["calories"].Number > 0 ? x["calories"].Count + " kcal" : "" }.Where(s => s.Length > 0)); var text = sets.GetValueOrDefault(x["id"].Text) ?? "";
            parts.Add(Ui.Panel(Ui.Col(4, Ui.Row(6, Ui.Icon(Ui.Tick, 11, "Green"), Ui.Text(x["title"].Text, 13, "Green", FontWeights.SemiBold).Grow()), facts.Length > 0 ? Ui.Dim(facts, 12) : null, text.Length > 0 ? Ui.Text(text, 12) : null)));
        }
        if (ahead && workouts.Count > 0) parts.Add(Ui.Menu("Add a workout", workouts.Select(w => (w["name"].Text, (Action)(() => Add(w["code"].Text, picked)), true)), Kind.Primary));
        return Ui.Card(day.ToString("dddd, MMMM d"), null, parts);
    }

    public static string Summary(Dictionary<string, J> all)
    {
        var plans = all.Values.SelectMany(d => d["planned"].List).GroupBy(p => p["status"].Text).ToDictionary(g => g.Key, g => g.Count());
        return $"{all.Values.Sum(d => d["done"].List.Count)} completed this month." + string.Concat(new[] { ("done", "done as planned"), ("different", "swapped for something else"), ("missed", "missed"), ("planned", "still ahead") }.Where(x => plans.GetValueOrDefault(x.Item1) > 0).Select(x => $" {plans[x.Item1]} {x.Item2}."));
    }
}
