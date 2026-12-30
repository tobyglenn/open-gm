import com.opengm.helper.*
import org.json.JSONObject

fun stickChecks(spec: JSONObject, test: (Boolean, String) -> Unit) {
    val auto = StickDetection()
    test(!auto.shouldOpen("A", false, 0) && !auto.shouldOpen("A", false, 3000), "USB chooser gets first chance")
    test(auto.shouldOpen("A", false, 4500) && !auto.shouldOpen("A", false, 99000), "no repeat after USB denial")
    test(auto.shouldOpen("A", true, 99100) && !auto.shouldOpen("A", true, 99200), "late USB grant attaches once")
    test(auto.shouldOpen("B", true, 99300), "new USB port connects immediately with grant")
    auto.clear()
    test(auto.shouldOpen("B", true, 99400), "same port can reconnect after unplug")
    // The machine sleeps, the USB link breaks, and the Stick is still plugged in under the same name.
    val sleeper = StickDetection()
    test(sleeper.shouldOpen("A", true, 0), "Stick opens")
    sleeper.granted()
    test(sleeper.shouldOpen("A", true, 3_600_000), "Stick comes back after the machine slept, without unplugging")
    test(!sleeper.shouldOpen("A", true, 3_601_000) && sleeper.shouldOpen("A", true, 3_606_000), "Stick retries after a pause")
    test(!sleeper.shouldOpen("A", true, 9_000_000, awake = false), "Stick is left alone while the machine sleeps")
    var tries = 0
    for (t in 9_000_000L until 9_600_000L step 1500) if (sleeper.shouldOpen("A", true, t)) tries++
    test(tries in 15..25, "a broken Stick is retried ever more slowly, $tries times in ten minutes")
    sleeper.woke()
    test(sleeper.shouldOpen("A", true, 9_600_001), "waking the machine retries at once")
    val denied = StickDetection()
    denied.shouldOpen("A", false, 0); denied.shouldOpen("A", false, 5000); denied.woke()
    test(!denied.shouldOpen("A", false, 99_000), "waking never repeats a refused USB question")
    val protocol = StickProtocol()
    val first = protocol.heartbeat(10, null)
    val session = first.split(' ')[1]
    val received = mutableListOf<StickProtocol.Request>()
    fun feed(s: String, now: Long) {
        val bytes = s.toByteArray()
        protocol.receive(bytes, bytes.size, now, received::add)
    }
    fun send(tick: Int, verb: String, now: Long) = feed("DO $session $tick $verb\n", now)
    val lift = JSONObject().put("mode", "free_lift").put("weight_on", false)
    val fail = JSONObject().put("ok", false).put("confirmed", true)
    val sent = JSONObject().put("ok", true)
    val success = JSONObject().put("ok", true).put("confirmed", true)
    test(first == "GM1 $session 1 ?\n" && session.matches(Regex("[0-9a-f]{16}")), "Stick heartbeat and unknown state")
    feed("DO $session 1 turn_on\r\n", 11)
    feed("x".repeat(81) + "DO $session 1 turn_on\n", 12)
    feed("DO other 1 turn_on\n", 13)
    feed("DO $session 1 tu\u0000rn_on\n", 14)
    send(2, "turn_on", 15)
    test(received.isEmpty(), "Stick rejects malformed, overlong, future and wrong session")
    test(protocol.diagnostics(15).isNull("link") && protocol.diagnostics(15).isNull("battery"), "older Stick software reports no link history or battery")
    feed("BATTERY 41 1\nBATTERY 101 0\nBATTERY 5\nBATTERY 5 2\nBATTERY -5 0\n", 15)
    test(protocol.diagnostics(15).getJSONObject("battery").let { it.getInt("percent") == 41 && it.getBoolean("charging") }, "Stick battery level")
    feed("VERSION 1.x\nVERSION 1.2\nVERSION 1.2.3\n", 15)
    test(protocol.diagnostics(15).getString("software") == "1.2", "Stick software version")
    test(protocol.diagnostics(15).isNull("supply_mv"), "older Stick software reports no supply")
    feed("SUPPLY 4980\nSUPPLY -1\nSUPPLY 4980 1\n", 15)
    test(protocol.diagnostics(15).getInt("supply_mv") == 4980, "Stick reports the port's voltage")
    feed("LINK 2 1 3 3900 3\nLINK 9 9\nLINK -1 0 0 0 0\nLINK 9999999999 0 0 0 0\n", 15)
    test(protocol.diagnostics(15).getJSONObject("link").let { it.getInt("reconnects") == 2 && it.getInt("restarts") == 1 &&
        it.getInt("power_losses") == 3 && it.getInt("battery_mv") == 3900 && it.getInt("started_by") == 3 } && received.isEmpty(),
        "Stick reports its USB history and never as a command")
    send(1, "turn_on", 16)
    test(received.single().body == null, "Stick rejects turn-on from unknown state")
    val second = protocol.heartbeat(760, false)
    test(second == "GM1 $session 2 off\n", "Stick reports unloaded")
    feed("DO $session 2 tur", 761)
    feed("n_on\nDO $session 2 turn_on\nDO $session 1 turn_off\n", 762)
    val load = received.last()
    test(received.size == 2 && load.action == "turn_on", "Stick accepts split command once and drops replay")
    test(load.permits(lift) && !load.permits(JSONObject()) &&
        !load.permits(JSONObject().put("mode", "idle").put("weight_on", false)) &&
        !load.permits(JSONObject().put("mode", "free_lift").put("weight_on", true)) &&
        !load.permits(JSONObject().put("mode", "guided").put("page", "home").put("weight_on", false)),
        "Stick load requires known workout with weight off")
    test(load.ack(null) == "ACK $session 2 fail\n" && load.ack(fail) == "ACK $session 2 fail\n" &&
        load.ack(sent) == "ACK $session 2 check\n" && load.ack(success) == "ACK $session 2 ok\n", "Stick confirmation distinct from sent")
    test(protocol.heartbeat(1510, true).endsWith(" 3 on\n"), "Stick reports loaded")
    send(3, "turn_off", 3511)
    test(received.size == 2, "Stick ignores expired tick")
    var tick = 3
    fun command(verb: String): StickProtocol.Request {
        val now = 4000L + ++tick * 750
        protocol.heartbeat(now, false)
        send(tick, verb, now + 1)
        return received.last()
    }
    for (bad in listOf("tap", "set_500", "set_0", "set_6", "set_05", "set_+5", "mode_skiing", "ring_double_press", "toggle", "add_3", "add_05", "add_0", "add_green", "extra_35", "extra_+5", "remove_25", "set_155", "level_2", "spotter_medium"))
        test(command(bad).body == null, "Stick rejects $bad")
    for (v in listOf("pause", "resume", "skip_step", "next_screen", "previous_screen", "more_time_15s", "flip_screen",
        "continue_training", "set_barbell", "set_dumbbell", "turn_on", "turn_off", "turn_left", "turn_right")) test(command(v).action == v, "Stick maps $v")
    fun params(verb: String) = JSONObject(command(verb).body!!).getJSONObject("params")
    for (n in 5..150 step 5) test(params("set_$n").let { it.getInt("weight") == n && it.getString("unit") == "lbs" }, "Stick sets $n lbs")
    test(params("mode_chain").getString("mode") == "chain" && params("spotter_low").getString("level") == "low", "Stick mode and assistance")
    for (n in listOf(1, 2, 5, 10, 15, 20)) {
        for (prefix in listOf("add", "remove")) {
            val verb = "${prefix}_$n"
            test(command(verb).action == "${prefix}_weight" && params(verb).let {
                it.getInt("delta") == n && it.getString("unit") == "lbs" }, "Stick $verb in pounds")
        }
    }
    fun workout(mode: String, loaded: Boolean? = false) = JSONObject().put("mode", mode).put("weight_on", loaded)
    for (n in 5..30 step 5) {
        val request = command("extra_$n")
        test(request.action == "set_extra_weight" && params("extra_$n").getInt("weight") == n &&
            !request.permits(lift) && request.permits(workout("free_lift").put("resistance_mode", "chain")) &&
            request.permits(workout("guided").put("resistance_mode", "eccentric")), "Stick sets $n extra lbs in supported modes")
    }
    for (colour in listOf("blue", "pink", "yellow")) {
        for (prefix in listOf("add", "remove")) {
            val verb = "${prefix}_$colour"
            val req = command(verb)
            test(req.action == "${prefix}_band" && params(verb).getJSONArray("bands").getString(0) == colour &&
                req.permits(workout("pilates")) && !req.permits(lift) && !req.permits(workout("pilates", true)),
                "Stick $verb in Pilates with resistance off")
        }
    }
    test(command("bands_clear").action == "remove_all_bands", "Stick clears Pilates bands")
    test(params("mode_constant_speed").getString("mode") == "constant_speed" && params("spotter_zero").getString("level") == "zero", "Stick constant speed and zero assistance")
    for ((verb, action) in listOf("level_up" to "add_levels", "level_down" to "remove_levels")) {
        val req = command(verb)
        test(req.action == action && params(verb).getInt("delta") == 1 && req.permits(workout("rowing")) &&
            !req.permits(workout("rowing", null)) && !req.permits(lift), "Stick $verb in rowing with resistance off")
    }
    val adjustment = command("add_10")
    test(!adjustment.permits(workout("free_lift", null)) && !adjustment.permits(workout("free_lift", true)) &&
        !adjustment.permits(workout("pilates")) && adjustment.permits(lift), "Stick refuses invalid weight adjustments")
    val loadedAt = 4000L + ++tick * 750
    protocol.heartbeat(loadedAt, true)
    send(tick, "set_150", loadedAt + 1)
    test(received.last().body == null, "Stick cannot adjust based on a loaded heartbeat")
    val beforeDiagnostics = received.size
    feed("HEARD turn the weigh", 100000)
    feed("ts on\nREADY 6416 167/167 9\n", 100002)
    val status = protocol.diagnostics(100502)
    test(status.getBoolean("connected") && status.getInt("peak") == 6416 && status.getInt("registered") == 167 &&
        status.getInt("total") == 167 && status.getInt("cycles") == 9 &&
        status.getString("heard") == "turn the weights on" && status.getLong("age_ms") == 500L, "Stick reports transient diagnostic values")
    feed("READY 65535 1/2 1\nREADY 1 3/2 1\nREADY 1 1/1 9999999999\nHEARD DO $session 4 turn_on\nHEARD foo!\n", 100503)
    feed("HEARD ${"x".repeat(49)}\nHEARD unsafe\r\nHEARD   \n", 100504)
    test(received.size == beforeDiagnostics && protocol.diagnostics(100505).let {
        it.getInt("peak") == 6416 && it.getString("heard") == "turn the weights on" }, "Stick ignores malformed diagnostics without invoking commands")
    test(protocol.diagnostics(103502).isNull("peak") && protocol.diagnostics(112002).let {
        it.isNull("heard") && it.isNull("age_ms") }, "Stick expires stale meter and last phrase")
    val machine = FakeMachine(spec)
    val executor = CommandExecutor({ machine.reader }, machine) { AutoExtraWeightConfig() }
    fun run(verb: String, live: () -> Boolean = { true }): CommandResult {
        val body = JSONObject(command(verb).body!!)
        return executor.run(body.getString("action"), body.getJSONObject("params"), live)
    }
    test(!run("turn_on") { false }.ok && machine.presses == 0, "Detached USB cannot engage resistance")
    test(run("add_5").confirmed == true && machine.weight == 30.0, "Stick add five pounds on simulated machine")
    test(run("remove_5").confirmed == true && machine.weight == 25.0, "Stick remove five pounds on simulated machine")
    test(run("turn_on").confirmed == true && machine.on && run("turn_off").confirmed == true && !machine.on, "Stick load and release on simulated machine")
}
