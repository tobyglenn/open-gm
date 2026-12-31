using System.Text;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace OpenGM;

/// Uses the real window the way a person would, against made-up data, and checks what the server has afterwards.
/// Built only with -p:SelfTest=true. Starts its own isolated manager, account and machine.
static class SelfTest
{
    private static readonly StringBuilder log = new(); private static int good, bad; private static string folder = ""; private static Shell shell = null!; private static FrameworkElement root = null!; private static Hub hub => Hub.Shared; private static string crash = "";

    public static int Run(string where, bool signedIn)
    {
        folder = Directory.CreateDirectory(where).FullName;
        if (Directory.EnumerateFileSystemEntries(folder).Any())
            folder = Directory.CreateDirectory(Path.Combine(folder, $"run-{Guid.NewGuid():N}")).FullName;
        var isolated = Directory.CreateTempSubdirectory("OpenGM-test-");
        try
        {
            Environment.SetEnvironmentVariable("OPENGM_DATA_DIR", isolated.FullName);
            Environment.SetEnvironmentVariable("OPENGM_MANAGER_URL", null);
            Server.FixtureSignedIn = signedIn;
            return RunWindow(signedIn);
        }
        finally
        {
            Server.Stop();
            isolated.Delete(true);
        }
    }

    private static int RunWindow(bool signedIn)
    {
        Prefs.Now.Palette = "original"; Prefs.Now.Appearance = "dark"; Prefs.Now.Section = "today"; Prefs.Now.Weeks = 12; Prefs.Now.WeekStart = 1; Prefs.Now.Width = 1280; Prefs.Now.Height = 820;
        var app = Program.Start(); app.DispatcherUnhandledException += (_, e) => { crash = e.Exception.ToString(); e.Handled = true; };
        shell = new Shell { ShowInTaskbar = false, ShowActivated = false }; app.MainWindow = shell; shell.Show();
        // Windows keeps a window inside its screen, and this one has a small pretend screen. A canvas lets the page have its real size.
        root = (FrameworkElement)shell.Content; shell.Content = null; var canvas = new Canvas(); canvas.Children.Add(root); shell.Content = canvas; Room(1264, 781);
        app.Dispatcher.BeginInvoke(async () =>
        {
            foreach (var (name, part) in !signedIn ? [("Rules", Logic), ("Packed", Packed), ("Sign in", SignIn)] : new (string, Func<Task>)[] { ("Rules", Logic), ("Today", Today), ("Calendar", Calendar), ("Workouts", Workouts), ("Files", Files), ("Progress", Progress), ("Coach", Coach), ("Community", Community), ("Notes", Notes), ("Archive", Archive), ("Food", Food), ("Machine", Machine), ("Access", Access), ("Looks", Looks) })
            {
                log.AppendLine($"== {name}");
                try { await part(); } catch (Exception e) { Check($"{name} ran to the end", false, e is Missing ? e.Message : e.ToString()); if (hub.Asked != null) hub.Answer(false); Shot("problem-" + name); }
                if (crash.Length > 0) { Check("no hidden errors", false, crash); crash = ""; }
                File.WriteAllText(Path.Combine(folder, "results.txt"), log.ToString());
            }
            log.AppendLine($"{good} ok, {bad} failed"); File.WriteAllText(Path.Combine(folder, "results.txt"), log.ToString()); hub.Draft = null; Server.Stop(); app.Shutdown(bad == 0 ? 0 : 1);
        });
        return app.Run();
    }

    // MARK: Hands and eyes

    private sealed class Missing(string s) : Exception(s);
    private static void Check(string what, bool ok, string? more = null) { if (ok) good++; else bad++; log.AppendLine($"{(ok ? "ok    " : "FAILED")} {what}{(ok || more == null ? "" : ": " + more)}"); }
    private static void Same<T>(string what, T got, T want) => Check(what, EqualityComparer<T>.Default.Equals(got, want), $"got {got}, wanted {want}");
    private static async Task Settle(int ms = 120)
    {
        var until = DateTime.UtcNow.AddSeconds(25);
        do { await Task.Delay(ms); await shell.Dispatcher.InvokeAsync(() => { }, DispatcherPriority.ApplicationIdle); } while ((hub.Working > 0 || hub.Syncing) && DateTime.UtcNow < until);
        shell.UpdateLayout();
    }
    private static T Find<T>(string name, bool enabled = true) where T : Control
    {
        shell.UpdateLayout(); var all = Ui.Inside<T>(shell).Where(c => c.IsVisible && AutomationProperties.GetName(c) is var n && (n == name || name.EndsWith('*') && n.StartsWith(name[..^1]))).ToList();
        return all.LastOrDefault(c => !enabled || c.IsEnabled) ?? throw new Missing($"{typeof(T).Name} “{name}” is {(all.Count > 0 ? "greyed out" : "not on the page")}");
    }
    private static bool Seen(string text) { shell.UpdateLayout(); return Ui.Inside<TextBlock>(shell).Any(t => t.IsVisible && t.Text.Contains(text)); }
    private static async Task Press(string name) { ((IInvokeProvider)new ButtonAutomationPeer(Find<Button>(name)).GetPattern(PatternInterface.Invoke)!).Invoke(); await Settle(); }
    private static async Task Menu(string button, string item)
    {
        var b = Find<Button>(button); await Press(button); var m = b.ContextMenu ?? throw new Missing($"{button} opened no list"); var i = m.Items.OfType<MenuItem>().FirstOrDefault(x => ((string)x.Header).StartsWith(item)) ?? throw new Missing($"no “{item}” under {button}");
        m.IsOpen = false; i.RaiseEvent(new RoutedEventArgs(MenuItem.ClickEvent)); await Settle();
    }
    private static async Task Type(string name, string text) { Find<TextBox>(name).Text = text; await Settle(30); }
    private static async Task Choose(string name, string option) { var c = Find<ComboBox>(name); c.SelectedIndex = c.Items.Cast<ComboBoxItem>().ToList().FindIndex(i => ((string)i.Content).StartsWith(option)); await Settle(); }
    private static async Task Go(string id) { shell.Go(id); await Settle(); }
    private static void Said(string text) => Check($"says “{text}”", (hub.Notice.Text ?? "").Contains(text), $"“{hub.Notice.Text}”");
    private static void Room(double w, double h) { root.Width = w; root.Height = h; shell.UpdateLayout(); }
    private static void Shot(string name)
    {
        shell.UpdateLayout(); var p = new RenderTargetBitmap((int)(root.ActualWidth * 1.5), (int)(root.ActualHeight * 1.5), 144, 144, PixelFormats.Pbgra32);
        var back = new DrawingVisual(); using (var d = back.RenderOpen()) { d.DrawRectangle(shell.Background, null, new Rect(root.RenderSize)); d.DrawRectangle(new VisualBrush(root) { Stretch = Stretch.None, AlignmentX = AlignmentX.Left, AlignmentY = AlignmentY.Top, ViewboxUnits = BrushMappingMode.Absolute, Viewbox = new Rect(root.RenderSize) }, null, new Rect(root.RenderSize)); }
        p.Render(back); var e = new PngBitmapEncoder(); e.Frames.Add(BitmapFrame.Create(p)); using var f = File.Create(Path.Combine(folder, name + ".png")); e.Save(f);
    }
    private static void Scroll(double to) { foreach (var s in Ui.Inside<ScrollViewer>(shell).Where(s => s.ActualHeight > 500 && s.ScrollableHeight > 0)) s.ScrollToVerticalOffset(to); shell.UpdateLayout(); }

    // MARK: Rules that need no server

    private static async Task Logic()
    {
        var j = new J(JsonNode.Parse("""{"a":1240,"b":"x","c":42.5,"d":[1,2],"e":true,"f":null,"n":"12,5"}"""));
        Same("whole number", j["a"].Text, "1240"); Same("decimal", j["c"].Short, 42.5.ToString("0.#")); Same("missing piece", j["zz"]["y"][3].Text, ""); Check("null is missing", !j["f"].Exists); Check("true", j["e"].Bool); Same("typed comma", j["n"].Loose, 12.5); Check("nonsense is no number", J.Typed("abc") == null && J.Typed("NaN") == null);
        J Facts(object f) => J.Of(f); var both = new WorkoutItem(Facts(new { exercise_id = "1", name = "Row", muscle = "Back" })); var one = new WorkoutItem(Facts(new { exercise_id = "2", name = "Curl", one_side_at_a_time = true })); var bar = new WorkoutItem(Facts(new { exercise_id = "3", name = "Bench", barbell = true, presets = new[] { 1, 5, 9 } })); var vita = new WorkoutItem(Facts(new { exercise_id = "4", name = "Vita", vita = true })); var hold = new WorkoutItem(Facts(new { exercise_id = "5", name = "Plank", goal = "sec" }));
        Same("kg limits", (both.Rules(false).WeightMin, both.Rules(false).WeightMax, both.Rules(false).Step), (3.5, 100.0, 0.5)); Same("barbell kg limits", bar.Rules(false).WeightMin, 7.0); Same("one side lbs limits", (one.Rules(true).WeightMin, one.Rules(true).WeightMax), (8.0, 110.0)); Same("both sides lbs limits", (both.Rules(true).WeightMin, both.Rules(true).WeightMax), (15.0, 220.0)); Same("Vita levels", (vita.Rules(false).WeightMin, vita.Rules(false).WeightMax), (1.0, 10.0)); Same("timed limit", hold.Rules(false).RepsMax, 3600);
        both.FillStart(false, 22.3); Same("suggested weight snaps", both.Sets[0].Weight, 22.5); Same("three sets", both.Sets.Count, 3); one.FillStart(true, 0); Same("six sides", one.Sets.Count, 6); one.AddSet(); Same("a set adds both sides", one.Sets.Count, 8); one.DropSet(3); Same("removing takes both sides", one.Sets.Count, 6); for (var i = 0; i < 9; i++) one.DropSet(0); Same("one set always stays", one.Sets.Count, 2);
        hold.FillStart(false, 0); Same("timed start", hold.Sets[0].Reps, 30); bar.FillStart(false, 0); bar.SetPreset(5, false); Same("strength goal", (bar.Sets[0].Weight, bar.Sets[0].Reps, bar.Sets[0].Rest), (7.0, 6, 90)); Same("unknown goals left out", bar.Presets.Count, 2);
        Same("kg to lbs", WorkoutFiles.Convert(20, "kg", true), 44.0); Same("lbs to kg", WorkoutFiles.Convert(45, "lbs", false), 20.5); Same("same unit", WorkoutFiles.Convert(45, "lbs", true), 45.0);
        Same("sets in words", Ui.Sets(new J(JsonNode.Parse("""[{"reps":10,"weight":40},{"reps":12,"seconds":20,"side":"L"},{"seconds":30}]""")).List), "10 × 40, L 12 in 20 s, 30 s");
        foreach (var (a, b) in new[] { (0.0, 4210.0), (61.2, 62.9), (5, 5), (0, 0), (0, 1), (98.4, 131) }) { var s = Plot.Steps(a, b); Check($"chart scale {a} to {b}", s.Count is >= 2 and <= 7 && s[0] <= a && s[^1] >= b, string.Join(" ", s)); }
        foreach (var p in Theme.Tones.Keys) foreach (var dark in new[] { true, false })
        {
            var c = Theme.Brushes(p, dark); double L(string n) { static double F(byte v) { var x = v / 255.0; return x <= 0.04045 ? x / 12.92 : Math.Pow((x + 0.055) / 1.055, 2.4); } var k = c[n].Color; return 0.2126 * F(k.R) + 0.7152 * F(k.G) + 0.0722 * F(k.B); }
            double Ratio(string a, string b) { double x = L(a), y = L(b); return (Math.Max(x, y) + 0.05) / (Math.Min(x, y) + 0.05); }
            var worst = new[] { ("Text", "Alt"), ("Muted", "Card"), ("Muted", "Alt"), ("Ink", "Accent"), ("Amber", "Card"), ("Red", "Card"), ("Green", "Card") }.Select(x => (x, r: Ratio(x.Item1, x.Item2))).MinBy(x => x.r); Check($"{p} {(dark ? "dark" : "light")} is readable", worst.r >= 4.5, $"{worst.x} {worst.r:0.0}");
        }
        await Settle();
    }

    // MARK: The pages

    /// The app with its own server and nobody signed in: what a new user sees.
    private static async Task Packed()
    {
        var clock = System.Diagnostics.Stopwatch.StartNew(); await Settle(); Check($"its own server answers after {clock.Elapsed.TotalSeconds:0.0} s, at {Server.Web}", hub.Loaded("account") && Server.Running); Check("nobody is signed in", !hub.Connected);
        foreach (var p in new[] { "today", "calendar", "workouts", "progress", "coach", "community", "exercises", "archive", "food", "machine", "access", "settings" }) { await Go(p); Shot("new-" + p); Check($"{p} opens without a complaint", hub.Notice.Text is null or "", hub.Notice.Text); hub.Hush(); }
        await Go("today"); await Type("Evening run", "Test ride"); await Type("Minutes", "42"); await Press("Add activity"); Said("Activity added."); Check("saved in the app's own folder", Directory.GetFiles(Prefs.Folder, "gm_manager.db", SearchOption.AllDirectories).Length > 0, string.Join(", ", Directory.GetFiles(Prefs.Folder)));
        await Go("food"); await Type("2 eggs and toast with coffee", "2 eggs and toast"); await Press("Add"); Check("food counted", hub["nutrition/entries?date=" + J.Iso(DateTime.Today)]["totals"]["calories"].Number > 100);
        Check("exports", (await hub.Download("exports/history.csv")).Length > 20);
        using var web = new System.Net.Http.HttpClient();
        var markup = await web.GetStringAsync(Server.Web + "/gm-hub#voice-builder");
        Check("the web version opens", markup.Contains("Open Manager", StringComparison.OrdinalIgnoreCase));
        Check("voice builder is packaged", markup.Contains("id=\"tab-voice-builder\""));
    }

    private static async Task Today()
    {
        await Go("today"); Check("signed in to the made-up account", hub.Connected); Check("readiness", Seen("of 100")); Shot("today"); await Choose("Measurement", "Sleep (hours)"); Check("measurement stays chosen", ((ComboBoxItem)Find<ComboBox>("Measurement").SelectedItem).Content is "Sleep (hours)");
        Ui.Inside<Plot>(shell).First().Point(20); Scroll(400); Shot("today-lower");
        Check("needs a title", !Find<Button>("Add activity", false).IsEnabled); await Type("Evening run", "Test ride"); await Choose("Kind", "Ride"); await Type("Minutes", "42"); await Type("Kilometers", "12,5"); await Type("Calories", "310"); await Press("Add activity"); Said("Activity added.");
        var a = (await hub.Api("activities"))["activities"].List.FirstOrDefault(x => x["title"].Text == "Test ride"); Same("activity saved", (a["distance_m"].Number, a["duration_min"].Number, a["activity_type"].Text, a["activity_date"].Text), (12500.0, 42.0, "ride", J.Iso(DateTime.Today)));
        await Type("Value", "81,4"); await Press("Save measurement"); Said("Measurement saved."); await hub.Load("health/summary"); Same("measurement saved", hub["health/summary"]["series"]["body_weight"].List.Last()[1].Number, 81.4);
        await Press("Delete"); Check("asks before deleting", hub.Asked != null); Shot("question"); await Press("Cancel"); Check("cancel keeps it", hub.Asked == null); var n = hub["activities"]["activities"].List.Count; await Press("Delete"); hub.Answer(true); await Settle(); Same("delete removes one", hub["activities"]["activities"].List.Count, n - 1);
    }

    private static async Task Calendar()
    {
        await Go("calendar"); Shot("calendar"); var page = Section<CalendarPage>(); var w = hub["workouts"]["workouts"].List[0]; string code = w["code"].Text, name = w["name"].Text;
        var first = DateTime.Today.AddDays(3); if (first.Month != DateTime.Today.Month) await Press("Next month"); async Task<bool> On(DateTime d) => (await hub.Api("calendar?month=" + J.Iso(d)[..7]))["days"][J.Iso(d)]["planned"].List.Any(p => p["code"].Text == code);
        Check("dropping on a past day is refused", !page.Drop($"new|{code}|", J.Iso(DateTime.Today.AddDays(-1)))); Said("Pick today or a later day."); Check("other text is ignored", !page.Drop("hello", J.Iso(first)));
        Check("drop a workout on a day", page.Drop($"new|{code}|", J.Iso(first))); await Settle(); Said("Added to"); Check("it is planned", await On(first));
        var next = first.AddDays(1); page.Drop($"move|{code}|{J.Iso(first)}", J.Iso(next)); await Settle(); Said("Moved to"); Check("it moved", await On(next) && !await On(first));
        await Press(next.ToString("MMM d") + "*"); await Menu("Move to", next.AddDays(1).ToString("dddd")); Check("move from the list", await On(next.AddDays(1)) && !await On(next)); Shot("calendar-day");
        await Press("Take off"); hub.Answer(true); await Settle(); Said("Taken off"); Check("taken off", !await On(next.AddDays(1))); await Menu("Add a workout", name); Check("add from the list", await On(next.AddDays(1))); await Press("Take off"); hub.Answer(true); await Settle();
        await Press("Today"); await Choose("First day of the week", "Starts Sunday"); Same("week starts on Sunday", Prefs.Now.WeekStart, 0); await Choose("First day of the week", "Starts Monday"); await Press("Previous month"); Check("last month", Seen(DateTime.Today.AddMonths(-1).ToString("MMMM yyyy"))); await Press("Today");
    }

    private static T Section<T>() where T : Section => (T)Section(typeof(T));
    private static Section Section(Type t) { var f = typeof(Shell).GetField("pages", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!; return (((string, string, Section)[])f.GetValue(shell)!).First(p => p.Item3.GetType() == t).Item3; }

    private static async Task Workouts()
    {
        await Go("workouts"); Shot("workouts"); var name = hub["workouts"]["workouts"].List[0]["name"].Text; var code = hub["workouts"]["workouts"].List[0]["code"].Text; await Press("Edit " + name); await Settle(400); Shot("builder"); var d = hub.Draft!; var x = d.Items[0];
        Check("nothing to save yet", !Find<Button>("Save to Speediance", false).IsEnabled); var weight = Ui.Inside<TextBox>(shell).First(b => AutomationProperties.GetName(b).StartsWith("Weight") && AutomationProperties.GetName(b).Contains(x.Name)); weight.Text = "62,3"; Same("weight snaps to half kilos", x.Sets[0].Weight, 62.5); weight.Text = "999"; Same("weight stays inside its limit", x.Sets[0].Weight, x.Rules(false).WeightMax); weight.Text = "62.3"; Check("can be saved now", Find<Button>("Save to Speediance").IsEnabled);
        var sets = x.Sets.Count; await Press("Add a set to " + x.Name); Same("set added", x.Sets.Count, sets + (x.OneSide ? 2 : 1)); await Press("Remove set 1 of " + x.Name); Same("set removed", x.Sets.Count, sets); await Press($"Move {x.Name} down"); Same("moved down", d.Items[1], x); await Press($"Move {x.Name} up"); x.Sets[0].Weight = 62.5;
        await Choose($"Resistance, {x.Name}, set 1*".TrimEnd('*'), "Chains"); Same("chains", x.Sets[0].Mode, 2);
        await Go("food"); await Go("workouts"); Check("the open workout is kept", hub.Draft == d); await Press("Close"); Check("asks before closing", hub.Asked != null); await Press("Cancel");
        await Type("Search exercises", "curl"); await Settle(); Shot("builder-search"); var add = Ui.Inside<Button>(shell).First(b => b.IsVisible && AutomationProperties.GetName(b) is var n && n.StartsWith("Add ") && !n.StartsWith("Add a set") && !n.Contains("favorites")); var added = AutomationProperties.GetName(add)[4..]; var count = d.Items.Count; await Press("Add " + added); Same("exercise added", d.Items.Count, count + 1); Scroll(9999); Shot("builder-added");
        await Press($"Add {added} to favorites"); Said("is a favorite"); await Press($"Remove {added} from favorites"); await Type("Search exercises", "");
        await Menu("More for " + added, "What I did before"); Check("shows what you did before", Seen("What you did before")); await Menu("More for " + added, "Move to the top"); Same("moved to the top", d.Items[0].Name, added);
        await Press("Save to Speediance"); Said("saved to Speediance"); Check("the builder closed", hub.Draft == null); var saved = await hub.Api("workouts/" + Hub.Esc(code)); Same("exercises on the server", saved["exercises"].List.Count, count + 1); var kept = saved["exercises"].List.First(e => e["name"].Text == x.Name)["sets"][0]; Same("set on the server", (kept["weight"].Loose, kept["mode"].Int), (62.5, 2));
        await Press("New workout"); await Type("Workout name", "Test day"); await Type("Search exercises", ""); add = Ui.Inside<Button>(shell).First(b => b.IsVisible && AutomationProperties.GetName(b).StartsWith("Add ") && !AutomationProperties.GetName(b).Contains("favorites")); await Press(AutomationProperties.GetName(add)); await Press("Save to Speediance"); Check("new workout on the server", (await hub.Api("workouts"))["workouts"].List.Any(w => w["name"].Text == "Test day"));
        await Menu("More for Test day", "Keep a copy"); Said("is in the archive"); await Menu("More for Test day", "Delete"); hub.Answer(true); await Settle(); Said("deleted"); Check("gone from the server", (await hub.Api("workouts"))["workouts"].List.All(w => w["name"].Text != "Test day"));
    }

    private static async Task Files()
    {
        var before = (await hub.Api("workouts"))["workouts"].List; var code = before[0]["code"].Text; var file = Encoding.UTF8.GetString(WorkoutFiles.Bytes(await WorkoutFiles.Export(code)));
        await WorkoutFiles.Import(file); var again = Encoding.UTF8.GetString(WorkoutFiles.Bytes(WorkoutFiles.File(hub.Draft!.Name, "kg", hub.Draft.Items))); Same("export and import give the same workout", again, file); Check("an import can be saved", WorkoutsPage.Unsaved); hub.Draft = null;
        var lbs = JsonNode.Parse(file)!; lbs["unit"] = "lbs"; lbs["exercises"]![0]!["preset"] = -1; lbs["exercises"]![0]!["sets"]![0]!["weight"] = "45,0"; await WorkoutFiles.Import(lbs.ToJsonString()); Same("pounds become kilos", hub.Draft!.Items[0].Sets[0].Weight, 20.5); hub.Draft = null;
        foreach (var (what, text, want) in new[] { ("a bad file", "{oops", "not an Open GM workout"), ("an empty clipboard", "", "not an Open GM workout"), ("an unknown exercise", """{"name":"x","exercises":[{"id":99999999,"sets":[{"reps":1,"weight":5}]}]}""", "not in your Speediance library") }) { string got = "nothing"; try { await WorkoutFiles.Import(text); } catch (HubError e) { got = e.Message; } Check($"{what} is refused", got.Contains(want), got); }
        await WorkoutFiles.Import($"[{file},{file}]"); Check("several workouts ask first", hub.Asked != null); hub.Answer(true); await Settle(); Said("Added 2 workouts"); foreach (var w in (await hub.Api("workouts"))["workouts"].List.Where(w => before.All(b => b["id"].Long != w["id"].Long))) await hub.Api($"workouts/{w["id"].Long}", "DELETE");
    }

    private static async Task Progress()
    {
        await Go("progress"); await Settle(400); Check("history was copied by itself", hub["history/sessions"]["sessions"].List.Any(s => s["source"].Text == "speediance")); Check("records", Seen("est. max")); Ui.Inside<Plot>(shell).First().Point(9); Shot("progress"); Scroll(620); Ui.Inside<Plot>(shell).Last().Point(2); Shot("progress-records"); Scroll(0);
        foreach (var m in new[] { "Time", "Calories", "Sessions", "Volume" }) await Press(m); await Press("Show as a table"); Check("weekly table", Seen("Week of")); Shot("progress-table"); await Press("Show the chart"); await Choose("Period", "1 year"); Shot("progress-year"); await Choose("Period", "12 weeks");
        var s = hub["history/sessions"]["sessions"].List.First(x => x["source"].Text == "speediance"); await Press($"{s["title"].Text}, {s["activity_date"].Day}, open"); Check("a session opens set by set", Seen("Target")); Scroll(99999); Shot("progress-sessions"); await Press("Sync from Speediance"); Said("up to date");
        await Type("Search your records", "zzz"); Check("no match", Seen("No exercise matches.")); await Type("Search your records", "");
    }

    private static async Task Coach()
    {
        await Go("coach"); await Type("Longest session (minutes)", "40"); await Press("Go easy on: Knee"); await Press("Save"); Said("next plan"); var m = (await hub.Api("coach"))["memory"]; Same("memory saved", (m["minutes"].Int, m["injuries"].Texts.Contains("knee")), (40, true));
        await Press("Plan next week"); await Settle(300); Check("a plan came back", hub["coach"]["plan"]["sessions"].List.Count > 0); Shot("coach"); await Press("Save to Speediance"); Said("saved and scheduled"); Check("already saved", !Find<Button>("Saved to Speediance", false).IsEnabled);
        await Type("I slept badly, make tomorrow lighter", "How am I doing?"); await Press("Send"); Check("the box is empty again", Find<TextBox>("I slept badly, make tomorrow lighter").Text == ""); await Press("Clear chat"); hub.Answer(true); await Settle(); Same("chat cleared", hub["coach/chat"]["messages"].List.Count, 0); await Press("Go easy on: Knee"); await Press("Save");
    }

    private static async Task Community()
    {
        await Go("community"); var w = hub["workouts"]["workouts"].List[0]["name"].Text; await Choose("Pick a workout or exercise", w); Check("the title fills in", Find<TextBox>("Title").Text.Length > 0); await Type("Who is it for, and how hard is it?", "Four lifts for the lower body."); await Type("Tags, separated by commas", "legs, strength"); await Press("Share"); Said("Shared."); await Settle(400); await Press("See sets"); Shot("community");
        var workouts = (await hub.Api("workouts"))["workouts"].List; await Press("Copy to my account"); Said("is now in your workouts"); var extra = (await hub.Api("workouts"))["workouts"].List.First(x => workouts.All(y => y["id"].Long != x["id"].Long)); await hub.Api($"workouts/{extra["id"].Long}", "DELETE");
        await Type("Search workouts and exercises", "nothing like this"); await Settle(500); Check("no match", Seen("Nothing matches")); await Type("Search workouts and exercises", ""); await Settle(500); await Press("Take down"); hub.Answer(true); await Settle(); Check("taken down", (await hub.Api("community?mine=1"))["items"].List.Count == 0);
    }

    private static async Task Notes()
    {
        await Go("exercises"); await Settle(300); var name = hub.Library.Keys.OrderBy(k => k).First(); await Type("Exercise", name[..3]); Check("offers exercises while you type", Ui.Inside<Button>(shell).Any(b => b.IsVisible && hub.Library.ContainsKey(AutomationProperties.GetName(b)))); await Type("Exercise", name); await Type("Elbows in, pause at the bottom", "Slow on the way down."); await Press("Save note"); Said("Note saved."); Check("note on the server", (await hub.Api("exercises/prefs?notes_only=1"))["items"].List.Any(n => n["note"].Text == "Slow on the way down."));
        Check("the note reached the pretend machine", Seen("The last change reached the machine.")); await Type("Paused bench press", "My lift"); await Type("Based on this library exercise", name); await Type("Weight", "22,5"); await Press("Save exercise"); Said("Exercise saved."); Same("own exercise on the server", (await hub.Api("exercises/mine"))["exercises"][0]["sets"][0]["weight"].Number, 22.5); Shot("notes");
        await Press("Edit"); Same("edit fills the form", Find<TextBox>("Exercise").Text, name); await Type("Exercise", ""); await Type("Elbows in, pause at the bottom", ""); var own = Ui.Inside<Button>(shell).Count(b => AutomationProperties.GetName(b) == "Delete"); await Press("Delete"); hub.Answer(true); await Settle(); await Press("Delete"); hub.Answer(true); await Settle(); Same("both deleted", own - Ui.Inside<Button>(shell).Count(b => AutomationProperties.GetName(b) == "Delete"), 2);
    }

    private static async Task Archive() { await Go("archive"); Check("the copy is here", Seen("Test day")); Shot("archive"); await Press("Put in Speediance"); Said("in your Speediance workouts"); foreach (var w in (await hub.Api("workouts"))["workouts"].List.Where(w => w["name"].Text == "Test day")) await hub.Api($"workouts/{w["id"].Long}", "DELETE"); await Press("Delete"); hub.Answer(true); await Settle(); Check("archive is empty", Seen("The archive is empty.")); }

    private static async Task Food() { await Go("food"); await Type("2 eggs and toast with coffee", "2 eggs and toast"); await Press("Add"); Check("food counted", hub["nutrition/entries?date=" + J.Iso(DateTime.Today)]["totals"]["calories"].Number > 100); await Type("2 eggs and toast with coffee", "qwerty"); await Press("Add"); Said("counts as 0"); Shot("food"); await Press("Delete"); await Press("Delete"); Same("food deleted", hub["nutrition/entries?date=" + J.Iso(DateTime.Today)]["entries"].List.Count, 0); }

    private static async Task Machine()
    {
        await Go("machine"); await Settle(400); var port = hub["helper/config"]["port"].Int; Check("only the pretend machine is connected", hub["helper/config"]["host"].Text == "127.0.0.1" && port > 0); Check("weight is shown as off", Seen("Weight is off")); Shot("machine");
        var on = hub["helper/overlays"]["progress_panel"].Bool; var box = Find<CheckBox>("Progress panel*"); ((IToggleProvider)new CheckBoxAutomationPeer(box).GetPattern(PatternInterface.Toggle)!).Toggle(); await Settle(); Same("overlay switched", (await hub.Api("helper/overlays"))["progress_panel"].Bool, !on);
        await Type("Change 5 to 10 pounds and then turn on", "add 10 pounds and then turn on"); await Press("Check"); Check("understood both parts", Seen("1. ") && Seen("2. ")); await Press("Guided"); await Type("Change 5 to 10 pounds and then turn on", "bananas"); await Press("Check"); Check("nonsense is not understood", !Seen("1. ")); Check("checking sent nothing to the machine", !(await hub.Api("helper/state"))["weight_on"].Bool);
        await Remote();
        Check("original Wi-Fi by default", !hub["helper/config"]["encrypted"].Bool && Seen("Original Wi-Fi"));
        foreach (var useTls in new[] { true, false })
        {
            await Press("Change the connection");
            var toggle = Find<CheckBox>("Use encrypted Wi-Fi");
            ((IToggleProvider)new CheckBoxAutomationPeer(toggle).GetPattern(PatternInterface.Toggle)!).Toggle();
            await Settle();
            Check("mode description", Seen(useTls ? "verifies the helper" : "travel unencrypted"));
            await Press("Connect"); Said("Connected.");
            Same("Wi-Fi mode persisted", (await hub.Api("helper/config"))["encrypted"].Bool, useTls);
            Check("the saved pairing code was kept", Seen("Weight is off"));
        }
        await Press("Change the connection"); await Type("Address", "127.0.0.1:1"); await Press("Connect");
        Said("Enter the pairing code"); Shot("machine-new-port");
        await Type("Address", $"http://127.0.0.1:{port}/"); await Press("Connect"); Said("Connected.");
    }

    /// Every press goes to the pretend machine, and the check reads what that machine has afterwards.
    private static async Task Remote()
    {
        async Task<J> Now() => await hub.Api("helper/state");
        async Task Until(string what, Func<J, bool> done)
        {
            var end = DateTime.UtcNow.AddSeconds(15); J s;
            do { await Settle(); s = await Now(); } while (!done(s) && DateTime.UtcNow < end);
            Check(what, done(s), s.Node?.ToJsonString()); await Settle(400);
        }
        var start = (await Now())["weight_value"].Number;
        await Press("Add 5"); await Until("+5 reached the machine", s => s["weight_value"].Number == start + 5);
        await Press("Remove 5"); await Until("−5 reached the machine", s => s["weight_value"].Number == start);
        await Press("Turn on"); await Until("weight turned on", s => s["weight_on"].Bool); Check("no second turn on while it is on", !Ui.Inside<Button>(shell).Any(b => b.IsVisible && AutomationProperties.GetName(b) == "Turn on")); Shot("machine-on");
        await Press("Turn off"); await Until("weight turned off", s => !s["weight_on"].Bool);
        await Press("Eccentric"); await Until("resistance changed", s => s["resistance_mode"].Text == "eccentric");
        await Press("Dumbbell"); await Until("accessory changed", s => s["implement"].Text == "dumbbell");
        await Type("Add 10 pounds, then switch to chains", "add 10 pounds then switch to chains"); await Press("Run"); await Until("a typed sentence did both parts", s => s["weight_value"].Number == start + 10 && s["resistance_mode"].Text == "chain");
        await Type("Add 10 pounds, then switch to chains", "bananas"); await Press("Run"); await Settle(400); Check("nonsense sends nothing", Seen("Nothing was sent") && (await Now())["weight_value"].Number == start + 10);
        await Press("Send to Gym Monster"); await Settle(); Said("Extra weight updated."); await Type("Barbell min", "50"); await Press("Send to Gym Monster"); Said("below its maximum"); await Type("Barbell min", "5");
        await Press("Remove 5"); await Press("Remove 5"); await Until("weight is back", s => s["weight_value"].Number == start); await Press("Standard"); await Press("Barbell"); Scroll(500); Shot("machine-remote");
    }

    /// Fills in the sign-in window. The made-up account only knows the password "demo".
    private static async Task SignIn()
    {
        await Go("today"); _ = shell.Dispatcher.BeginInvoke(() => SignInDialog.Show()); await Settle(400);
        Window Box() => Application.Current.Windows.OfType<Window>().FirstOrDefault(w => w.Title == "Sign in to Speediance") ?? throw new Missing("The sign-in window did not open");
        var box = Box(); var email = Ui.Inside<TextBox>(box).First(t => t.IsVisible && AutomationProperties.GetName(t) == "Email"); var password = Ui.Inside<PasswordBox>(box).First(); var go = Ui.Inside<Button>(box).First(b => AutomationProperties.GetName(b) == "Sign in");
        Check("sign in waits for both", !go.IsEnabled); email.Text = "desktop@example.test"; password.Password = "wrong"; await Settle(); Check("sign in is ready", go.IsEnabled);
        go.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); await Settle(1500); Check("a wrong password stays on the window", Box().IsVisible && !hub.Connected && Ui.Inside<TextBlock>(box).Any(t => t.IsVisible && t.Text.Contains("password", StringComparison.OrdinalIgnoreCase)));
        password.Password = "demo"; await Settle(); go.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); await Settle(2000);
        Check("signed in from the app", hub.Connected); Check("the window closed", !Application.Current.Windows.OfType<Window>().Any(w => w.Title == "Sign in to Speediance"));
        await Go("workouts"); await Settle(400); Check("workouts arrived", hub["workouts"]["workouts"].List.Count > 0); Shot("signed-in");
    }

    private static async Task Access()
    {
        await Go("access"); await Type("What is it for?", "Test feed"); await Press("Create"); Check("the address is shown once", Seen("Copy this now")); Check("the calendar feed is an address", Find<TextBox>("Text to copy").Text.Length > 0); Shot("access"); await Press("Hide it"); await Press("Revoke"); hub.Answer(true); await Settle(); Check("revoked", (await hub.Api("tokens"))["tokens"].List.All(t => t["label"].Text != "Test feed"));
        foreach (var x in new[] { "exports/sets.csv", "exports/history.csv", "exports/workouts.csv", "exports/nutrition.csv", "exports/garmin.tcx", "exports/home-assistant", "calendar.ics", "openapi.json" }) { try { var b = await hub.Download(x); Check($"{x}, {b.Length:N0} bytes", b.Length > 20); } catch (HubError e) { Check(x, false, e.Message); } }
    }

    private static async Task Looks()
    {
        await Go("settings"); Shot("settings"); await Press("Light"); Check("light", !Theme.Dark); Shot("settings-light"); foreach (var p in new[] { "today", "calendar", "progress", "coach", "machine" }) { await Go(p); Shot("light-" + p); }
        await Go("settings"); await Press("Crimson"); await Go("progress"); Shot("light-crimson"); await Go("settings"); await Press("Dark"); await Press("Cobalt"); await Go("calendar"); Shot("dark-cobalt"); await Go("settings"); await Press("Original");
        Room(964, 561); await Settle(); foreach (var p in new[] { "today", "calendar", "progress", "coach", "community", "machine", "access" }) { await Go(p); Scroll(0); Shot("small-" + p); }
        await Go("workouts"); await Press("New workout"); Shot("small-builder"); hub.Draft = null; hub.Touch(); await Settle();
    }
}
