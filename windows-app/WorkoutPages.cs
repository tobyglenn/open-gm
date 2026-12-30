using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace OpenGM;

static class WorkoutPreview
{
    public static Button Link(string code, string name, UIElement label)
    {
        var tip = $"View exercises in {name}";
        var button = Ui.Bare(Ui.Row(8, label.Grow(), Ui.Icon(Ui.Right)), () => Show(code, name)).Name(tip).Tip(tip);
        button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        button.IsEnabled = code.Length > 0;
        return button;
    }

    public static void Show(string code, string name)
    {
        var dialog = new Window
        {
            Owner = Application.Current.MainWindow, Title = name, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Background = Theme.Get("Card"), Width = 500, Height = 520, MinWidth = 320, MinHeight = 250, ShowInTaskbar = false
        };
        var close = Ui.Btn("Done", dialog.Close);
        close.IsCancel = true;
        var header = Ui.Row(12, Ui.Heading(name, 18).Grow(), close);
        header.Margin = new(0, 0, 0, 14);
        DockPanel.SetDock(header, Dock.Top);
        var list = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        dialog.Content = new DockPanel { Margin = new(22), Children = { header, list } };

        async Task Load()
        {
            list.Content = Ui.Dim("Loading exercises…");
            try
            {
                var rows = WorkoutPreviewRow.Rows(await Hub.Shared.Api("workouts/" + Hub.Esc(code)));
                list.Content = Ui.Col(10, [
                    Ui.Dim(rows.Count == 0 ? "No exercises in this workout." : Ui.Many(rows.Count, "exercise")),
                    .. rows.Select((row, index) => Ui.Col(10, Ui.Rule(), Ui.Row(12,
                        Ui.Dim((index + 1).ToString()).Wide(24), Ui.Strong(row.Name).Grow(),
                        row.Sets > 0 ? Ui.Dim(Ui.Many(row.Sets, "set")) : null)))]);
            }
            catch (HubError e)
            {
                list.Content = Ui.Col(10, Ui.Text(e.Message), Ui.Btn("Try again", () => Hub.Shared.Run(Load)));
            }
        }
        dialog.Loaded += (_, _) => Hub.Shared.Run(Load);
        Hub.Shared.SessionChanged += dialog.Close;
        try { dialog.ShowDialog(); }
        finally { Hub.Shared.SessionChanged -= dialog.Close; }
    }
}

sealed class WorkoutsPage : Section
{
    private readonly Builder builder;
    public WorkoutsPage() => builder = new Builder(this);
    public static bool Unsaved => hub.Draft is { } d && d.Print != hub.Saved;
    public override bool Full => hub.Draft != null;

    public override async Task Load()
    {
        await hub.Load("account");
        if (hub.Draft != null) await builder.Load(); else if (hub.Connected) await hub.Load("workouts");
    }
    public void Close() { hub.Draft = null; Draw(); Run(Load); }
    private bool opening;
    private void Edit(Func<Task> start)
    {
        if (opening || hub.Draft != null) return;
        opening = true;
        Run(async () =>
        {
            try { await start(); Draw(); if (hub.Draft != null) await builder.Load(); }
            finally { opening = false; }
        });
    }

    public override FrameworkElement Build()
    {
        if (hub.Draft != null) return builder.Make();
        var list = hub["workouts"]["workouts"].List; var ready = hub.Connected;
        var head = Ui.Row(10, Ui.Heading("Workouts", 24).Mid(), list.Count > 0 ? Ui.Text($"{list.Count} of 50", color: list.Count >= 50 ? "Amber" : "Muted").Mid() : null, Ui.Space(),
            ready ? Ui.Menu("Import", [("From a file", PickFile, true), ("From the clipboard", () => Edit(() => WorkoutFiles.Import(Clipboard.ContainsText() ? Clipboard.GetText() : "")), true)]) : null,
            ready && list.Count > 0 ? Ui.Btn("Export all", () => hub.SaveAs("Open GM workouts.json", async () => { var all = new List<object>(); foreach (var w in list) all.Add(await WorkoutFiles.Export(w["code"].Text)); return WorkoutFiles.Bytes(all); })) : null,
            ready ? Ui.Btn("New workout", () => Edit(() => { WorkoutFiles.Start(new Draft()); return Task.CompletedTask; }), Kind.Primary) : null);
        return Page(null, head,
            hub.Loaded("account") && !ready ? Ui.Card(null, null, Ui.Dim("Sign in to Speediance to build workouts and save them to your account."), Ui.SignIn()) : null,
            ready && hub.Loaded("workouts") && list.Count == 0 ? Ui.Card(null, null, Ui.Dim("No workouts yet. Build one, or ask Coach to plan your week."), Ui.Btn("Ask Coach", () => Open("coach"))) : null,
            Ui.Tile(320, 16, list.Select(Card)));
    }

    private Border Card(J w)
    {
        string code = w["code"].Text, name = w["name"].Text;
        var heading = Ui.Col(3, Ui.Heading(name), Ui.Dim($"{Ui.Many(w["exercises"].Int, "exercise")}, about {w["minutes"].Count} min"));
        return Ui.Card(null, null, WorkoutPreview.Link(code, name, heading), Ui.Row(8,
            Ui.Btn("Edit", () => Edit(() => WorkoutFiles.Edit(code)), Kind.Primary).Name("Edit " + name), Ui.Btn("Plan it", () => Open("calendar")).Tip("Opens the calendar, where you can drag it onto a day."),
            Ui.Menu("More", [
                ("Keep a copy in the archive", () => Run(async () => { await hub.Api("workouts/archive/from-speediance", "POST", new { code }); hub.Say($"{name} is in the archive."); }), true),
                ("Export to a file", () => hub.SaveAs(name + ".json", async () => WorkoutFiles.Bytes(await WorkoutFiles.Export(code))), true),
                ("Share with the community", () => Open("community"), true), ("", () => { }, true),
                ("Delete", () => hub.Ask($"Delete {name} from your Speediance account? This cannot be undone.", "Delete", async () =>
                {
                    var receipt = await hub.Api($"workouts/{w["id"].Long}", "DELETE");
                    if (!receipt["deleted"].Bool) throw new HubError("Deletion was not confirmed. Refresh your workouts.");
                    hub.Say($"{name} deleted."); await Load();
                }), true)]).Name("More for " + name)));
    }

    private void PickFile()
    {
        var box = new Microsoft.Win32.OpenFileDialog { Filter = "Workout file|*.json" };
        if (box.ShowDialog() == true) Edit(async () =>
        {
            if (new FileInfo(box.FileName).Length > 8 * 1024 * 1024) throw new HubError("Choose a workout file of 8 MB or less.");
            await WorkoutFiles.Import(await File.ReadAllTextAsync(box.FileName));
        });
    }
}

/// The exercise library on the left, the workout on the right.
sealed class Builder(WorkoutsPage owner) : Section
{
    private const string Library = "library?limit=2000&hidden=1";
    private static readonly Dictionary<string, BitmapImage> pictures = [];
    private string show = "all", muscle = ""; private int limit = 60; private bool saving; private readonly Dictionary<WorkoutItem, J> past = [];

    public override Task Load() => hub.Load("account", Library, "exercises/mine");

    private static string Facts(Draft d)
    {
        var p = new List<string> { $"{d.Items.Count} of 50 exercises" };
        if (d.Seconds > 0) p.Add($"about {Math.Max(1, Math.Round(d.Seconds / 60))} min, {Math.Round(d.RestSeconds / 60)} of it rest");
        if (d.Volume > 0) p.Add($"{d.Volume:N0} {(hub.Lbs ? "lbs" : "kg")}");
        if (d.Calories >= 1) p.Add($"{d.Calories:N0} kcal");
        return string.Join(", ", p);
    }

    private void Close() { if (WorkoutsPage.Unsaved) hub.Ask("Close without saving your changes?", "Close without saving", () => { owner.Close(); return Task.CompletedTask; }); else owner.Close(); }

    private void Save()
    {
        if (hub.Draft is not { } d || saving || d.Items.Count == 0 || d.Items.Any(x => x.Unavailable) || !WorkoutsPage.Unsaved) return;
        saving = hub.SavingWorkout = true; Draw();
        Run(async () =>
        {
            try
            {
                string sent = d.Print; var isNew = d.Id == null; var r = await hub.Api(isNew ? "workouts" : $"workouts/{d.Id}", isNew ? "POST" : "PUT", d.Body);
                var typedMore = d.Print != sent; d.Id = WorkoutFiles.SavedId(r, d.Id);   // keeps anything typed while it was saving
                hub.Say($"{r["name"].Text} saved to Speediance.");
                if (typedMore) hub.Saved = sent; else hub.Draft = null;
                await hub.Load("workouts");
            }
            finally { saving = hub.SavingWorkout = false; }
        });
    }

    public override FrameworkElement Build()
    {
        var d = hub.Draft!; var name = new TextBox { Text = d.Name, FontSize = 15, FontWeight = FontWeights.SemiBold, Tag = "Workout name" }.Name("Workout name"); name.TextChanged += (_, _) => { d.Name = name.Text; Wake(); };
        var facts = Ui.Dim("").Tip("Time and calories are estimates."); Live(() => facts.Text = Facts(d));
        var top = Ui.Row(12, name.Wide(280), facts.Mid().Grow(), Ui.Btn("Close", Close, on: !saving), Btn(saving ? "Saving" : "Save to Speediance", Save, () => !saving && d.Items.Count > 0 && !d.Items.Any(x => x.Unavailable) && WorkoutsPage.Unsaved)); top.Margin = new(20, 12, 20, 12);
        var bars = new Border(); Live(() => bars.Child = new RankedBars(d.Muscles, "sets"));
        var cards = Ui.Col(14, [
            d.Items.Any(x => x.Unavailable) ? Ui.Card("Unavailable exercises", "Remove or replace unavailable exercises before saving.",
                Ui.Btn("Export a copy", () => hub.SaveAs(d.Name + ".json", () => Task.FromResult(WorkoutFiles.Bytes(WorkoutFiles.File(d.Name, hub.Lbs ? "lbs" : "kg", d.Items)))))) : null,
            d.Items.Count == 0 ? Ui.Card("Add your first exercise", null, Ui.Dim("Pick exercises on the left. Each one starts with three sets at the weight Speediance suggests.")) : null, .. d.Items.Select((x, i) => Item(d, x, i)), d.Items.Count > 0 ? Ui.Card("Sets per muscle", null, bars) : null]); cards.Margin = new(20);
        var dock = new DockPanel(); DockPanel.SetDock(top, Dock.Top); var line = Ui.Rule(); DockPanel.SetDock(line, Dock.Top); dock.Children.Add(top); dock.Children.Add(line);
        var left = new Border { Width = 312, BorderBrush = Theme.Faint("Border", 0.6), BorderThickness = new(0, 0, 1, 0), Child = Shelf(d) }; DockPanel.SetDock(left, Dock.Left); dock.Children.Add(left); dock.Children.Add(Scroll("cards", cards));
        dock.SizeChanged += (_, e) =>
        {
            left.Width = Math.Clamp(e.NewSize.Width - 560, 232, 312);
            name.Width = Math.Clamp(e.NewSize.Width - 580, 160, 280);
        };
        dock.PreviewKeyDown += (_, e) => { if (e.Key == Key.S && Keyboard.Modifiers == ModifierKeys.Control) { e.Handled = true; Save(); } };
        return dock;
    }

    // MARK: One exercise

    private void Move(Draft d, int from, int to) { if (to < 0 || to >= d.Items.Count) return; var x = d.Items[from]; d.Items.RemoveAt(from); d.Items.Insert(to, x); Draw(); }

    private Border Item(Draft d, WorkoutItem x, int i)
    {
        var last = d.Items.Count - 1; string weight = x.Vita ? "Level" : x.Preset != -1 ? "Rep max" : hub.Lbs ? "Weight (lbs)" : "Weight (kg)";
        var detail = string.Join(", ", new[] { x.Muscle, x.Cable is { } c ? "cable at " + (c == 10 ? "platform" : c == 0 ? "the top" : $"position {c}") : "", x.OneSide ? "one side at a time" : "" }.Where(s => s.Length > 0));
        var head = Ui.Row(6, Ui.Col(3, Ui.Heading(x.Name), Ui.Dim(detail)).Grow(), Ui.IconBtn(Ui.Up, $"Move {x.Name} up", () => Move(d, i, i - 1), i > 0).Top(), Ui.IconBtn(Ui.Down, $"Move {x.Name} down", () => Move(d, i, i + 1), i < last).Top(),
            Ui.WithMenu(Ui.IconBtn(Ui.More, $"More for {x.Name}", () => { }), [("Move to the top", () => Move(d, i, 0), i > 0), ("Move to the bottom", () => Move(d, i, last), i < last),
                ("What I did before", () => Run(async () => past[x] = await hub.Api("history/exercises/" + Hub.Esc(x.ExerciseId))), true), ("Video and details on the web", () => Hub.OpenWeb("/exercise/" + Hub.Esc(x.ExerciseId)), true), ("", () => { }, true), ("Remove", () => { d.Items.Remove(x); Draw(); }, true)]).Top());
        var goals = x.Presets.Count == 0 && x.Coaches.Count < 2 ? null : Ui.Row(8,
            x.Presets.Count > 0 ? Ui.Choice("Goal for " + x.Name, x.Presets.Prepend(-1).Select(p => (p, WorkoutItem.PresetNames[p])), x.Preset, p => { x.SetPreset(p, hub.Lbs); Draw(); }) : null,
            x.Coaches.Count > 1 ? Ui.Choice("Coach for " + x.Name, x.Coaches.Select(k => ((long?)k.Id, "Coach " + k.Name)), x.Coach, k => { x.Coach = k; Wake(); }) : null);
        var g = new Grid(); foreach (var w in new[] { new GridLength(x.OneSide ? 58 : 34), new(1.3, GridUnitType.Star), new(1, GridUnitType.Star), new(1, GridUnitType.Star), new(122), new(34) }) g.ColumnDefinitions.Add(new() { Width = w });
        void Put(FrameworkElement? e, int r, int col) { if (e == null) return; while (g.RowDefinitions.Count <= r) g.RowDefinitions.Add(new() { Height = GridLength.Auto }); e.Margin = new(0, 3, col is > 0 and < 5 ? 10 : 0, 3); Grid.SetRow(e, r); Grid.SetColumn(e, col); g.Children.Add(e); }
        var heads = new[] { "Set", x.Goal == "sec" ? "Seconds" : x.Goal == "kcal" ? "Calories" : "Reps", weight.StartsWith("Weight") ? hub.Lbs ? "Pounds" : "Kilos" : weight, "Rest (s)", "Resistance" }; for (var k = 0; k < heads.Length; k++) Put(Ui.Dim(heads[k], 12, false), 0, k);
        var r = x.Rules(hub.Lbs);
        for (var k = 0; k < x.Sets.Count; k++)
        {
            var s = x.Sets[k]; int at = k; var name = x.OneSide ? $"{k / 2 + 1} {(k % 2 == 0 ? "left" : "right")}" : $"{k + 1}"; var of = $"{x.Name}, set {name}";
            Put(Ui.Dim(name, wrap: false).Mid(), k + 1, 0); var timed = x.UnitOf(s) == "sec";
            var reps = NumberBox($"{heads[1]}, {of}", () => s.Reps, v => s.Reps = (int)v, timed ? 1 : r.RepsMin, timed ? 3600 : r.RepsMax, 1);
            Put(x.Goal.Length > 0 ? reps : Ui.Row(6, reps.Grow(), Ui.Btn(s.Unit, () => { s.Unit = s.Unit == "sec" ? "reps" : "sec"; if (s.Unit == "reps") s.Reps = Math.Clamp(s.Reps, r.RepsMin, r.RepsMax); Draw(); }, small: true).Wide(46).Name($"Counts {s.Unit}, {of}").Tip("Switch between reps and seconds")), k + 1, 1);
            Put(NumberBox($"{weight}, {of}", () => s.Weight, v => s.Weight = v, r.WeightMin, r.WeightMax, r.Step), k + 1, 2); Put(NumberBox($"Rest, {of}", () => s.Rest, v => s.Rest = (int)v, r.RestMin, r.RestMax, 1), k + 1, 3);
            Put(Ui.Choice($"Resistance, {of}", [(1, "Standard"), (2, "Chains"), (3, "Eccentric")], s.Mode, v => { s.Mode = v; Wake(); }).With(b => b.HorizontalAlignment = HorizontalAlignment.Stretch), k + 1, 4);
            if (!x.OneSide || k % 2 == 0) Put(Ui.IconBtn(Ui.Cross, $"Remove set {k / (x.OneSide ? 2 : 1) + 1} of {x.Name}", () => { x.DropSet(at); Draw(); }, x.Sets.Count > (x.OneSide ? 2 : 1), "Muted", true), k + 1, 5);
        }
        UIElement? before = null;
        if (past.TryGetValue(x, out var p))
        {
            var rows = p["sessions"].List.TakeLast(6).Reverse().ToList();
            before = Ui.Panel(Ui.Col(7, [Ui.Row(8, Ui.Strong("What you did before").Mid().Grow(), Ui.IconBtn(Ui.Cross, "Close what you did before", () => { past.Remove(x); Draw(); }, color: "Muted", plain: true)), rows.Count == 0 ? Ui.Dim("Nothing in your synced history yet.") : null, .. rows.Select(q => Ui.Row(12, Ui.Text(q["date"].Day, wrap: false).Wide(54), Ui.Dim(Ui.Sets(q["sets"].List)).Grow()))]), 12);
        }
        if (x.Unavailable)
        {
            g.IsEnabled = false;
            return Ui.Card(null, null, head, Ui.Text("No longer in the Speediance library. The original sets are shown below.", color: "Amber"),
                g, Ui.Btn("Remove exercise", () => { d.Items.Remove(x); Draw(); }, Kind.Danger));
        }
        return Ui.Card(null, null, head, goals, g, Ui.Btn("Add a set", () => { x.AddSet(); Draw(); }, small: true).Name("Add a set to " + x.Name), before);
    }

    /// A number you type. The value always stays inside its limits; what you type is tidied when you leave the field.
    private TextBox NumberBox(string label, Func<double> get, Action<double> set, double low, double high, double step)
    {
        string Shown() => get().ToString("0.#"); var b = new TextBox { Text = Shown() }.Name(label).Tip($"{low:0.#} to {high:0.#}"); var tidy = false;
        b.TextChanged += (_, _) => { if (!tidy && J.Typed(b.Text) is { } n) { set(WorkoutItem.Snap(n, step, low, high)); Wake(); } };
        b.LostKeyboardFocus += (_, _) => { tidy = true; b.Text = Shown(); tidy = false; };
        b.PreviewKeyDown += (_, e) => { if (e.Key is not (Key.Up or Key.Down)) return; set(WorkoutItem.Snap(get() + (e.Key == Key.Up ? step : -step), step, low, high)); tidy = true; b.Text = Shown(); tidy = false; b.CaretIndex = 99; Wake(); e.Handled = true; };
        return b;
    }

    // MARK: The library

    private DockPanel Shelf(Draft d)
    {
        var all = hub[Library]["exercises"].List; var search = Val("search").Trim(); var mine = show == "mine";
        var found = (mine ? hub["exercises/mine"]["exercises"].List : all.Where(e => show == "hidden" ? e["hidden"].Bool : !e["hidden"].Bool && (show != "favorites" || e["favorite"].Bool)))
            .Where(e => (muscle.Length == 0 || e["muscle"].Text == muscle) && (search.Length == 0 || e["name"].Text.Contains(search, StringComparison.CurrentCultureIgnoreCase) || e["muscle"].Text.Contains(search, StringComparison.CurrentCultureIgnoreCase))).ToList();
        void Turn(Action a) { a(); limit = 60; Draw(); }
        var top = Ui.Col(9, Field("search", "Search exercises", search: true), Ui.Row(6, Ui.Choice("Which exercises", [("all", "All"), ("favorites", "Favorites"), ("mine", "My own"), ("hidden", "Hidden")], show, v => Turn(() => show = v)),
            Ui.Choice("Muscle", all.Select(e => e["muscle"].Text).Where(m => m.Length > 0).Distinct().Order().Select(m => (m, m)).Prepend(("", "Every muscle")), muscle, v => Turn(() => muscle = v)))); top.Margin = new(0, 0, 0, 10);
        var rows = Ui.Col(6, [.. found.Take(limit).Select(e => Exercise(d, e, mine)), found.Count > limit ? Ui.Btn("Show more", () => { limit += 100; Draw(); }, small: true) : null,
            found.Count == 0 ? Ui.Dim(!hub.Loaded(Library) ? "Loading exercises." : show == "favorites" ? "Press a star to add a favorite." : mine ? "You can make your own exercises on the Notes page." : "No exercise matches.") : null]); rows.Margin = new(0, 0, 8, 0);
        var dock = new DockPanel { Margin = new(14, 14, 6, 14) }; DockPanel.SetDock(top, Dock.Top); top.Margin = new(0, 0, 8, 10); dock.Children.Add(top); dock.Children.Add(Scroll("library", rows)); return dock;
    }

    private Border Exercise(Draft d, J e, bool mine)
    {
        string id = mine ? e["base_id"].Text : e["exercise_id"].Text, name = e["name"].Text; bool star = e["favorite"].Bool, hidden = e["hidden"].Bool;
        void Pref(string what, object body, string done) => Run(async () => { await hub.Api($"exercises/{Hub.Esc(id)}/{what}", "POST", body); await hub.Load(Library); hub.Say(done); });
        var add = Ui.Bare(Ui.Row(9, Picture(e["img"].Text), Ui.Col(1, Ui.Text(name, weight: FontWeights.Medium, wrap: false), Ui.Dim(e["muscle"].Text, 12, false)).Mid().Grow()), () => Add(d, e, id, mine)).Name("Add " + name).Tip("Add " + name);
        add.HorizontalContentAlignment = HorizontalAlignment.Stretch; add.Padding = new(8, 6, 4, 6);
        var web = ("Video and details on the web", (Action)(() => Hub.OpenWeb("/exercise/" + Hub.Esc(id))), true);
        return new Border
        {
            Background = Theme.Get("Card"), CornerRadius = new(8),
            Child = Ui.Row(0, add.Grow(), mine ? null : Ui.IconBtn(star ? Ui.StarOn : Ui.Star, star ? $"Remove {name} from favorites" : $"Add {name} to favorites", () => Pref("favorite", new { is_favorite = !star, exercise_name = name }, star ? $"{name} is no longer a favorite." : $"{name} is a favorite."), color: star ? "Accent" : "Muted", plain: true)),
            ContextMenu = Ui.MenuOf(mine ? [web] : [(hidden ? "Show again" : "Hide this exercise", () => Pref("hidden", new { is_hidden = !hidden, exercise_name = name }, hidden ? $"{name} is back in the list." : $"{name} is hidden. Find it again under Hidden."), true), web]),
        };
    }

    private static Border Picture(string address)
    {
        var b = new Border { Width = 34, Height = 34, CornerRadius = new(6), Background = Theme.Get("Alt") };
        if (!Uri.TryCreate(address, UriKind.Absolute, out var u) || u.Scheme is not ("http" or "https")) return b;
        if (!pictures.TryGetValue(address, out var image))
        {
            image = new BitmapImage(); image.BeginInit(); image.UriSource = u; image.DecodePixelWidth = 68; image.EndInit(); pictures[address] = image;
            image.DownloadFailed += (_, _) => pictures.Remove(address); image.DecodeFailed += (_, _) => { };
        }
        b.Background = new ImageBrush(image) { Stretch = Stretch.UniformToFill }; return b;
    }

    private static void Add(Draft d, J e, string id, bool mine)
    {
        if (d.Items.Count >= 50) { hub.Say("Speediance allows 50 exercises in one workout.", true); return; }
        Run(async () =>
        {
            var f = await hub.Api("exercises/" + Hub.Esc(id)); var x = new WorkoutItem(f); x.FillStart(hub.Lbs, f["weight"].Number);
            if (mine) x.Sets = WorkoutFiles.RestoredItem(J.Of(new Dictionary<string, object?> { ["exercise_id"] = id, ["sets"] = e["sets"].Node }), f, e["unit"].Text, hub.Lbs).Sets;
            if (hub.Draft != d || d.Items.Count >= 50) return;
            d.Items.Add(x);
        });
    }
}
