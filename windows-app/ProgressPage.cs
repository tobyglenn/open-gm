using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace OpenGM;

/// Finished training: weekly totals, training days, records and every session set by set.
sealed class ProgressPage : Section
{
    private static readonly Dictionary<string, string> names = new() { ["volume"] = "Volume", ["minutes"] = "Time", ["calories"] = "Calories", ["sessions"] = "Sessions", ["top_weight"] = "Top weight", ["one_rep_max"] = "Estimated one-rep max" };
    private static readonly (int, string)[] ranges = [(8, "8 weeks"), (12, "12 weeks"), (26, "6 months"), (52, "1 year")];
    private string measure = "volume", exMeasure = "top_weight", exercise = ""; private bool table; private int shown = 10; private readonly HashSet<string> opened = []; private readonly Dictionary<string, J> details = [];

    private static string Path => $"history/analytics?weeks={Prefs.Now.Weeks}";
    private static J Data => hub[Path];
    private static string Unit => Data["unit"].Text;
    private string ExPath => "history/exercises/" + Hub.Esc(exercise);

    public override async Task Load() { await Read(); if (hub.Connected) await hub.SyncHistory(false, Read); }
    private async Task Read()
    {
        await hub.Load(Path, "history/sessions", "account"); if (exercise.Length == 0) exercise = Data["records"][0]["exercise_id"].Text;
        if (exercise.Length > 0) await hub.Load(ExPath);
    }

    private static string Say(double n, string k) => k switch { "sessions" => Ui.Many((int)n, "session"), "minutes" => $"{n:#,0.#} min", "calories" => $"{n:#,0.#} kcal", _ => $"{n:#,0.#} {Unit}" };

    public override FrameworkElement Build()
    {
        var synced = Data["synced_to"]; var note = hub.SyncNote.Length > 0 ? hub.SyncNote : hub.Syncing ? "Checking for new sessions." : synced.Text.Length > 0 ? $"Up to date through {synced.Day}." : "";
        var head = Ui.Row(10, Ui.Heading("Progress", 24).Mid(), Ui.Dim(note).Mid(), Ui.Space(), Ui.Choice("Period", ranges, Prefs.Now.Weeks, v => { Prefs.Now.Weeks = v; Prefs.Now.Save(); Draw(); Run(Read); }),
            hub.Connected ? Ui.Btn("Sync from Speediance", () => Run(() => hub.SyncHistory(true, Read)), Kind.Primary, on: !hub.Syncing) : hub.Loaded("account") ? Ui.SignIn() : null);
        var muscles = Data["muscles"].Dict.Select(p => (p.Key, p.Value.Number)).OrderByDescending(p => p.Number).ThenBy(p => p.Key).ToList();
        UIElement heat;
        if (J.Date(Data["heatmap"]["start"].Text) == null) heat = Ui.Dim("Your training days appear here.");
        else { var line = Ui.Dim(""); HeatMap? map = null; map = new HeatMap(Data["heatmap"], day => line.Text = map!.Say(day)); line.Text = map.Say(null); heat = Ui.Col(10, map, line); }
        return Page(null, head, Totals(), Weekly(),
            Ui.Row(16, Ui.Card("Training days, last 12 months", null, heat).Grow(), Ui.Card("Sets per muscle, " + ranges.FirstOrDefault(r => r.Item1 == Prefs.Now.Weeks).Item2, null, muscles.Count == 0 ? Ui.Dim("No sets in this period yet.") : new RankedBars(muscles, "sets")).Wide(320)),
            Lifts(), Sessions());
    }

    /// Compares full weeks only, so the current week does not look like a drop.
    private static Border Totals()
    {
        var full = Data["weeks"].List.SkipLast(1).ToList(); var now = full.TakeLast(4).ToList(); var before = full.SkipLast(4).TakeLast(4).ToList();
        return Ui.Card("Last 4 full weeks", null, Ui.Cols(4, 12, new[] { "sessions", "minutes", "volume", "calories" }.Select(k =>
        {
            double a = now.Sum(w => w[k].Number), b = before.Sum(w => w[k].Number); int? pct = b > 0 ? (int)Math.Round((a - b) / b * 100, MidpointRounding.AwayFromZero) : null;
            return TodayPage.Figure(k == "volume" ? $"Volume ({(Unit.Length > 0 ? Unit : "kg")})" : k == "minutes" ? "Minutes" : names[k], a.ToString("N0"), pct == null ? "Nothing earlier to compare" : pct == 0 ? "Same as the 4 weeks before" : $"{(pct > 0 ? "Up" : "Down")} {Math.Abs(pct.Value)}% on the 4 weeks before");
        })));
    }

    private Border Weekly()
    {
        var rows = Data["weeks"].List.Where(w => J.Date(w["week"].Text) != null).ToList();
        UIElement body = !rows.Any(w => w["sessions"].Int > 0) ? Ui.Dim(hub.Loaded(Path) ? "No training in this period yet." : "Loading your history.")
            : table ? Ui.Table(["Week of", "Sessions", "Minutes", "Calories", $"Volume ({Unit})"], rows.AsEnumerable().Reverse().Select(w => new[] { w["week"].Day, w["sessions"].Count, w["minutes"].Count, w["calories"].Count, w["volume"].Count }).ToList())
            : new Plot(rows.Select(w => (J.Date(w["week"].Text)!.Value, w[measure].Number, $"{Say(w[measure].Number, measure)}, week of {w["week"].Day}")), $"{names[measure]} per week. Show it as a table to read each week.", 220, bars: true);
        return Ui.Card(null, null, Ui.Row(10, Ui.Heading($"{names[measure]} per week").Mid(), Ui.Space(), Ui.Btn(table ? "Show the chart" : "Show as a table", () => { table = !table; Draw(); }, small: true),
            Ui.Segment([("volume", "Volume"), ("minutes", "Time"), ("calories", "Calories"), ("sessions", "Sessions")], measure, v => { measure = v; Draw(); }).Wide(330)), body);
    }

    private Beside Lifts() { var b = new Beside { Side = 340, Fixed = 0, Least = 780 }; b.Children.Add(Records()); b.Children.Add(OneExercise()); return b; }

    private Border Records()
    {
        var all = Data["records"].List; var find = Val("search").Trim(); var rows = all.Where(r => find.Length == 0 || r["name"].Text.Contains(find, StringComparison.CurrentCultureIgnoreCase)).ToList();
        var list = Ui.Col(2, rows.Select(r =>
        {
            var id = r["exercise_id"].Text; var on = id == exercise; var lift = r["weight"].Number > 0 ? $"{r["weight"].Short} {Unit} × {r["weight_reps"].Int}" : "Timed";
            var right = Ui.Col(1, Ui.Text(lift, wrap: false).With(t => t.HorizontalAlignment = HorizontalAlignment.Right), r["one_rep_max"].Number > 0 ? Ui.Dim("est. max " + r["one_rep_max"].Short, 12, false).With(t => t.HorizontalAlignment = HorizontalAlignment.Right) : null);
            var b = Ui.Bare(Ui.Row(8, Ui.Col(1, Ui.Text(r["name"].Text, weight: FontWeights.Medium, wrap: false), Ui.Dim(string.Join(", ", new[] { r["muscle"].Text, r["weight_date"].Text.Length > 0 ? r["weight_date"].Day : "" }.Where(s => s.Length > 0)), 12, false)).Grow(), right), () => { exercise = id; Draw(); Run(() => hub.Load(ExPath)); }).Name($"{r["name"].Text}, {lift}");
            b.HorizontalContentAlignment = HorizontalAlignment.Stretch; b.Padding = new(8, 6, 8, 6); b.Margin = new(0, 0, 8, 0); if (on) b.Background = Theme.Get("Alt"); AutomationProperties.SetItemStatus(b, on ? "Selected" : ""); return b;
        }));
        return Ui.Card("Personal records", "Pick an exercise to see every session of it.", Field("search", "Search exercises", search: true).Name("Search your records"), rows.Count == 0 ? Ui.Dim(all.Count == 0 ? "Records appear after your first sync." : "No exercise matches.") : Scroll("records", list, 420));
    }

    private Border OneExercise()
    {
        J one = exercise.Length == 0 ? default : hub[ExPath]; var all = one["sessions"].List;
        var points = all.Where(s => J.Date(s["date"].Text) != null).Select(s => (J.Date(s["date"].Text)!.Value, s[exMeasure].Number, $"{Say(s[exMeasure].Number, exMeasure)}, {s["date"].Day}")).ToList();
        var head = Ui.Col(12, Ui.Heading(one["name"].Exists ? one["name"].Text : "Exercise"), Ui.Segment([("top_weight", "Top weight"), ("one_rep_max", "Est. max"), ("volume", "Volume")], exMeasure, v => { exMeasure = v; Draw(); }));
        if (points.Count == 0) return Ui.Card(null, null, head, Ui.Dim(exercise.Length == 0 ? "Pick an exercise on the left." : "Loading."));
        return Ui.Card(null, null, head, new Plot(points, $"{names[exMeasure]} over time. Every session is in the table below.", 232, zero: exMeasure == "volume"),
            Scroll("one", Ui.Table(["Session", "Sets", "Top", "Est. max", "Volume"], all.AsEnumerable().Reverse().Select(s => new[] { $"{s["date"].Day}\n{s["title"].Text}", Ui.Sets(s["sets"].List), s["top_weight"].Short, s["one_rep_max"].Short, s["volume"].Count }).ToList(), 1), 230));
    }

    private Border Sessions()
    {
        var all = hub["history/sessions"]["sessions"].List;
        return Ui.Card("Sessions, set by set", null, [all.Count == 0 ? Ui.Dim(hub.Connected ? "No sessions yet. Sync from Speediance to bring them in." : "Sign in to Speediance to bring in your finished sessions.") : null,
            all.Count == 0 ? null : Ui.Col(4, all.Take(shown).Select(s =>
            {
                var id = s["id"].Text; var open = opened.Contains(id);
                var head = Ui.Bare(Ui.Row(10, Ui.Icon(open ? Ui.Down : Ui.Right, 9), Ui.Strong(s["title"].Text, wrap: false).Grow(), Ui.Dim(Facts(s), wrap: false)), () => Toggle(s, id)).Name($"{s["title"].Text}, {s["activity_date"].Day}, {(open ? "fold" : "open")}"); head.HorizontalContentAlignment = HorizontalAlignment.Stretch; head.Padding = new(4);
                UIElement? body = !open ? null : s["source"].Text != "speediance" ? Ui.Dim("This activity has no sets.") : details.TryGetValue(id, out var d) ? Ui.Table(["Exercise", "Set", "Reps", "Target", $"Weight ({Unit})"], Rows(d), 0) : Ui.Dim("Loading.");
                return Ui.Panel(Ui.Col(8, head, body), 6, opacity: open ? 0.55 : 0);
            })), all.Count > shown ? Ui.Btn("Show more", () => { shown += 20; Draw(); }) : null]);
    }

    private void Toggle(J s, string id)
    {
        if (opened.Remove(id)) { Draw(); return; }
        opened.Add(id); Draw(); if (s["source"].Text != "speediance" || details.ContainsKey(id)) return;
        Run(async () => { try { details[id] = await hub.Api("history/sessions/" + Hub.Esc(id)); } catch (HubError) { opened.Remove(id); throw; } });
    }
    private static string Facts(J s) => string.Join(", ", new[] { s["activity_date"].Day, s["duration_min"].Number > 0 ? s["duration_min"].Count + " min" : "", s["volume"].Number > 0 ? $"{s["volume"].Count} {Unit}" : "", s["distance_m"].Number > 0 ? $"{s["distance_m"].Number / 1000:0.0} km" : "", s["calories"].Number > 0 ? s["calories"].Count + " kcal" : "" }.Where(x => x.Length > 0));
    private static List<string[]> Rows(J d) => d["exercises"].List.SelectMany(e => e["sets"].List.Select((s, i) =>
    {
        int reps = s["reps"].Int; double sec = s["seconds"].Number, target = s["target"].Number;
        return new[] { i == 0 ? e["name"].Text : "", $"{i + 1} {s["side"].Text}", reps > 0 && sec > 0 ? $"{reps} in {s["seconds"].Short} s" : reps > 0 ? $"{reps}" : $"{s["seconds"].Short} s", target > 0 ? s["target"].Short + (sec > 0 ? " s" : "") : "None", s["weight"].Number > 0 ? s["weight"].Short : "None" };
    })).ToList();
}
