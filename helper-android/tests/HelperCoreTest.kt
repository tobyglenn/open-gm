import com.opengm.helper.*
import com.opengm.helper.Target
import com.opengm.link.LinkProtocol
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.abs

/** A pretend Speediance screen: real controls, a loaded weight, and optional faults. */
class FakeMachine(selectors: JSONObject) : MachineUi {
    val reader = ScreenReader(selectors)
    var on = false
    var weight = 25.0
    var extra = 0.0
    var level = 3
    var step = 5.0
    var mode = "standard"
    var screen = "free_lift"
    var front = true
    var stuck = false
    var presses = 0
    var bands = mutableListOf<String>()
    var onSleep: () -> Unit = {}

    private fun n(text: String, x: Double, y: Double, click: Boolean = false, selected: Boolean = false, desc: String = "", id: String = "") =
        UiNode(text, desc, id, click, selected, x - .03, y - .03, x + .03, y + .03, text.ifEmpty { desc })

    override fun nodes(): List<UiNode>? = if (!front) null else buildList {
        add(n("Bench Press", .5, .1))
        when (screen) {
            "rowing" -> { add(n("Rowing", .1, .1)); add(n("-", .4, .5, true)); add(n("$level", .5, .5)); add(n("+", .6, .5, true)) }
            "pilates" -> { add(n("Pilates", .1, .1)); for (c in listOf("yellow", "pink", "blue")) { add(n("", .2, .3, true, desc = "Add $c")); add(n("", .3, .3, true, desc = "Remove $c")) }; add(n("Remove all", .5, .8, true)) }
            else -> {
                add(n("Free Lift", .1, .1)); add(n(if (on) "Turn Off" else "Turn On", .5, .8, true))
                add(n("-", .4, .5, true)); add(n(fmt(weight), .5, .5)); add(n("lbs", .5, .58)); add(n("+", .6, .5, true))
                for ((i, m) in listOf("Standard", "Chain", "Eccentric").withIndex()) add(n(m, .2 + i * .1, .9, true, mode == m.lowercase()))
                if (mode != "standard") { add(n("", .4, .7, true, desc = "Decrease extra weight")); add(n(fmt(extra), .5, .7)); add(n("", .6, .7, true, desc = "Increase extra weight")) }
            }
        }
    }
    private fun fmt(v: Double) = if (v == Math.rint(v)) v.toInt().toString() else v.toString()
    override fun press(target: Target): Boolean {
        presses++
        if (stuck) return true
        when (val k = target.node?.ref) {
            "+" -> if (screen == "rowing") level++ else weight += step
            "-" -> if (screen == "rowing") level-- else weight -= step
            "Increase extra weight" -> extra += 1
            "Decrease extra weight" -> extra -= 1
            "Turn On" -> on = true
            "Turn Off" -> on = false
            "Standard", "Chain", "Eccentric" -> mode = (k as String).lowercase()
            "Remove all" -> bands.clear()
            is String -> if (k.startsWith("Add ")) bands += k.drop(4) else if (k.startsWith("Remove ")) bands -= k.drop(7)
        }
        return true
    }
    override fun fallback(action: String) = false
    override fun observe(nodes: List<UiNode>) = reader.read(nodes, setOf("Bench Press"))
    override fun sleep(ms: Long) = onSleep()
}

fun main(args: Array<String>) {
    val repo = File(args[0])
    val spec = File(repo, "helper-android/assets/selectors.json").readText()
    var failures = 0
    var checks = 0
    fun check(ok: Boolean, what: String) { checks++; if (!ok) { failures++; println("FAIL $what") } }
    fun p(vararg kv: Pair<String, Any>) = JSONObject().apply { kv.forEach { put(it.first, it.second) } }
    var auto = AutoExtraWeightConfig()
    fun machine(set: FakeMachine.() -> Unit = {}) = FakeMachine(JSONObject(spec)).apply(set).let { m -> m to CommandExecutor({ m.reader }, m) { auto } }

    machine().let { (m, x) ->
        val o = m.observe(m.nodes()!!)
        check(o.weight == 25.0 && o.unit == "lbs" && o.weightOn == false && o.mode == "free_lift" && o.exerciseName == "Bench Press" && o.resistanceMode == "standard", "read screen: $o")
        check(o.extraWeight == null && o.powerWatts == null && o.rowingLevel == null, "unreadable values stay null: $o")
        val r = x.run("turn_on", p())
        check(r.ok && r.confirmed == true && m.on, "turn on")
        check(x.run("turn_on", p()).reason == "already" && m.presses == 1, "turn on twice presses once")
        check(x.run("add_weight", p("delta" to 10, "unit" to "lbs")).let { it.ok && it.reason == "done" } && m.weight == 35.0, "add 10: ${m.weight}")
        check(x.run("change_weight", p("from_weight" to 35, "to_weight" to 20, "unit" to "lbs")).ok && m.weight == 20.0, "change to 20: ${m.weight}")
        check(x.run("set_weight", p("weight" to 43, "unit" to "lbs")).let { it.ok && it.reason == "nearest" && it.detail == "40 lbs" } && m.weight == 40.0, "43 settles on lighter 40: ${m.weight}")
        check(x.run("set_weight", p("weight" to 25, "unit" to "kg")).ok && m.weight == 55.0, "25 kg on a lbs screen: ${m.weight}")
        val before = m.presses
        check(x.run("set_weight", p("weight" to 400, "unit" to "lbs")).reason == "over_limit" && m.presses == before, "limit")
        check(x.run("set_mode", p("mode" to "chain")).confirmed == true && m.mode == "chain", "chain")
        check(x.run("set_extra_weight", p("weight" to 7, "unit" to "lbs")).ok && m.extra == 7.0, "extra weight ${m.extra}")
        auto = AutoExtraWeightConfig(enabled = true, targetPct = 20.0, barbellMin = 2.0)
        check(x.run("set_weight", p("weight" to 50, "unit" to "lbs")).ok && m.extra == 10.0, "auto extra weight ${m.extra}")
        auto = AutoExtraWeightConfig()
        check(x.run("turn_left", p()).let { !it.ok && it.reason == "control_not_found" }, "missing control is a failure")
        check(x.run("set_assistance", p("level" to "low")).let { !it.ok }, "missing assistance is a failure")
    }
    machine { stuck = true }.let { (m, x) ->
        check(x.run("turn_on", p()).let { !it.ok && it.reason == "no_change" }, "ignored press reported")
        check(x.run("add_weight", p("delta" to 5)).let { !it.ok && it.reason == "no_change" } && m.presses == 2, "stuck weight stops after one press")
    }
    machine { front = false }.let { (_, x) -> check(x.run("turn_on", p()).reason == "speediance_not_in_front", "other app in front") }
    machine().let { (m, x) ->
        check(!x.cancel().ok, "nothing to cancel")
        m.step = 1.0
        var asleep = 0
        val real = m.weight
        val slow = object : MachineUi by m { override fun press(target: Target): Boolean { if (++asleep == 4) x2!!.cancel(); return m.press(target) } }
        x2 = CommandExecutor({ m.reader }, slow) { auto }
        val r = x2!!.run("set_weight", p("weight" to 60, "unit" to "lbs"))
        check(r.reason == "cancelled" && m.weight == real + 4, "cancel mid-way at ${m.weight} ${r.reason}")
    }
    machine { screen = "rowing" }.let { (m, x) ->
        check(m.observe(m.nodes()!!).let { it.mode == "rowing" && it.rowingLevel == 3 && it.weight == null }, "rowing screen")
        check(x.run("add_levels", p("delta" to 2)).ok && m.level == 5, "levels ${m.level}")
        check(x.run("remove_levels", p("delta" to 1)).ok && m.level == 4, "levels down ${m.level}")
        check(x.run("add_weight", p("delta" to 5)).reason == "weight_not_readable", "no weight in rowing")
    }
    machine { screen = "pilates" }.let { (m, x) ->
        check(x.run("add_band", p("bands" to JSONArray(listOf("yellow", "yellow", "blue")))).ok && m.bands == listOf("yellow", "yellow", "blue"), "add bands ${m.bands}")
        check(x.run("remove_band", p("bands" to JSONArray(listOf("yellow")))).ok && m.bands == listOf("yellow", "blue"), "remove band ${m.bands}")
        check(x.run("set_bands", p("bands" to JSONArray(listOf("pink")))).ok && m.bands == listOf("pink"), "set bands ${m.bands}")
        check(!x.run("add_band", p("bands" to JSONArray(listOf("purple")))).ok, "absent colour fails")
    }
    machine().let { (m, x) ->
        check(m.reader.teach("turn_left", false, .5, .1, m.nodes()!!) != null && m.reader.find("turn_left", m.nodes()!!)!!.let { it.node == null && it.x == .5 }, "teach a position")
        check(x.run("turn_left", p()).ok, "taught control is pressed")
        check(m.reader.teach("weight", true, .9, .9, m.nodes()!!) == null, "cannot teach a value where there is no text")
        check(m.reader.teach("exercise_name", true, .5, .1, m.nodes()!!) != null && m.reader.read(m.nodes()!!, emptySet()).exerciseName == "Bench Press", "teach the title")
    }

    scanChecks(repo) { ok, what -> check(ok, what) }

    // Bluetooth link: framing, signature, replay
    val msg = LinkProtocol.request("secret-token", "n1", 1, "POST", "/command", "{\"action\":\"turn_on\",\"é\":\"${"x".repeat(900)}\"}")
    for (size in listOf(20, 182, 509)) {
        val a = LinkProtocol.Assembler()
    check(LinkProtocol.split(ByteArray(2000), 514).all { it.size <= 512 }, "packets fit in a Bluetooth value")
        val packets = LinkProtocol.split(msg, size)
        check(packets.all { it.size <= size } && packets.map { a.add(it) }.last()!!.contentEquals(msg), "framing at $size")
    }
    check(LinkProtocol.open("secret-token", "n1", 0, msg)?.optString("path") == "/command", "signed request accepted")
    check(LinkProtocol.open("secret-token", "n1", 1, msg) == null, "replay refused")
    check(LinkProtocol.open("secret-token", "n2", 0, msg) == null, "other connection refused")
    check(LinkProtocol.open("wrong", "n1", 0, msg) == null, "wrong token refused")
    check(LinkProtocol.open("secret-token", "n1", 0, String(msg).replace("turn_on", "set_all").toByteArray()) == null, "tampering refused")
    check(LinkProtocol.sign("t", "n", 1, "GET", "/state", "") == File(repo, "contracts/link-fixture.txt").readText().trim(), "same signature as iOS")
    println("helper core: ${checks - failures}/$checks passed")
    if (failures > 0) kotlin.system.exitProcess(1)
}
var x2: CommandExecutor? = null
