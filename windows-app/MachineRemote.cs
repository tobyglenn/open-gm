using System.Windows;
using System.Windows.Automation;

namespace OpenGM;

/// Controls the Gym Monster from this PC. Weight changes are real, so every press goes through RemoteCommands.
sealed partial class MachinePage
{
    private readonly RemoteCommands commands = new();
    private string said = ""; private bool sayWarns;
    private bool extraOn; private bool? extraRead; private double extraShare = 50;
    private static readonly string[] bandNames = ["yellow", "pink", "blue", "orange", "green", "purple"];

    private void Send(string action, object? parameters = null) => Send([new MachineStep(action, parameters)]);

    private async void Send(IReadOnlyList<MachineStep> steps)
    {
        var target = connectionRevision;
        bool Same() => target == connectionRevision && !connecting && !change;
        try
        {
            await commands.Run(steps, async (step, current) =>
            {
                if (!Same()) throw new OperationCanceledException();
                if (step.Action == "turn_on")
                {
                    // Never use an old screen reading to turn on real resistance.
                    var fresh = await hub.Api("helper/state");
                    if (!Same()) throw new OperationCanceledException();
                    if (!RemoteCommands.MayTurnOn(fresh)) throw new HubError("Check the weight and controller on the machine before turning it on.");
                }
                if (!current()) throw new OperationCanceledException();
                var reply = await hub.Api("helper/command", "POST", new { action = step.Action, @params = step.Params ?? new { } });
                if (!Same()) throw new OperationCanceledException();
                return reply;
            }, (text, warns) => { said = text; sayWarns = warns; Draw(); });
        }
        catch (HubError e) { said = e.Message; sayWarns = true; Draw(); }
        await Look();
    }

    private void RunSentence()
    {
        if (Empty("command")) return;
        var words = Val("command");
        Run(async () =>
        {
            var answer = await hub.Api("voice/parse", "POST", new { utterance = words, mode, wake_word_enabled = false, unit = state["unit"].Text is { Length: > 0 } u ? u : "lbs" });
            var steps = MachineStep.Read(answer);
            if (steps.Count == 0) { said = answer["reason"].Text == "too_many_actions" ? "That is too many commands in one sentence." : "Not understood. Nothing was sent."; sayWarns = true; Draw(); return; }
            Send(steps);
        });
    }

    private UIElement RemoteCard()
    {
        string unit = state["unit"].Text is { Length: > 0 } u ? u : "lbs"; bool on = state["weight_on"].Bool, known = state["weight_on"].Exists && state["weight_value"].Exists;
        bool ready = state["mock"].Bool || state["controller_ready"].Bool;
        System.Windows.Controls.Button Pick(string name, bool chosen, string action, object? parameters = null)
        {
            var b = Ui.Btn(name, () => Send(action, parameters), chosen ? Kind.Primary : Kind.Plain); AutomationProperties.SetItemStatus(b, chosen ? "Selected" : ""); return b;
        }
        Box Line(string name, params IEnumerable<FrameworkElement> buttons) => Ui.Row(8, Ui.Dim(name).Wide(110).Mid(), Ui.Wrap(8, buttons).Grow());
        var turnOn = Ui.Btn("Turn on", () => Send("turn_on"), Kind.Primary); turnOn.IsEnabled = ready;
        return Ui.Card("Control the Gym Monster", null,
            Ui.Text("These buttons change real resistance. Keep the machine's own off control within reach.", color: "Amber"),
            Ui.Wrap(8, new FrameworkElement?[]
            {
                Ui.Btn("−5", () => Send("remove_weight", new { delta = 5, unit })).Name("Remove 5"), Ui.Btn("+5", () => Send("add_weight", new { delta = 5, unit })).Name("Add 5"),
                known && !on ? turnOn : null, Ui.Btn("Turn off", () => Send("turn_off"), Kind.Danger),
            }.OfType<FrameworkElement>()),
            ready && state["touch_ready"].Exists && !state["touch_ready"].Bool && !state["mock"].Bool ? Ui.Text("Touch control is off, so only turning the weight on or off can work.", color: "Amber") : null,
            Ui.Row(8, Field("command", "Add 10 pounds, then switch to chains", enter: RunSentence).Grow(), Btn("Run", RunSentence, () => !Empty("command"))),
            said.Length > 0 ? Ui.Text(said, color: sayWarns ? "Amber" : "Green") : null,
            Line("Accessory", Pick("Barbell", state["implement"].Text == "barbell", "set_barbell"), Pick("Dumbbell", state["implement"].Text == "dumbbell", "set_dumbbell")),
            Line("Resistance", new[] { "standard", "chain", "eccentric" }.Select(m => Pick(RemoteCommands.Words(m), state["resistance_mode"].Text == m, "set_mode", new { mode = m }))),
            Line("Rowing level", Ui.Btn("−1", () => Send("remove_levels", new { delta = 1 })).Name("Rowing level down"), Ui.Btn("+1", () => Send("add_levels", new { delta = 1 })).Name("Rowing level up")),
            Line("Add a band", bandNames.Select(b => (FrameworkElement)Ui.Btn(RemoteCommands.Words(b), () => Send("add_band", new { bands = new[] { b } })).Name($"Add the {b} band")).Append(Ui.Btn("Remove all", () => Send("remove_all_bands")).Name("Remove all bands"))));
    }

    /// Extra weight the machine adds by itself in chain and eccentric mode.
    private UIElement ExtraWeightCard()
    {
        var saved = hub["helper/config"]["auto_extra_weight"];
        if (extraRead == null && hub.Loaded("helper/config"))
        {
            extraRead = true; extraOn = saved["enabled"].Bool; if (saved["target_pct"].Exists) extraShare = saved["target_pct"].Number;
            foreach (var (key, start) in new[] { ("barbell_min", 5.0), ("barbell_max", 30), ("non_barbell_min", 2), ("non_barbell_max", 15) }) Set(key, (saved[key].Exists ? saved[key].Number : start).ToString("0.#"));
        }
        return Ui.Card("Extra weight for chain and eccentric", null,
            Ui.Switch("Set it automatically", extraOn, v => extraOn = v),
            Ui.Labeled("Share of the weight", Ui.Choice("Share of the weight", Enumerable.Range(0, 21).Select(i => ((double)(i * 5), $"{i * 5}%")), Math.Round(extraShare / 5) * 5, v => extraShare = v)),
            Ui.Cols(4, 10, Ui.Labeled("Barbell min", Field("barbell_min", "5")), Ui.Labeled("Barbell max", Field("barbell_max", "30")), Ui.Labeled("Other min", Field("non_barbell_min", "2")), Ui.Labeled("Other max", Field("non_barbell_max", "15"))),
            Ui.Btn("Send to Gym Monster", () => Run(async () =>
            {
                double Of(string key) => J.Typed(Val(key)) is { } n && n >= 0 ? n : throw new HubError("Enter the extra weights as numbers.");
                var config = new { enabled = extraOn, target_pct = extraShare, barbell_min = Of("barbell_min"), barbell_max = Of("barbell_max"), non_barbell_min = Of("non_barbell_min"), non_barbell_max = Of("non_barbell_max") };
                if (config.barbell_min > config.barbell_max || config.non_barbell_min > config.non_barbell_max) throw new HubError("Each minimum has to be below its maximum.");
                var r = await hub.Api("helper/auto-extra-weight", "POST", new { config });
                hub.Say(r["helper_error"].Exists ? "Saved on this PC, but the Gym Monster did not confirm it." : "Extra weight updated.", r["helper_error"].Exists);
            }), Kind.Primary));
    }
}
