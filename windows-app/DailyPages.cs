using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;

namespace OpenGM;

sealed class TodayPage : Section
{
    private static readonly (string, string)[] metrics =
    [
        ("body_weight", "Body weight"), ("body_fat", "Body fat (%)"), ("resting_hr", "Resting heart rate"), ("hrv", "Heart rate variability"), ("sleep_hours", "Sleep (hours)"), ("sleep_score", "Sleep score"), ("recovery", "Recovery score"),
        ("vo2max", "VO₂ max"), ("steps", "Steps"), ("crf", "Fitness (CRF)"), ("strength_score", "Strength score"), ("wellness_monitor", "Wellness Monitor"), ("wellness_age", "Wellness age"),
    ];
    private static readonly string[] cardio = ["run", "ride", "walk", "hike", "row", "rowing", "swim", "cardio"];
    private string metric = "body_weight", added = "body_weight", kind = "run";
    private bool all;

    private static Task Read() => hub.Load("dashboard", "health/summary", "activities");
    public override async Task Load()
    {
        await Read();
        if (hub.Connected) await hub.SyncHistory(false, Read);
    }

    public override FrameworkElement Build()
    {
        J d = hub["dashboard"], s = d["stats"], h = hub["health/summary"], ready = h["readiness"]; var unit = d["unit"].Text;
        var best = s["prs"].Dict.OrderBy(p => p.Key).Select(p => $"{p.Key} {p.Value.Short} {unit}").ToList();
        UIElement readiness = Ui.Card("Readiness", null,
            ready["score"].Exists ? Ui.Row(7, Ui.Number(ready["score"].Count, 42), Bottom(Ui.Dim("of 100"))) : null,
            ready["score"].Exists ? new LoadStack(ready["score"].Number / 100, "Accent", 20, 18) : null,
            ready["label"].Exists ? Ui.Strong(ready["label"].Text) : null,
            ready["reasons"].List.Count > 0 ? Ui.Dim(string.Join("\n", ready["reasons"].Texts)) : null,
            Ui.Dim("A rule of thumb from sleep, heart signals and recent training. Not medical advice.", 12)).Most(340);
        UIElement week = Ui.Card("Last 7 days", null,
            Ui.Cols(4, 8, Figure("Sessions", s["sessions_this_week"].Count), Figure("Minutes", s["duration_min_this_week"].Count), Figure($"Volume ({(unit.Length > 0 ? unit : "kg")})", s["volume_this_week"].Count), Figure("Calories", s["calories_this_week"].Count)),
            Ui.Text(best.Count == 0 ? "No new bests this week." : "New bests: " + string.Join(", ", best)), Ui.Btn("See all progress", () => Open("progress")));

        var have = metrics.Where(m => h["series"][m.Item1].Exists).ToList(); UIElement?[] body = [Ui.Dim("Nothing here yet. Sync the phone app or record a measurement below.")];
        if (have.Count > 0)
        {
            var shown = have.Any(m => m.Item1 == metric) ? metric : have[0].Item1; var u = h["metrics"][shown]["unit"].Text;
            var points = h["series"][shown].List.Select(p => (Day: J.Date(p[0].Text), Value: p[1].Number)).Where(p => p.Day != null).Select(p => (p.Day!.Value, p.Value, $"{p.Value:#,0.#} {u}, {p.Day.Value:MMM d}".Replace(" ,", ",")));
            body = [Ui.Choice("Measurement", have, shown, v => { metric = v; Draw(); }), new Plot(points, "Measurement over time", 196)];
        }
        var own = hub["activities"]["activities"].List.Where(a => cardio.Contains(a["activity_type"].Text)).ToList();
        UIElement activity = Ui.Card("Cardio", null, [
            own.Count == 0 ? Ui.Dim("Runs, rides and walks appear here after a sync from Apple Health or Health Connect.") : null,
            .. own.Take(all ? int.MaxValue : 3).Select(a => Ui.Entry(a["title"].Text, Facts(a), "", Ui.Btn("Delete", () => hub.Ask("Delete this activity?", "Delete", async () => { await hub.Api($"activities/{a["id"].Int}", "DELETE"); await Load(); }), small: true))),
            own.Count > 3 ? Ui.Btn(all ? "Show fewer" : $"Show all {own.Count}", () => { all = !all; Draw(); }, small: true) : null]);

        var date = Field("date", DateTime.Today.ToString("d")); if (Empty("date")) Set("date", DateTime.Today.ToString("d"));
        UIElement log = Ui.Card("Log an activity", null,
            Field("title", "Evening run"),
            Ui.Row(10, Ui.Labeled("Kind", Ui.Choice("Kind", [("run", "Run"), ("ride", "Ride"), ("walk", "Walk"), ("row", "Row"), ("strength", "Strength")], kind, v => { kind = v; Draw(); })), Ui.Labeled("Date", date).Grow()),
            Ui.Cols(3, 10, Ui.Labeled("Minutes", Field("minutes", "30")), Ui.Labeled("Kilometers", Field("km", "5")), Ui.Labeled("Calories", Field("calories", "300"))),
            Btn("Add activity", () => Run(async () =>
            {
                await hub.Api("activities", "POST", new { title = Val("title"), activity_type = kind, duration_min = J.Typed(Val("minutes")) ?? 0, calories = J.Typed(Val("calories")) ?? 0, distance_m = (J.Typed(Val("km")) ?? 0) * 1000, activity_date = J.Iso(DateTime.Parse(Val("date"))) });
                Clear("title", "minutes", "km", "calories", "date"); hub.Say("Activity added."); await Load();
            }), () => !Empty("title") && DateTime.TryParse(Val("date"), out _)));
        UIElement measure = Ui.Card("Record a measurement", null,
            Ui.Choice("Measurement to record", metrics.Select(m => (m.Item1, m.Item1 == "body_weight" && unit.Length > 0 ? $"{m.Item2} ({unit})" : m.Item2)), added, v => { added = v; Draw(); }),
            Field("value", "Value"),
            Btn("Save measurement", () => Run(async () =>
            {
                await hub.Api("health/metrics", "POST", new { metric_key = added, value = J.Typed(Val("value")) ?? 0, unit = added == "body_weight" ? unit : "" });
                Clear("value"); hub.Say("Measurement saved."); await Load();
            }), () => J.Typed(Val("value")) != null),
            Ui.Dim("The phone app brings these in from Apple Health or Health Connect. Open it and tap Sync health."));
        return Page("Today",
            hub.Loaded("account") && !hub.Connected ? Ui.Card("Bring in your Speediance workouts", "Sign in here. You can also log activities and measurements here without signing in.", Ui.SignIn()) : null,
            hub.Syncing ? Ui.Dim(hub.SyncNote.Length > 0 ? hub.SyncNote : "Checking for new sessions…") : null,
            Ui.Row(16, readiness.Grow(), week.Grow(2)), Ui.Row(16, Ui.Card("Body and recovery", null, body).Grow(), activity.Grow()), Ui.Row(16, log.Grow(), measure.Grow()));
    }

    public static T Bottom<T>(T e) where T : FrameworkElement { e.VerticalAlignment = VerticalAlignment.Bottom; e.Margin = new(0, 0, 0, 6); return e; }
    public static Box Figure(string name, string value, string? note = null) => Ui.Col(3, Ui.Number(value, 26), Ui.Dim(name), note == null ? null : Ui.Dim(note, 12));

    public static string Facts(J a)
    {
        double meters = a["distance_m"].Number, minutes = a["duration_min"].Number; var p = new List<string> { a["activity_date"].Day };
        if (meters > 0) p.Add($"{meters / 1000:0.00} km");
        if (minutes > 0) p.Add(a["duration_min"].Count + " min");
        if (meters > 0 && minutes > 0 && a["activity_type"].Text != "ride") { var pace = (int)Math.Round(minutes * 60 / (meters / 1000)); p.Add($"{pace / 60}:{pace % 60:00} per km"); }
        if (a["source"].Exists && a["source"].Text != "manual") p.Add("from " + a["source"].Text.Replace('_', ' '));
        return string.Join(", ", p);
    }
}

sealed class ArchivePage : Section
{
    public override Task Load() => hub.Load("workouts/archive");
    public override FrameworkElement Build()
    {
        var all = hub["workouts/archive"]["workouts"].List;
        return Page("Archive", Ui.Card(null, null, [
            Ui.Dim("Speediance keeps 50 workouts. The archive has no limit. To add one, open Workouts, choose More, then Keep a copy in the archive."),
            hub.Loaded("workouts/archive") && all.Count == 0 ? Ui.Strong("The archive is empty.") : null, all.Count == 0 ? Ui.Btn("Open Workouts", () => Open("workouts")) : null,
            .. all.Select(w => Ui.Entry(w["name"].Text, string.Join(", ", w["exercises"].List.Select(e => e["name"].Exists ? e["name"].Text : e["title"].Exists ? e["title"].Text : "#" + e["groupId"].Text)), "",
                Ui.Btn("Put in Speediance", () => Run(async () => { await hub.Api($"workouts/archive/{w["id"].Int}/push", "POST"); hub.Say("It is in your Speediance workouts."); }), Kind.Primary, true),
                Ui.Btn("Delete", () => hub.Ask($"Delete {w["name"].Text} from the archive? This cannot be undone.", "Delete", async () => { await hub.Api($"workouts/archive/{w["id"].Int}", "DELETE"); await Load(); }), small: true)))]));
    }
}

sealed class FoodPage : Section
{
    private static string Path => "nutrition/entries?date=" + J.Iso(DateTime.Today);
    public override Task Load() => hub.Load(Path);

    private void Add()
    {
        if (Empty("food")) return;
        Run(async () =>
        {
            var e = (await hub.Api("nutrition/describe", "POST", new { text = Val("food") })).Dict.ToDictionary(p => p.Key, p => (object?)p.Value.Node); e["entry_date"] = J.Iso(DateTime.Today);
            await hub.Api("nutrition/entries", "POST", e); Clear("food");
            if (J.Of(e)["calories"].Number == 0) hub.Say("Saved, but none of these foods are in the built-in list, so it counts as 0.", true);
            await Load();
        });
    }

    public override FrameworkElement Build()
    {
        J r = hub[Path], t = r["totals"], g = r["targets"];
        UIElement Goal(string name, string key, string unit) => Ui.Col(6, Ui.Dim(name), Ui.Number(t[key].Count + unit, 24), new LoadStack(g[key].Number > 0 ? Math.Min(1, t[key].Number / g[key].Number) : 0, "Accent", 14, 14), Ui.Dim($"of {g[key].Count}{unit}", 12));
        return Page("Food", Ui.Card(DateTime.Today.ToString("dddd, MMMM d"), null, [
            Ui.Cols(4, 28, Goal("Calories", "calories", ""), Goal("Protein", "protein_g", " g"), Goal("Carbs", "carbs_g", " g"), Goal("Fat", "fat_g", " g")),
            Ui.Row(8, Field("food", "2 eggs and toast with coffee", enter: Add).Grow(), Btn("Add", Add, () => !Empty("food"))),
            Ui.Dim("Calories and protein are rough estimates from a small built-in food list."),
            .. r["entries"].List.Select(e => Ui.Entry(e["description"].Text, $"{e["calories"].Count} kcal, {e["protein_g"].Count} g protein", "", Ui.Btn("Delete", () => Run(async () => { await hub.Api($"nutrition/entries/{e["id"].Int}", "DELETE"); await Load(); }), small: true)))]));
    }
}

/// The only place where the Gym Monster is connected.
sealed partial class MachinePage : Section
{
    private static readonly (string, string)[] overlays = [("stats_bar", "Stats bar"), ("exercise_card", "Current exercise card"), ("progress_panel", "Progress panel with weight and volume trends"), ("custom_note_banner", "Your notes")];
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(2) };
    private J state, understood; private bool asked, asking, change, wake, failed, connecting; private string mode = "free_lift", last = "";
    private readonly PasswordBox pairing = new PasswordBox().Name("Pairing code");
    private bool? encryptedChoice;
    private int connectionRevision;

    public MachinePage() => timer.Tick += async (_, _) => { await Look(); await LookForMachine(); };
    public override void Shown(bool on) { if (on) timer.Start(); else timer.Stop(); }
    private static bool Set_ => hub["helper/config"]["host"].Text.Length > 0;
    public override async Task Load() { await hub.Load("helper/config"); await Look(); }

    /// Reads what the machine is doing. It only looks; it never sends a command.
    private async Task Look()
    {
        if (asking || !Set_ || connecting || change) { asked = true; return; }
        var current = connectionRevision;
        asking = true;
        try
        {
            var response = await hub.Api("helper/state");
            if (current != connectionRevision) return;
            state = response;
            if (state["error"].Exists || !state["mode"].Exists) state = default;
            if (state.Exists && !hub["helper/overlays"].Exists) await hub.Load("helper/overlays");
            failed = false;
        }
        catch (HubError) { if (current != connectionRevision) return; state = default; failed = true; }
        finally { asking = false; asked = true; }
        var now = (state.Node?.ToJsonString() ?? "") + failed; if (now != last) { last = now; Draw(); }
    }

    private void Connect() => Run(async () =>
    {
        if (asking || connecting) { hub.Say("A connection check is in progress. Try again in a moment."); return; }
        var address = MachineAddress.Parse(Val("host"));
        var prior = hub["helper/config"];
        var encrypted = encryptedChoice ?? prior["encrypted"].Bool;
        var body = address.Settings(prior, pairing.Password.Trim(), encrypted);
        connectionRevision++;
        connecting = true;
        try
        {
            var receipt = await hub.Api("helper/config", "PUT", body);
            if (!receipt["saved"].Bool) throw new HubError("The connection was not saved. Check the address.");
            state = default;
            await hub.Load("helper/config");
            if (!address.Matches(hub["helper/config"], encrypted))
                throw new HubError("Open Manager did not confirm this address and Wi-Fi mode. Reopen the connection settings.");
            pairing.Clear();
            change = false;
            encryptedChoice = null;
        }
        finally { connecting = false; }
        await Look();
        if (state.Exists) { await hub.Load("helper/overlays"); hub.Say("Connected."); }
        else hub.Say(encrypted ? "Encrypted Wi-Fi did not answer. Check the helper version and code. Original Wi-Fi was not tried."
                               : "Saved, but the Gym Monster did not answer. Check the address and the pairing code.", true);
    });

    private UIElement Readout()
    {
        bool live = state.Exists, on = state["weight_on"].Bool, known = live && state["weight_on"].Exists && state["weight_value"].Exists; double w = state["weight_value"].Number, extra = state["extra_weight_value"].Number, plate = state["unit"].Text.StartsWith('k') ? 2.5 : 5;
        string Nice(string k) { var s = state[k].Text.Replace('_', ' '); return s.Length == 0 ? "" : char.ToUpper(s[0]) + s[1..]; }
        var setup = state["mode"].Text == "rowing" ? $"Rowing level {state["rowing_level"].Int}" : string.Join(", ", new[] { Nice("implement"), Nice("resistance_mode"), state["assistance"].Text is "" or "zero" ? "" : Nice("assistance") + " assistance" }.Where(s => s.Length > 0));
        var bands = state["pilates_bands"].Texts;
        return Ui.Card(null, null,
            Ui.Strong(!live ? !asked ? "Looking for your Gym Monster" : Set_ ? "Your Gym Monster is not answering" : "Connect your Gym Monster" : !known ? "Your Gym Monster is connected" : on ? "Weight is on" : "Weight is off").With(t => t.Foreground = Theme.Get(!live ? "Muted" : known && !on ? "Amber" : "Green")),
            known ? Ui.Row(9, Ui.Number(w.ToString("0.#"), 64), TodayPage.Bottom(Ui.Dim(state["unit"].Text, 18)), extra > 0 ? TodayPage.Bottom(Ui.Strong($"+{extra:0.#} extra")) : null) : null,
            Ui.Dim(live ? known ? setup : "Open Free Lift or a workout on it to see the weight here." : Set_ ? "Check that it is on and on the same network as this PC." : MachineCare.Ready ? "New machine? This PC can set it up." : "Install Open GM Helper on the Gym Monster." + (File.Exists(Path.Combine(AppContext.BaseDirectory, "Android", "Setup.txt")) ? " See Settings for installation instructions." : "")),
            new LoadStack(known ? w / (plate * 44) : 0, on ? "Green" : "Amber").Tip($"Each plate is {plate} {state["unit"].Text}."),
            bands.Count > 0 ? Ui.Strong("Bands: " + string.Join(", ", bands)) : null, state["active_note"].Text.Length > 0 ? Ui.Text(state["active_note"].Text) : null,
            Set_ ? Ui.Dim(hub["helper/config"]["encrypted"].Bool ? "Encrypted Wi-Fi" : "Original Wi-Fi · unencrypted") : null,
            !live && MachineCare.Ready && !this.setup ? Ui.Btn("Set up a Gym Monster", () => { this.setup = true; Draw(); }, Kind.Primary) : null,
            live && !change ? Ui.Btn("Change the connection", () => { connectionRevision++; change = true; Draw(); }, small: true) : null);
    }

    private void Parse() { if (!Empty("say")) Run(async () => understood = await hub.Api("voice/parse", "POST", new { utterance = Val("say"), mode, wake_word_enabled = wake })); }

    public override FrameworkElement Build()
    {
        bool live = state.Exists; J o = hub["helper/overlays"], c = hub["helper/config"]; var parts = new List<UIElement> { Readout() };
        if (setup) parts.Add(SetupCard()); else if (MachineCare.Ready && !change && CareCard() is { } care) parts.Add(care);
        if (hub.Loaded("helper/config") && !setup && (!Set_ || change || asked && !live))
        {
            if (Set_ && Empty("host")) Set("host", c["host"].Text + (c["port"].Int is 0 or 8765 ? "" : ":" + c["port"].Text));
            var encrypted = encryptedChoice ?? c["encrypted"].Bool;
            parts.Add(Ui.Card("Connection", "Use the address and pairing code shown by Open GM Helper on the Gym Monster.",
                Ui.Row(12, Ui.Labeled("Address", Field("host", "192.168.1.50")).Grow(), Ui.Labeled(c["token"].Text.Length > 0 ? "Pairing code (optional for the same address and port)" : "Pairing code", Ui.Free(pairing)).Grow()),
                Ui.Switch("Use encrypted Wi-Fi", encrypted, value => { if (!connecting) { encryptedChoice = value; Draw(); } }),
                encrypted ? Ui.Dim("Encrypted Wi-Fi verifies the helper using its usual port. If verification fails, the connection stops.")
                    : Ui.Text("Original Wi-Fi works with Helper 1.3.9. The pairing code, commands and workout data travel unencrypted. Use only private Wi-Fi you trust.", color: "Amber"),
                Ui.Row(8, Btn("Connect", Connect, () => !Empty("host") && !connecting), change ? Ui.Btn("Cancel", () => { pairing.Clear(); Clear("host"); encryptedChoice = null; change = false; Draw(); }) : null)));
        }
        if (live && state["auto_skip_rest"] is { Exists: true } rest && !change && !connecting) parts.Add(Ui.Card("Auto Skip Rest", "When the rest screen comes up, OpenGM presses End rest and your workout moves on.",
            Ui.Switch("End every rest automatically", rest["enabled"].Bool, on => Run(async () => { await hub.Api("helper/auto-skip-rest", "PUT", new { enabled = on }); await Look(); })),
            rest["enabled"].Bool ? Ui.Dim("Be ready: your next set comes about a second after the last one ends.") : null,
            rest["unknown_buttons"].Texts.Count > 0 ? Ui.Text("OpenGM doesn’t know the button on this rest screen. During a rest, open Mirror in the phone app, choose Teach a control, then End rest, and tap it.", color: "Amber")
                : rest["stuck"].Bool ? Ui.Text("OpenGM pressed End rest twice, but the rest didn’t end. Press it on the Gym Monster.", color: "Amber") : null));
        if (live && !setup && !change && !connecting) { parts.Add(RemoteCard()); parts.Add(ExtraWeightCard()); }
        if (live && o.Exists && !change && !connecting) parts.Add(Ui.Card("On the Gym Monster's screen", null, overlays.Select(x => Ui.Switch(x.Item2, o[x.Item1].Bool, on => Run(async () => { await hub.Api("helper/overlays", "PUT", new Dictionary<string, bool> { [x.Item1] = on }); await hub.Load("helper/overlays"); })))));
        var list = understood["actions"].Exists ? understood["actions"].List : understood["commands"].List;
        parts.Add(Ui.Card("Check a voice command", "Shows how a sentence is understood. Nothing is sent to the machine.", [
            Ui.Row(18, Ui.Segment([("free_lift", "Free Lift"), ("guided", "Guided"), ("pilates", "Pilates"), ("rowing", "Rowing")], mode, v => { mode = v; Draw(); }).Wide(380), Ui.Switch("Needs “Fred” first", wake, v => wake = v).Wide(190)),
            Ui.Row(8, Field("say", "Change 5 to 10 pounds and then turn on", enter: Parse).Grow(), Btn("Check", Parse, () => !Empty("say"))),
            understood.Exists && list.Count == 0 ? Ui.Text(understood["reason"].Text switch { "too_many_actions" => "That is too many commands in one sentence.", _ when wake && !Val("say").Contains("fred", StringComparison.OrdinalIgnoreCase) => "Say “Fred” first.", _ => "Not understood. The Gym Monster would do nothing." }, color: "Amber") : null,
            .. list.Select((a, i) =>
            {
                var more = string.Join(", ", a["params"].Dict.Where(p => p.Value.Text.Length > 0).OrderBy(p => p.Key).Select(p => $"{p.Key.Replace('_', ' ')} {p.Value.Text}"));
                return Ui.Text($"{i + 1}. {a["action"].Text.Replace('_', ' ')}{(more.Length > 0 ? $" ({more})" : "")}");
            })]));
        return Page("Gym Monster", parts);
    }
}

sealed class AccessPage : Section
{
    private static readonly (string, string)[] kinds = [("calendar", "Calendar feed, for Outlook or Google Calendar"), ("full", "Script: read and change"), ("read", "Script: read only"), ("link", "AI assistant by private address: read and change"), ("link_read", "AI assistant by private address: read only")];
    private static readonly (string, string, string)[] exports =
    [
        ("exports/sets.csv", "Every set", "sets.csv"), ("exports/history.csv", "Sessions", "history.csv"), ("exports/workouts.csv", "Archive", "workouts.csv"), ("exports/nutrition.csv", "Food", "nutrition.csv"),
        ("exports/garmin.tcx", "Garmin", "garmin.tcx"), ("exports/home-assistant", "Home Assistant", "home-assistant.json"), ("calendar.ics", "Calendar", "calendar.ics"), ("openapi.json", "API description", "openapi.json"),
    ];
    private string kind = "calendar", made = "", madeKind = ""; private readonly PasswordBox key = new PasswordBox().Name("Claude API key");

    public override Task Load() => hub.Load("tokens", "coach");
    private static string Describe(J t)
    {
        var s = t["scopes"].Texts; var what = s.Contains("calendar") ? "Calendar feed" : (s.Contains("link") ? "Private address" : "Token") + (s.Contains("write") ? ", read and change" : ", read only");
        return $"{what}, made {t["created_at"].Day}" + (t["last_used_at"].Exists ? $", last used {t["last_used_at"].Day}" : ", never used");
    }
    private static TextBox Copyable(string s) => new TextBox { Text = s, IsReadOnly = true, FontFamily = new("Cascadia Mono, Consolas"), TextWrapping = TextWrapping.Wrap }.Name("Text to copy");

    public override FrameworkElement Build()
    {
        J claude = hub["coach"]["claude"]; var tokens = hub["tokens"]["tokens"].List; var mcp = Server.Web + "/mcp";
        UIElement give = Ui.Card("Give something access", null,
            Ui.Dim("Open the phone app on the same Wi-Fi and tap this PC's name. A card appears here for the code the phone shows. If the phone does not find this PC, enter the address by hand."),
            Ui.Btn("Enter the address by hand", () => Hub.OpenWeb("/gm-hub#access")),
            Ui.Choice("Kind of access", kinds, kind, v => { kind = v; Draw(); }),
            Ui.Row(8, Field("label", "What is it for?").Grow(), Btn("Create", () => Run(async () =>
            {
                var t = await hub.Api("tokens", "POST", new { kind, label = Val("label") }); made = t["url"].Exists ? t["url"].Text : t["token"].Text; madeKind = kind; Clear("label"); await Load();
            }), () => !Empty("label"))),
            made.Length == 0 ? null : Ui.Col(8, Ui.Strong("Copy this now. It is shown only once.").With(t => t.Foreground = Theme.Get("Amber")), Copyable(made),
                Ui.Row(8, Ui.Btn("Copy", () => Hub.Copy(made), Kind.Primary), madeKind == "calendar" ? Ui.Btn("Open in my calendar app", () => Hub.Open(made.Replace("https:", "webcal:").Replace("http:", "webcal:"))) : null, Ui.Btn("Hide it", () => { made = ""; Draw(); })),
                madeKind == "calendar" ? Ui.Dim("In Google Calendar, choose Other calendars, then From URL.") : null));
        UIElement has = Ui.Card("What has access", null, [tokens.Count == 0 ? Ui.Dim("Nothing yet.") : null, .. tokens.Select(t => Ui.Entry(t["label"].Text, Describe(t), "",
            Ui.Btn("Revoke", () => hub.Ask($"Revoke {t["label"].Text}? Whatever uses it stops working at once.", "Revoke", async () => { await hub.Api($"tokens/{t["id"].Int}", "DELETE"); await Load(); }), small: true)))]);
        UIElement take = Ui.Card("Take your data with you", null, Ui.Cols(4, 8, exports.Select(x => { var b = Ui.Btn(x.Item2, () => hub.SaveAs(x.Item3, () => hub.Download(x.Item1))).Tip("Saves " + x.Item3); b.HorizontalAlignment = HorizontalAlignment.Stretch; return b; })));
        UIElement assistants = Ui.Card("Connect Claude or ChatGPT", null,
            Ui.Text("Assistants that accept a header, such as Claude Code on this PC, use a “read and change” token with this address:"), Ui.Row(8, Copyable(mcp).Grow(), Ui.Btn("Copy", () => Hub.Copy(mcp))),
            Ui.Dim("Assistants that take only an address must be able to reach it, so that works once Open Manager is on the web. Anyone who has a private address can use it, so treat it like a password."));
        UIElement?[] reader = claude["on"].Bool
            ? [Ui.Text("Key saved. Only a message you choose to send to Claude shares context with Anthropic. Each request uses your paid API account."), Ui.Btn("Turn off and delete the key", () => hub.Ask("Turn this off and delete the key?", "Turn off", async () => { await hub.Api("coach/key", "DELETE"); await Load(); }))]
            : claude["available"].Bool && claude["requires_consent"].Bool
            ? [Ui.Text("Save your encrypted API key to offer a separate Claude button in Coach. Each use asks before sharing your message, the last six messages, coach settings and plan names with Anthropic. Your API account is billed."), Ui.Labeled("Claude API key", key),
               Ui.Btn("Save key", () => { if (key.Password.Length > 0) Run(async () => { try { await hub.Api("coach/key", "PUT", new { key = key.Password }); } finally { key.Clear(); } hub.Say("Key saved. The built-in coach remains the default."); await Load(); }); }, Kind.Primary)]
            : [Ui.Dim("The coach works without this. The Windows app does not include the optional part that lets Claude read freer wording.")];
        return Page("Access and exports", Ui.Row(16, give.Grow(), has.Grow()), take, Ui.Row(16, assistants.Grow(), ((UIElement)Ui.Card("Optional Claude API key", null, reader)).Grow()));
    }
}

sealed class SettingsPage : Section
{
    public override Task Load() => hub.Load("account");
    private static void Pick(Action set) { set(); Prefs.Now.Save(); Theme.Apply(); }
    public override FrameworkElement Build()
    {
        var swatches = Theme.Tones.Keys.Select(id =>
        {
            var c = Theme.Brushes(id, Theme.Dark); var on = Prefs.Now.Palette == id; var name = char.ToUpper(id[0]) + id[1..];
            var picture = new Border { Height = 58, CornerRadius = new(7), Background = c["Detail"], Child = Ui.Row(0, new Border { Width = 26, Background = c["Sidebar"], CornerRadius = new(7, 0, 0, 7) }, Ui.Col(6, new Border { Height = 8, CornerRadius = new(3), Background = c["Accent"] }, new Border { Height = 18, CornerRadius = new(4), Background = c["Card"] }).With(x => x.Margin = new(10)).Grow()) };
            var b = Ui.Bare(Ui.Col(6, picture, Ui.Text(name, 13, weight: on ? FontWeights.SemiBold : null)), () => Pick(() => Prefs.Now.Palette = id)).Name(name + (on ? ", selected" : ""));
            b.HorizontalContentAlignment = HorizontalAlignment.Stretch; b.Padding = new(7); b.BorderThickness = new(on ? 2 : 1); b.BorderBrush = on ? Theme.Get("Accent") : Theme.Faint("Border", 0.7); return b;
        });
        var a = hub["account"];
        var android = Path.Combine(AppContext.BaseDirectory, "Android");
        return Page("Settings",
            Ui.Card("Color", null, Ui.Cols(5, 10, swatches)),
            Ui.Card("Appearance", null, Ui.Segment([("system", "Same as Windows"), ("light", "Light"), ("dark", "Dark")], Prefs.Now.Appearance, v => Pick(() => Prefs.Now.Appearance = v)).Wide(380).Start()),
            Ui.Card("Speediance account", null, hub.Loaded("account") ? Ui.Dim(a["connected"].Bool ? $"Signed in. Weights are in {a["unit"].Text}, as in your Speediance account." : "You are not signed in.") : null, a["connected"].Bool ? Ui.Btn("Account and units on the web", () => Hub.OpenWeb("/settings")) : Ui.SignIn()),
            Ui.Card("Your data", "Everything Open GM keeps is in one folder on this PC.", Ui.Row(8, Ui.Btn("Open the folder", () => { Directory.CreateDirectory(Prefs.Folder); Hub.Open(Prefs.Folder); }), Ui.Btn("Open the server log", () => { if (File.Exists(Server.LogFile)) Hub.Open(Server.LogFile); else hub.Say("There is no log yet."); }))),
            File.Exists(Path.Combine(android, "Setup.txt")) ? Ui.Card("Android setup", "Use Open GM Helper on your Gym Monster and Open GM Voice on your Android phone.",
                Ui.Row(8, Ui.Btn("Setup instructions", () => Hub.Open(Path.Combine(android, "Setup.txt"))),
                    Ui.Btn("Open Android files", () => Hub.Open(android)))) : null,
            Ui.Dim($"Open GM {typeof(Shell).Assembly.GetName().Version?.ToString(3)} for Windows. Not made or endorsed by Speediance."));
    }
}
