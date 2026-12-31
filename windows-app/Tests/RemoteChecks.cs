using OpenGM;

/// The rules for commands that change real resistance. Nothing here reaches a machine.
static class RemoteChecks
{
    public static async Task Run(Action<bool, string> check)
    {
        J good = J.Of(new { ok = true, confirmed = true }), bad = J.Of(new { ok = false, reason = "not_ready" });
        async Task<(List<string> Sent, List<(string Text, bool Warns)> Said)> Play(MachineStep[] steps, Func<MachineStep, J>? answer = null)
        {
            var sent = new List<string>(); var said = new List<(string, bool)>();
            await new RemoteCommands().Run(steps, (s, _) => { sent.Add(s.Action); return Task.FromResult(answer?.Invoke(s) ?? good); }, (t, w) => said.Add((t, w)));
            return (sent, said);
        }

        var run = await Play([new("add_weight"), new("set_mode")]);
        check(run.Sent.SequenceEqual(["add_weight", "set_mode"]) && run.Said.All(s => !s.Warns), "Commands did not run in order");
        run = await Play([new("turn_on"), new("turn_off")]);
        check(run.Sent.SequenceEqual(["turn_off"]), "A sentence asking for on and off must only turn off");
        run = await Play([new("add_weight"), new("turn_on")], _ => bad);
        check(run.Sent.SequenceEqual(["add_weight"]) && run.Said.Single() is { Warns: true } w && w.Text.Contains("Remaining commands stopped"), "A failure must stop what follows");
        run = await Play([new("add_weight"), new("turn_off")], s => s.Action == "add_weight" ? bad : good);
        check(run.Sent.SequenceEqual(["add_weight", "turn_off"]), "A failure must not stop turning off");
        run = await Play([new("turn_on")], _ => throw new HubError("Not ready"));
        check(run.Said.SequenceEqual([("Not ready", true)]), "A refused turn on was hidden");

        // Turning off interrupts a command that is still waiting; anything else has to wait.
        var commands = new RemoteCommands(); var wait = new TaskCompletionSource<J>(); var log = new List<string>(); var words = new List<string>();
        Func<bool>? still = null;
        Task<J> Slow(MachineStep s, Func<bool> current) { log.Add(s.Action); if (s.Action != "turn_on") return Task.FromResult(good); still = current; return wait.Task; }
        var first = commands.Run([new("turn_on"), new("add_weight")], Slow, (t, _) => words.Add(t));
        await commands.Run([new("add_weight")], Slow, (t, _) => words.Add(t));
        check(log.SequenceEqual(["turn_on"]) && words.Single().Contains("still in progress"), "A second command ran over the first");
        await commands.Run([new("turn_off")], Slow, (t, _) => words.Add(t));
        check(still?.Invoke() == false, "Turn off did not cancel the waiting command");
        wait.SetResult(good); await first;
        check(log.SequenceEqual(["turn_on", "turn_off"]) && words[^1] == "Weight off." && !commands.Busy, "A cancelled command carried on");

        J State(bool on, bool ready) => J.Of(new { mode = "free_lift", weight_on = on, weight_value = 40, controller_ready = ready });
        check(RemoteCommands.MayTurnOn(State(false, true)), "A ready machine was refused");
        check(!RemoteCommands.MayTurnOn(State(true, true)) && !RemoteCommands.MayTurnOn(State(false, false)), "Turned on without being off and ready");
        check(!RemoteCommands.MayTurnOn(J.Of(new { mode = "free_lift", controller_ready = true, weight_value = 40 })) && !RemoteCommands.MayTurnOn(J.Of(new { mode = "free_lift", controller_ready = true, weight_on = false })) && !RemoteCommands.MayTurnOn(J.Of(new { error = "offline" })), "Turned on without knowing the weight");

        check(!RemoteCommands.Confirmed(J.Of(new { ok = true, confirmed = true, reason = "nearest" })) && !RemoteCommands.Confirmed(J.Of(new { ok = true })), "An unconfirmed command counted as done");
        check(RemoteCommands.Describe("add_weight", J.Of(new { ok = true })) == "Add weight sent. Check the machine.", "Unconfirmed wording");
        check(RemoteCommands.Describe("turn_on", J.Of(new { ok = false, reason = "unauthorized" })) == "Turn on: wrong pairing code.", "Refused wording");
        var steps = MachineStep.Read(J.Of(new { actions = new object[] { new { action = "add_weight", @params = new { delta = 10.0, unit = "lbs" } }, new { action = "set_mode", @params = new { mode = "chain" } } } }));
        check(steps.Count == 2 && steps[0].Action == "add_weight" && new J(steps[0].Params as System.Text.Json.Nodes.JsonNode)["delta"].Number == 10, "Understood sentence was not read");
        check(MachineStep.Read(J.Of(new { matched = false })).Count == 0, "Nothing understood must send nothing");
    }
}
