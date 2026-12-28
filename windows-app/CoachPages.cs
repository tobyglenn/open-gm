using System.Windows;
using System.Windows.Controls;

namespace OpenGM;

sealed class CoachPage : Section
{
    private static readonly string[] ideas = ["Plan next week", "I slept badly, make today lighter", "Skip my next session", "My knee hurts", "How am I doing?", "What do you remember?"];
    private static readonly string[] week = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], parts = ["shoulder", "elbow", "wrist", "back", "knee", "hip", "ankle", "neck"];
    private string waiting = "", goal = "muscle", filled = ""; private HashSet<int> days = [], blocked = []; private HashSet<string> injuries = []; private readonly Dictionary<string, bool> open = []; private int count = -1;

    public override async Task Load()
    {
        await hub.Load("coach", "coach/chat"); var m = hub["coach"]["memory"]; var now = m.Node?.ToJsonString() ?? "";
        if (now == filled) return;   // keeps what you changed here but have not saved
        filled = now; goal = m["goal"].Text; Set("minutes", m["minutes"].Text); Set("avoid", string.Join(", ", m["avoid"].Texts));
        days = m["days"].List.Select(x => x.Int).ToHashSet(); blocked = m["blocked_days"].List.Select(x => x.Int).ToHashSet(); injuries = m["injuries"].Texts.ToHashSet();
    }

    private void Tell(string text, bool useClaude = false)
    {
        if (waiting.Length > 0 || string.IsNullOrWhiteSpace(text)) return;
        var claude = hub["coach"]["claude"];
        if (!hub.Loaded("coach") || (claude["on"].Bool && !claude["requires_consent"].Bool))
        {
            hub.Say("Update Open Manager before sending coach messages to keep them private.", true);
            return;
        }
        waiting = text; Clear("message"); Draw();
        object body = useClaude ? new { message = text, use_claude = true } : new { message = text };
        Run(async () => { try { await hub.Api("coach/chat", "POST", body); await Load(); } finally { waiting = ""; } });
    }

    private static Border Bubble(string text, bool mine) => new() { Background = mine ? Theme.Faint("Accent", 0.22) : Theme.Get("Alt"), CornerRadius = new(10), Padding = new(11, 9, 11, 9), HorizontalAlignment = mine ? HorizontalAlignment.Right : HorizontalAlignment.Left, Margin = mine ? new(30, 0, 8, 0) : new(0, 0, 38, 0), Child = Ui.Text(text) };

    public override FrameworkElement Build()
    {
        var c = hub["coach"]; var chat = hub["coach/chat"]["messages"].List; var weekdays = week.Select((n, i) => (i, n)).ToList();
        var log = Scroll("chat", Ui.Col(10, [chat.Count == 0 && waiting.Length == 0 ? Ui.Dim("Tell the coach your days and time, or what changed. It remembers injuries, movements you dislike, and days you are never free.") : null,
            .. chat.Select(m => Bubble(m["content"].Text, m["role"].Text == "user")), waiting.Length > 0 ? Bubble(waiting, true) : null, waiting.Length > 0 ? Ui.Dim("Thinking…") : null]), 330);
        var n = chat.Count + (waiting.Length > 0 ? 1 : 0); if (n != count) { count = n; log.Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.Background, log.ScrollToEnd); }
        UIElement talk = Ui.Card("Chat", null,
            Ui.Btn("Connect AI for voice workouts", () => Hub.OpenWeb("/gm-hub#voice-builder")),
            Ui.Dim("Choose a provider in Open Manager on this PC to build workouts by voice on your phone."),
            log,
            Ui.Wrap(6, ideas.Select(i => Ui.Btn(i, () => Tell(i), small: true))),
            Ui.Row(8, Field("message", "I slept badly, make tomorrow lighter", enter: () => Tell(Val("message"))).Grow(), Btn("Send", () => Tell(Val("message")), () => !Empty("message") && waiting.Length == 0)),
            Ui.Dim("Send uses the built-in coach on this PC."),
            c["claude"]["on"].Bool && c["claude"]["available"].Bool && c["claude"]["requires_consent"].Bool ? Btn("Send this message to Claude…", () =>
            {
                var text = Val("message");
                hub.Ask("Send this message, the last six chat messages, your coach settings and plan names to Anthropic? Your API account will be billed.",
                    "Send to Claude", () => { if (Val("message") == text) Tell(text, true); return Task.CompletedTask; }, danger: false);
            }, () => !Empty("message") && waiting.Length == 0) : null,
            chat.Count > 0 ? Ui.Btn("Clear chat", () => hub.Ask("Clear the whole chat?", "Clear", async () => { await hub.Api("coach/chat", "DELETE"); await Load(); }), small: true) : null);
        UIElement memory = Ui.Card("What the coach remembers", null,
            Ui.Labeled("Goal", Ui.Segment([("muscle", "Muscle"), ("strength", "Strength"), ("endurance", "Endurance")], goal, v => { goal = v; Draw(); })), Ui.Labeled("Longest session (minutes)", Field("minutes", "45")),
            Ui.Chips("Days you can train", weekdays, days, 7, Draw), Ui.Chips("Days that are never free", weekdays, blocked, 7, Draw), Ui.Chips("Go easy on", parts.Select(p => (p, char.ToUpper(p[0]) + p[1..])), injuries, 4, Draw),
            Ui.Labeled("Movements to leave out, separated by commas", Field("avoid", "deadlift, burpee")),
            Ui.Btn("Save", () => Run(async () =>
            {
                await hub.Api("coach/memory", "PUT", new { goal, minutes = int.TryParse(Val("minutes"), out var m) ? m : 45, avoid = Val("avoid").Split(','), days = days.Order(), blocked_days = blocked.Order(), injuries = injuries.Order() });
                hub.Say("Saved. It applies from the next plan on."); await Load();
            }), Kind.Primary));
        return Page("Coach", Ui.Row(16, talk.Grow().Top2().Most2(430), ((UIElement)Ui.Col(16, Plan(c), memory)).Grow(1.4)));
    }

    private Border Plan(J c)
    {
        var p = c["plan"]; var sessions = p["sessions"].List; var unsaved = c["unsaved"].Bool; var unit = p["unit"].Text;
        if (sessions.Count == 0) return Ui.Card("This plan", null, c.Exists && !c["connected"].Bool ? [Ui.Dim("Sign in to Speediance first, so the coach can see your exercises and history."), Ui.SignIn()] : [Ui.Dim("No plan yet. Ask for one, such as “Plan next week, 3 days, 45 minutes”.")]);
        return Ui.Card("This plan", null, [
            Ui.Btn(unsaved ? "Save to Speediance" : "Saved to Speediance", () => Run(async () => { var n = (await hub.Api("coach/plan/save", "POST"))["saved"].Int; hub.Say(n > 0 ? $"{Ui.Many(n, "workout")} saved and scheduled in Speediance." : "Your calendar is up to date."); await Load(); }), Kind.Primary, on: unsaved && hub.Working == 0),
            .. sessions.Select(s =>
            {
                var status = s["status"].Text; var key = s["date"].Text + s["focus"].Text; var shown = open.TryGetValue(key, out var o) ? o : string.CompareOrdinal(s["date"].Text, J.Iso(DateTime.Today)) >= 0 && status != "skipped";
                var name = Ui.Strong($"{J.Date(s["date"].Text):ddd, MMM d}, {s["focus"].Text}"); if (status == "skipped") name.TextDecorations = TextDecorations.Strikethrough;
                var head = Ui.Bare(Ui.Row(10, Ui.Icon(shown ? Ui.Down : Ui.Right, 9), name.Grow(), Ui.Dim((s["minutes"].Int > 0 ? $"about {s["minutes"].Int} min, " : "") + status switch { "draft" => "not saved yet", "saved" => "on your calendar", _ => status }, 12).Mid()), () => { open[key] = !shown; Draw(); }).Name($"{name.Text}, {(shown ? "fold" : "open")}");
                head.HorizontalContentAlignment = HorizontalAlignment.Stretch; head.Padding = new(2, 5, 2, 5);
                return Ui.Col(6, head, !shown ? null : Ui.Col(8, s["exercises"].List.Select(e =>
                {
                    var first = e["sets"][0];
                    return Ui.Col(2, Ui.Text(e["name"].Text, weight: FontWeights.Medium), Ui.Dim($"{e["sets"].List.Count} × {first["reps"].Text}{(e["preset_id"].Int == -1 ? $" at {first["weight"].Short} {unit}" : "")}{(e["unilateral"].Bool ? " each side" : "")}, rest {first["rest"].Text} s"), e["why"].Text.Length > 0 ? Ui.Dim(e["why"].Text, 12) : null);
                })).With(x => x.Margin = new(21, 0, 0, 8)));
            })]);
    }
}

static class Tweaks
{
    public static T With<T>(this T e, Action<T> change) { change(e); return e; }
    public static UIElement Top2(this UIElement e) { ((FrameworkElement)e).VerticalAlignment = VerticalAlignment.Top; return e; }
    public static UIElement Most2(this UIElement e, double w) { ((FrameworkElement)e).MaxWidth = w; return e; }
}

sealed class CommunityPage : Section
{
    private string kind = "", sort = "new", what = ""; private readonly Dictionary<int, J> details = []; private string shown = "";
    private string Path => $"community?q={Hub.Esc(Val("search"))}&kind={kind}&sort={(sort == "mine" ? "new" : sort)}&mine={(sort == "mine" ? 1 : 0)}";
    private CancellationTokenSource? typing;

    public override async Task Load()
    {
        var p = Path; await hub.Load("account", p, "exercises/mine", "workouts/archive"); shown = p;
        if (hub.Connected) await hub.Load("workouts");
    }
    private async void Search()
    {
        typing?.Cancel(); var mine = typing = new();
        try { await Task.Delay(250, mine.Token); } catch (TaskCanceledException) { return; }
        await hub.Attempt(async () => { var p = Path; await hub.Load(p); shown = p; });
    }
    private List<(string, string)> Shareable =>
    [
        .. hub["workouts"]["workouts"].List.Select(w => ("w:" + w["code"].Text, w["name"].Text)), .. hub["workouts/archive"]["workouts"].List.Select(w => ("a:" + w["id"].Text, w["name"].Text + " (archive)")),
        .. hub["exercises/mine"]["exercises"].List.Select(e => ("e:" + e["id"].Text, e["name"].Text + " (my exercise)")),
    ];

    private bool wired;
    public override FrameworkElement Build()
    {
        var box = Field("search", "Search workouts and exercises"); if (!wired) { wired = true; box.TextChanged += (_, _) => Search(); }
        var items = hub[shown]["items"].List; var mine = Shareable;
        UIElement share = Ui.Card("Share something", "Everyone who uses this Open Manager can see and copy it. Your account name and email are never shown.", mine.Count == 0 ? [Ui.Dim("You have nothing to share yet. Make a workout, or save one of your own exercises, first.")] :
        [
            Ui.Choice("Pick a workout or exercise", [("", "Pick a workout or exercise"), .. mine], what, v => { what = v; var n = mine.FirstOrDefault(x => x.Item1 == v).Item2; Set("title", (n ?? "").Replace(" (archive)", "").Replace(" (my exercise)", "")); Draw(); }),
            Field("title", "Title"), Field("about", "Who is it for, and how hard is it?", tall: true), Ui.Row(10, Field("author", "Name to show (optional)").Grow(), Field("tags", "Tags, separated by commas").Grow()),
            Btn("Share", () => Run(async () =>
            {
                var b = new Dictionary<string, object> { ["kind"] = what[0] == 'e' ? "exercise" : "workout", ["title"] = Val("title"), ["description"] = Val("about"), ["author"] = Val("author"), ["tags"] = Val("tags").Split(',') }; var id = what[2..];
                if (what[0] == 'w') b["code"] = id; else b[what[0] == 'a' ? "archive_id" : "my_exercise_id"] = int.Parse(id);
                await hub.Api("community", "POST", b); what = ""; Clear("title", "about", "tags"); hub.Say("Shared."); await Load();
            }), () => what.Length > 0 && !Empty("title")),
        ]);
        return Page("Community",
            Ui.Row(10, box.Grow(), Ui.Segment([("", "All"), ("workout", "Workouts"), ("exercise", "Exercises")], kind, v => { kind = v; Draw(); Search(); }).Wide(270), Ui.Segment([("new", "Newest"), ("popular", "Most copied"), ("mine", "Mine")], sort, v => { sort = v; Draw(); Search(); }).Wide(290)),
            shown.Length > 0 && items.Count == 0 ? Ui.Card(null, null, Ui.Dim(Empty("search") ? "Nothing here yet. Be the first to share a workout." : $"Nothing matches “{Val("search")}”.")) : null,
            Ui.Tile(320, 16, items.Select(Item)), share);
    }

    private Border Item(J i)
    {
        int id = i["id"].Int; var has = details.TryGetValue(id, out var d);
        return Ui.Card(null, null, [
            Ui.Col(3, Ui.Heading(i["title"].Text), Ui.Dim($"{(i["kind"].Text == "exercise" ? "Exercise" : Ui.Many(i["exercise_count"].Int, "exercise"))} by {i["author"].Text}, copied {Ui.Many(i["copies"].Int, "time")}", 12)),
            i["description"].Text.Length > 0 ? Ui.Text(i["description"].Text) : null,
            .. has ? d["exercises"].List.Select(e => (UIElement)Ui.Col(2, Ui.Text(e["name"].Text, weight: FontWeights.Medium), Ui.Dim(string.Join(", ", e["sets"].List.Select(s => s["unit"].Text == "sec" ? $"{s["reps"].Text} s" : $"{s["reps"].Text} × {s["weight"].Short}")) + (e["preset_id"].Int == -1 ? " " + d["unit"].Text : " (rep max)"), 12), e["cues"].Text.Length > 0 ? Ui.Dim(e["cues"].Text, 12) : null)) : [Ui.Dim(string.Join(", ", i["exercises"].Texts))],
            i["tags"].List.Count > 0 ? Ui.Dim(string.Join(" ", i["tags"].Texts.Select(t => "#" + t))) : null,
            Ui.Row(6, Ui.Btn("Copy to my account", () => Run(async () => { var x = await hub.Api($"community/{id}/copy", "POST", new { }); hub.Say(x["workout"].Exists ? $"“{x["workout"]["name"].Text}” is now in your workouts." : $"“{x["exercise"]["name"].Text}” is now one of your exercises."); await Load(); }), Kind.Primary, true),
                Ui.Btn(has ? "Hide sets" : "See sets", () => { if (has) { details.Remove(id); Draw(); } else Run(async () => details[id] = (await hub.Api($"community/{id}"))["payload"]); }, small: true),
                i["mine"].Bool ? Ui.Btn("Take down", () => hub.Ask("Take this down? Copies people made stay with them.", "Take down", async () => { await hub.Api($"community/{id}", "DELETE"); await Load(); }), small: true)
                    : Ui.Btn("Report", () => hub.AskText("What is wrong with it?", "Reason", "Report", async reason => { await hub.Api($"community/{id}/report", "POST", new { reason }); hub.Say("Thanks. It is hidden once five people report it."); }), small: true))]);
    }
}

sealed class NotesPage : Section
{
    private const string Notes = "exercises/prefs?notes_only=1";
    public override async Task Load() { await hub.Load(Notes, "exercises/mine", "helper/config", "account"); if (hub.Connected) await hub.LoadLibrary(); }

    public override FrameworkElement Build()
    {
        J c = hub["helper/config"], p = c["last_push"];
        var pushed = c["host"].Text.Length == 0 ? "Connect your Gym Monster on its page, and your notes go there by themselves." : !p.Exists ? "Notes are sent as soon as you save them." : p["ok"].Bool ? "The last change reached the machine." : "The machine did not answer last time. It gets everything on the next change, or press Send to machine now.";
        UIElement notes = Ui.Card("Notes on the Gym Monster", "A note pops up on the machine when that exercise starts.", [
            ExerciseField("noteName", "Exercise"), Field("note", "Elbows in, pause at the bottom", tall: true),
            Ui.Row(8, Btn("Save note", () => Run(async () =>
            {
                var name = Val("noteName"); var old = hub[Notes]["items"].List.FirstOrDefault(x => x["exercise_name"].Text == name);
                await hub.Api($"exercises/{Hub.Esc(old.Exists ? old["exercise_id"].Text : hub.ExerciseId(name))}/note", "PUT", new { exercise_name = name, note = Val("note") });
                Clear("noteName", "note"); hub.Say("Note saved."); await Task.Delay(600); await Load();
            }), () => !Empty("noteName") && !Empty("note")),
            c["host"].Text.Length > 0 ? Ui.Btn("Send to machine now", () => Run(async () => { var r = await hub.Api("helper/notes/sync", "POST"); hub.Say($"{Ui.Many(r["synced_count"].Int, "note")} and {Ui.Many(r["exercises"].Int, "exercise")} sent to the machine."); await Load(); })) : null),
            Ui.Dim(pushed),
            .. hub[Notes]["items"].List.Select(n =>
            {
                var id = n["exercise_id"].Text; var title = n["exercise_name"].Exists ? n["exercise_name"].Text : hub.Library.FirstOrDefault(x => x.Value == id).Key ?? id;
                return Ui.Entry(title, "", n["note"].Text, Ui.Btn("Edit", () => { Set("noteName", title); Set("note", n["note"].Text); }, small: true),
                    Ui.Btn("Delete", () => hub.Ask($"Delete the note for {title}?", "Delete", async () => { await hub.Api($"exercises/{Hub.Esc(id)}/note", "PUT", new { note = "" }); await Load(); }), small: true));
            })]);
        foreach (var (k, v) in new[] { ("sets", "3"), ("reps", "10"), ("weight", "20"), ("rest", "60") }) if (first) Set(k, v);
        first = false;
        UIElement own = Ui.Card("My own exercises", "Give a library exercise your own name, cues and starting sets. The machine still shows its library name.", [
            Field("name", "Paused bench press"), ExerciseField("base", "Based on this library exercise"), Field("cues", "Cues", tall: true),
            Ui.Cols(4, 10, Ui.Labeled("Sets", Field("sets", "3")), Ui.Labeled("Reps", Field("reps", "10")), Ui.Labeled("Weight", Field("weight", "20")), Ui.Labeled("Rest (s)", Field("rest", "60"))),
            Btn("Save exercise", () => Run(async () =>
            {
                static int Whole(string s, int or) => int.TryParse(s, out var n) ? n : or;
                var one = new { reps = Whole(Val("reps"), 10), weight = J.Typed(Val("weight")) ?? 0, rest = Whole(Val("rest"), 60) };
                await hub.Api("exercises/mine", "POST", new { name = Val("name"), base_id = hub.ExerciseId(Val("base")), cues = Val("cues"), sets = Enumerable.Repeat(one, Math.Clamp(Whole(Val("sets"), 3), 1, 20)) });
                Clear("name", "base", "cues"); hub.Say("Exercise saved. Find it in the workout builder."); await Load();
            }), () => !Empty("name") && !Empty("base")),
            .. hub["exercises/mine"]["exercises"].List.Select(e => Ui.Entry(e["name"].Text, $"Based on {e["base_name"].Text}, {e["sets"].List.Count} × {e["sets"][0]["reps"].Text} at {e["sets"][0]["weight"].Short} {e["unit"].Text}", e["cues"].Text,
                Ui.Btn("Delete", () => hub.Ask("Delete this exercise? Workouts that use it stay as they are.", "Delete", async () => { await hub.Api($"exercises/mine/{e["id"].Int}", "DELETE"); await Load(); }), small: true)))]);
        return Page("Notes", Ui.Row(16, notes.Grow(), own.Grow()));
    }
    private bool first = true;
}
