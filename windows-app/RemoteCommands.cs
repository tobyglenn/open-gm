namespace OpenGM;

/// One thing the Gym Monster is asked to do.
sealed record MachineStep(string Action, object? Params = null)
{
    /// The steps the server understood in a sentence.
    public static List<MachineStep> Read(J understood) => understood["actions"].List.Where(a => a["action"].Text.Length > 0)
        .Select(a => new MachineStep(a["action"].Text, a["params"].Node)).ToList();
}

/// Sends commands one after another, with the same rules as the Mac app: a failure stops the rest,
/// and turning the weight off is always possible and ends whatever is still running.
sealed class RemoteCommands
{
    private object? pending;
    public bool Busy => pending != null;
    public void Cancel() => pending = null;

    public static bool Confirmed(J r) => r["ok"].Bool && r["confirmed"].Bool && r["reason"].Text != "nearest"
        && !r["detail"].Text.Contains("extra weight unchanged", StringComparison.OrdinalIgnoreCase);

    /// Turning on needs a fresh reading that shows the weight off and the controller ready. Never an old one.
    public static bool MayTurnOn(J state) => state["mode"].Exists && !state["error"].Exists && state["weight_on"].Exists && !state["weight_on"].Bool
        && state["weight_value"].Exists && (state["mock"].Bool || state["controller_ready"].Bool);

    public static string Describe(string action, J r)
    {
        var name = Words(action); string detail = r["detail"].Text, reason = r["reason"].Text;
        if (reason == "opened" && detail.Length > 0) return detail;
        if (!r["ok"].Bool)
            return detail.Length > 0 ? $"{name}: {detail}" : reason == "unauthorized" ? $"{name}: wrong pairing code."
                : $"{name}: {(reason.Length > 0 ? reason.Replace('_', ' ') : r["error"].Text.Length > 0 ? r["error"].Text : "no answer")}";
        if (reason == "nearest") return $"{name}: closest is {detail}";
        if (reason == "already") return $"{name}: already set{(detail.Length > 0 ? $" ({detail})" : "")}";
        if (reason == "counting_down") return $"{name}: releasing…";
        if (!r["confirmed"].Bool) return $"{name} sent. Check the machine.{(detail.Length > 0 ? " " + detail : "")}";
        if (detail.Length > 0) return $"{name}: {detail}";
        return action switch
        {
            "turn_on" => "Weight on.", "turn_off" => "Weight off.", "set_extra_weight" => "Extra weight updated.",
            "add_band" or "remove_band" or "set_bands" or "remove_all_bands" => "Bands updated.",
            "add_weight" or "remove_weight" or "set_weight" or "change_weight" => "Weight updated.",
            "add_levels" or "remove_levels" => "Rowing level updated.",
            "pause" => "Workout paused.", "resume" or "continue_training" => "Workout resumed.",
            _ => $"{name} complete.",
        };
    }

    public static string Words(string action) { var s = action.Replace('_', ' '); return s.Length == 0 ? "Command" : char.ToUpperInvariant(s[0]) + s[1..]; }

    public async Task Run(IReadOnlyList<MachineStep> sequence, Func<MachineStep, Func<bool>, Task<J>> send, Action<string, bool> message)
    {
        var off = sequence.FirstOrDefault(s => s.Action == "turn_off");
        if (pending != null && off == null) { message("A command is still in progress. Turn off is always available.", true); return; }
        // A sentence that asks to turn on and off must never turn on.
        var steps = off != null && (pending != null || sequence.Any(s => s.Action == "turn_on")) ? [off] : sequence;
        var id = new object(); pending = id; var failed = false;
        try
        {
            for (var i = 0; i < steps.Count; i++)
            {
                if (pending != id) return;
                if (failed && steps[i].Action != "turn_off") continue;
                string said;
                try
                {
                    var reply = await send(steps[i], () => pending == id);
                    if (pending != id) return;
                    failed |= !Confirmed(reply); said = Describe(steps[i].Action, reply);
                }
                catch (OperationCanceledException) { return; }
                catch (HubError e) { if (pending != id) return; failed = true; said = e.Message; }
                message(said + (failed && steps.Skip(i + 1).Any(s => s.Action != "turn_off") ? " Remaining commands stopped." : ""), failed);
            }
        }
        finally { if (pending == id) pending = null; }
    }
}
