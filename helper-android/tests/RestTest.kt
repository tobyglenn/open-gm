import com.opengm.helper.*
import com.opengm.helper.Target
import org.json.JSONArray
import org.json.JSONObject

/** A pretend rest page: a countdown and one button, which may ignore clicks or touches. */
private class RestMachine(spec: JSONObject, var label: String = "End Rest") : MachineUi {
    val reader = ScreenReader(spec)
    var resting = true; var clicks = 0; var taps = 0; var woken = 0
    var clickWorks = true; var tapWorks = true
    var extra = listOf<UiNode>()
    private fun n(t: String, x: Double, y: Double, click: Boolean, w: Double = .2, h: Double = .05) = UiNode("", t, "", click, false, x - w / 2, y - h / 2, x + w / 2, y + h / 2, t)
    override fun nodes() = extra + if (resting) listOf(n("Rest\nEnd Rest", .5, .5, true, 1.0, 1.0), n("Rest", .5, .2, false), n("0:45", .5, .4, false), n("+15s", .3, .8, true), n(label, .6, .8, true))
        else listOf(n("Barbell Bench Press", .5, .1, false), n("Skip", .5, .8, true))
    override fun press(target: Target): Boolean { clicks++; if (clickWorks) resting = false; return true }
    override fun tapAt(x: Double, y: Double): Boolean { taps++; if (tapWorks) resting = false; return true }
    override fun fallback(action: String) = false
    override fun observe(nodes: List<UiNode>) = reader.read(nodes, emptySet())
    override fun sleep(ms: Long) = Unit
    override fun wake() { woken++ }
}

fun restChecks(spec: JSONObject, check: (Boolean, String) -> Unit) {
    fun fresh() = JSONObject(spec.toString())
    fun button(label: String) = RestMachine(fresh(), label).let { it.reader.restButton(it.nodes())?.label }
    for (l in listOf("End Rest", "END REST", "End rest 45s", "End Rest (0:45)", "End Rest\n0:45", "0:45\nEnd rest", "Skip Rest", "End Rest ›")) check(button(l) == l, "'$l' ends a rest, and the whole page never counts as the button")
    for (l in listOf("Rest", "Skip", "Auto Skip Rest", "End Workout", "Rest time", "Next", "Send Rest Data", "TURN ON", "Restart")) check(button(l) == null, "'$l' is not End rest")
    RestMachine(fresh()).let { it.resting = false; check(it.reader.restButton(it.nodes()) == null && it.reader.restLikeButtons(it.nodes()).isEmpty(), "a set is not a rest") }

    // Another language: noticed, then taught by its words, never by its place.
    RestMachine(fresh(), "Pause beenden 0:30").let { m ->
        check(m.reader.restButton(m.nodes()) == null && "pause beenden 0:30" in m.reader.restLikeButtons(m.nodes()), "an unknown rest button is named: ${m.reader.restLikeButtons(m.nodes())}")
        val s = m.reader.teach("end_rest", false, .6, .8, m.nodes())
        check(s != null && !s.has("tap") && m.reader.restButton(m.nodes())?.label == "Pause beenden 0:30", "taught by its words: $s")
        m.resting = false
        check(m.reader.restButton(m.nodes()) == null, "a taught End rest is not pressed where it is not shown")
        check(m.reader.teach("end_rest", false, .5, .4, m.nodes()) == null, "an empty spot cannot be taught as End rest")
    }
    RestMachine(fresh(), "TURN ON").let { check(it.reader.teach("end_rest", false, .6, .8, it.nodes()) == null, "the weight button cannot be taught as End rest") }

    // Texts as a real Gym Monster 2S showed them on Speediance 3.17.
    fun page(vararg labels: String) = labels.map { UiNode("", it, "", true, false, .0, .0, 1.0, 1.0) }
    val totals = "5016.5\nlbs\nVolume\n16.99\nkj\nOutput\n157\nkcal\nCalories\n00:17:40\nDuration\n"
    val reader = ScreenReader(fresh())
    reader.read(page(totals + "Reps\nL\n1.16\nm/s\nR\n—\nm/s\n7\n13\nL\n50\nR\n38\nREAL-TIME WEIGHT (LB)", "Seated Row\n1\n / \n2\n Sets", "TURN OFF"), emptySet()).let {
        check(it.workout == WorkoutReading("Seated Row", 1, 2, 7, 13, 5016.5, 16.99, 157.0, 1060), "a set is read: ${it.workout}")
        check(it.page == null && it.sameAs(it.copy(workout = it.workout!!.copy(seconds = 1061))) && !it.sameAs(it.copy(workout = it.workout!!.copy(reps = 8))), "a rep is news, a second is not")
    }
    reader.read(page(totals + "BILATERAL WEIGHT (LB)\nTURN ON\nUpcoming Movement\nBarbell Curl", "End Rest\nEnd Rest").map { if (it.label.startsWith("End")) UiNode("", it.desc, "", true, false, .77, .75, .93, .78) else it }, emptySet()).let {
        check(it.page == "rest" && it.workout?.next == "Barbell Curl" && it.workout?.reps == null && it.workout?.volume == 5016.5, "a rest names what is next: ${it.page} ${it.workout}")
    }
    check(WorkoutReading.of(page("Volume", "Duration", "Free Lift", "1 / 2 Sets")) == null, "nothing is made up")
    check(WorkoutReading.of(page("—\nlbs\nVolume\n1,250\nkj\nOutput\n--:--\nDuration\nReps\n—\nm/s\n4")).let { it?.volume == null && it?.output == 1250.0 && it?.seconds == null && it?.reps == 4 && it.repsTarget == null }, "missing values stay missing")

    fun executor(m: RestMachine) = CommandExecutor({ m.reader }, m) { AutoExtraWeightConfig() }
    RestMachine(fresh()).let { m ->
        val r = executor(m).run("end_rest", JSONObject()) { true }
        check(r.ok && r.confirmed == true && m.clicks == 1 && m.taps == 0 && m.woken == 0, "End rest pressed once without waking the screen: ${r.reason}")
        check(executor(m).run("end_rest", JSONObject()) { true }.reason == "control_not_found" && m.clicks == 1, "nothing pressed without a rest")
    }
    RestMachine(fresh()).let { m -> check(executor(m).run("end_rest", JSONObject()) { false }.reason == "cancelled" && m.clicks == 0, "turned off means no press") }
    RestMachine(fresh()).let { m -> val x = executor(m); x.beginScan(); check(x.run("end_rest", JSONObject()) { true }.reason == "busy" && m.clicks == 0, "waits for a scan") }

    // The same loop the service runs.
    fun play(m: RestMachine, a: AutoSkipRest, clock: LongArray, ms: Long) {
        val x = executor(m)
        val end = clock[0] + ms
        while (clock[0] < end) {
            if (a.look(m.reader.restButton(m.nodes()) != null) == AutoSkipRest.Step.PRESS) { x.run("end_rest", JSONObject().put("touch", a.tries > 0)) { true }; a.pressed() }
            clock[0] += 100
        }
    }
    RestMachine(fresh()).let { m ->
        val clock = longArrayOf(1000); val a = AutoSkipRest { clock[0] }
        play(m, a, clock, 500); check(m.clicks == 0, "a page still sliding in is not pressed")
        play(m, a, clock, 1000); check(m.clicks == 1 && !m.resting && a.skipped == 1 && !a.stuck, "one rest, one press")
        for (i in 2..4) { m.resting = true; play(m, a, clock, 1500) }
        check(m.clicks == 4 && a.skipped == 4, "every rest is ended: ${m.clicks} ${a.skipped}")
    }
    RestMachine(fresh()).let { m ->
        m.clickWorks = false
        val clock = longArrayOf(1000); val a = AutoSkipRest { clock[0] }
        play(m, a, clock, 10_000); check(m.clicks == 1 && m.taps == 1 && a.skipped == 1, "the second try is a touch")
        m.tapWorks = false; m.resting = true
        play(m, a, clock, 60_000); check(m.clicks == 2 && m.taps == 2 && a.stuck && a.skipped == 1, "gives up after two presses: ${m.clicks} ${m.taps}")
        m.resting = false; play(m, a, clock, 500); m.clickWorks = true; m.resting = true; play(m, a, clock, 1500)
        check(!m.resting && !a.stuck, "works again on the next rest")
    }
    AutoSkipRest { 5 }.let { a -> a.look(true); a.pressed(); a.look(null); check(a.skipped == 0 && a.tries == 0, "leaving Speediance is not a skipped rest") }
    AutoSkipRest { 5 }.let { a -> a.notice(listOf("x")); check(a.toJson(false).getJSONArray("unknown_buttons").length() == 0 && a.toJson(true).getJSONArray("unknown_buttons").length() == 1, "reported only while on") }
}
