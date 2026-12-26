package com.opengm.helper

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/** What the executor needs from the device; faked in JVM tests. */
interface MachineUi {
    /** Null when Speediance is not the app in front. */
    fun nodes(): List<UiNode>?
    fun press(target: Target): Boolean
    /** Fallback for [action] that needs no visible control (a key press). */
    fun fallback(action: String): Boolean
    fun observe(nodes: List<UiNode>): Observation
    fun sleep(ms: Long)
    /** Turns a dark screen back on. Speediance switches it off after 15 minutes without a touch. */
    fun wake() {}
    /** Touches a point, given as fractions of the screen. */
    fun tapAt(x: Double, y: Double): Boolean = false
    fun drag(x1: Double, y1: Double, x2: Double, y2: Double, ms: Long): Boolean = false
    /** What a scan learned about the Speediance version on this machine. */
    fun map(): ScreenMap? = null
}

class CommandResult(val ok: Boolean, val action: String, val reason: String, val confirmed: Boolean?, val detail: String = "") {
    fun toJson(): JSONObject = JSONObject().put("ok", ok).put("action", action).put("reason", reason)
        .put("confirmed", confirmed ?: JSONObject.NULL).put("detail", detail)
}

/**
 * Turns one command into presses on the Speediance screen and checks what happened.
 * `ok` is true only when something was really pressed (or was already as asked) and nothing contradicts it;
 * `confirmed` is true when the screen showed the change, and null when that cannot be read.
 */
class CommandExecutor(private val reader: () -> ScreenReader, private val ui: MachineUi, private val autoExtra: () -> AutoExtraWeightConfig) {
    @Volatile private var cancelled = false
    @Volatile private var running = false

    fun cancel(): CommandResult {
        if (!running) return CommandResult(false, "cancel_command", "nothing_to_cancel", null, "No command is running.")
        cancelled = true
        return CommandResult(true, "cancel_command", "cancelled", true)
    }

    @Synchronized
    fun run(action: String, params: JSONObject): CommandResult {
        cancelled = false
        running = true
        try {
            ui.wake()
            val nodes = ui.nodes() ?: return fail(action, "speediance_not_in_front", "Open the Speediance app on the Gym Monster.")
            val before = ui.observe(nodes)
            lift(action, params)?.let { return it }
            return when (action) {
                "turn_on" -> toggle(action, before.weightOn, true)
                "turn_off" -> toggle(action, before.weightOn, false)
                "add_weight" -> weight(action, before, params, +1)
                "remove_weight" -> weight(action, before, params, -1)
                "set_weight", "change_weight" -> weight(action, before, params, 0)
                "set_extra_weight" -> extra(action, params.optDouble("weight", Double.NaN), params.optString("unit"), before)
                "add_levels" -> levels(action, before, params.optInt("delta", 1))
                "remove_levels" -> levels(action, before, -params.optInt("delta", 1))
                "set_mode" -> choose(action, "mode_" + params.optString("mode"), params.optString("mode")) { it.resistanceMode }
                "set_assistance" -> choose(action, "assistance_" + params.optString("level"), params.optString("level")) { it.assistance }
                "set_barbell" -> choose(action, action, "barbell") { it.implement }
                "set_dumbbell" -> choose(action, action, "dumbbell") { it.implement }
                "add_band" -> bands(action, params, "band_add_")
                "remove_band" -> bands(action, params, "band_remove_")
                "set_bands" -> pressOnce(action, "remove_all_bands").let { if (it.ok) bands(action, params, "band_add_") else it }
                else -> pressOnce(action, action)
            }
        } finally {
            running = false
        }
    }

    private fun lift(action: String, params: JSONObject): CommandResult? {
        val c = LiftControl(ui, ui.map() ?: return null, reader().selectors.optDouble("max_weight", 220.0)) { cancelled }
        var page = c.page()
        if (page == null && (action == "turn_on" || action == "open_mode" || action in LiftControl.SETTINGS) && c.openFromHome()) {
            page = c.page()
            // Nobody has seen yet what weight this page is set to, so turning on takes a second go.
            if (page != null && action == "turn_on") return fail(action, "opened", c.describe() + " Turn on again to start.")
        }
        if (page == null) return if (action == "open_mode") fail(action, "wrong_page", "Go to Speediance's home page or Free Lift on the Gym Monster first.") else null
        val result = c.run(action, params, page) ?: return null
        val cfg = autoExtra()
        if (!result.ok || !cfg.enabled || action !in setOf("add_weight", "remove_weight", "set_weight", "change_weight")) return result
        val now = ui.nodes()?.let { ui.observe(it) } ?: return result
        if (now.weight == null || now.extraWeight == null) return result
        val extra = convert(cfg.compute(convert(now.weight, now.unit.orEmpty(), cfg.unit), now.implement ?: "barbell"), cfg.unit, now.unit)
        val e = c.page()?.let { c.run("set_extra_weight", JSONObject().put("weight", Math.rint(extra)).put("unit", now.unit.orEmpty()), it) }
        return CommandResult(true, action, result.reason, result.confirmed, result.detail + if (e?.ok == true) "; extra ${e.detail}" else "; extra weight unchanged: ${e?.detail}")
    }

    private val NAMES = mapOf("skip_step" to "Skip", "next_screen" to "Next", "previous_screen" to "Previous", "more_time_15s" to "15 more seconds", "pause" to "Pause", "resume" to "Resume",
        "flip_screen" to "Flip", "continue_training" to "Continue training", "cancel_turn_off" to "Cancel turn off")
    private fun fail(action: String, reason: String, detail: String) = CommandResult(false, action, reason, false, detail)
    private fun notFound(action: String, key: String) =
        fail(action, "control_not_found", "Speediance has no ${NAMES[key] ?: key.replace('_', ' ')} button on this page. If you can see one, teach it from Mirror.")

    private fun pressKey(action: String, key: String): Boolean {
        val target = ui.nodes()?.let { reader().find(key, it) }
        return if (target != null) ui.press(target) else ui.fallback(action)
    }

    private fun waitFor(ms: Long, done: (Observation) -> Boolean): Boolean {
        var left = ms
        while (left > 0) {
            ui.nodes()?.let { if (done(ui.observe(it))) return true }
            ui.sleep(100)
            left -= 100
        }
        return false
    }

    private fun pressOnce(action: String, key: String): CommandResult =
        if (pressKey(action, key)) CommandResult(true, action, "pressed", null) else notFound(action, key)

    private fun toggle(action: String, current: Boolean?, want: Boolean): CommandResult {
        if (current == want) return CommandResult(true, action, "already", true)
        val button = ui.nodes()?.let { reader().find(action, it) }
        // The fallback key switches the weight over, whichever way it is now, so it is only safe when that is known.
        if (button == null && current == null) return fail(action, "state_unknown", "There is no weight button OpenGM knows on this page, so nothing was pressed. Go to Speediance's home page or Free Lift.")
        if (!(if (button != null) ui.press(button) else ui.fallback(action))) return notFound(action, action)
        if (waitFor(2500) { it.weightOn == want }) return CommandResult(true, action, "done", true)
        val now = ui.nodes().orEmpty()
        if (!want && reader().find("cancel_turn_off", now)?.node != null) return CommandResult(true, action, "counting_down", null)
        return if (current == null || ui.observe(now).weightOn == null) CommandResult(true, action, "pressed", null)
        else fail(action, "no_change", "The button was pressed but the weight did not turn ${if (want) "on" else "off"}.")
    }

    private fun choose(action: String, key: String, want: String, get: (Observation) -> String?): CommandResult {
        val r = pressOnce(action, key)
        if (!r.ok) return r
        if (waitFor(1500) { get(it) == want }) return CommandResult(true, action, "done", true)
        val now = ui.nodes()?.let { get(ui.observe(it)) }
        return if (now == null) r else fail(action, "no_change", "The screen still shows ${now.replace('_', ' ')}.")
    }

    private fun convert(v: Double, from: String, to: String?): Double = when {
        to == null || from.isEmpty() || from == to -> v
        to == "kg" -> v / 2.2046226
        else -> v * 2.2046226
    }

    private fun weight(action: String, before: Observation, params: JSONObject, sign: Int): CommandResult {
        val current = before.weight ?: return fail(action, "weight_not_readable", "The weight is not readable on this screen. Teach the weight display from the mirror.")
        val unit = params.optString("unit")
        val target = if (sign == 0) convert(params.optDouble("to_weight", params.optDouble("weight", Double.NaN)), unit, before.unit)
        else current + sign * convert(params.optDouble("delta", 5.0), unit, before.unit)
        if (target.isNaN()) return fail(action, "missing_weight", "No weight was given.")
        val result = step(action, "weight_plus", "weight_minus", target.coerceAtLeast(0.0), before.unit.orEmpty()) { it.weight }
        val cfg = autoExtra()
        val now = ui.nodes()?.let { ui.observe(it) }
        if (result.ok && cfg.enabled && now?.weight != null && (now.resistanceMode == "chain" || now.resistanceMode == "eccentric")) {
            val e = extra(action, convert(cfg.compute(convert(now.weight, now.unit.orEmpty(), cfg.unit), now.implement ?: "barbell"), cfg.unit, now.unit), now.unit.orEmpty(), now)
            return CommandResult(true, action, result.reason, result.confirmed, result.detail + if (e.ok) "; extra ${e.detail}" else "; extra weight unchanged: ${e.detail}")
        }
        return result
    }

    private fun extra(action: String, value: Double, unit: String, before: Observation): CommandResult {
        if (value.isNaN()) return fail(action, "missing_weight", "No weight was given.")
        if (before.extraWeight == null) return fail(action, "extra_weight_not_readable", "Extra weight is not on this screen. Switch to Chain or Eccentric first, or teach it from the mirror.")
        return step(action, "extra_weight_plus", "extra_weight_minus", convert(value, unit, before.unit), before.unit.orEmpty()) { it.extraWeight }
    }

    private fun levels(action: String, before: Observation, delta: Int): CommandResult {
        val now = before.rowingLevel ?: return fail(action, "level_not_readable", "The rowing level is not readable on this screen.")
        return step(action, "level_plus", "level_minus", (now + delta).coerceAtLeast(1).toDouble(), "") { it.rowingLevel?.toDouble() }
    }

    /** Presses plus or minus until the display shows the target, re-reading after every press. */
    private fun step(action: String, plus: String, minus: String, target: Double, unit: String, get: (Observation) -> Double?): CommandResult {
        fun read() = ui.nodes()?.let { get(ui.observe(it)) }
        fun show(v: Double) = (if (v == Math.rint(v)) v.toLong().toString() else "%.1f".format(v)) + if (unit.isEmpty()) "" else " $unit"
        val limit = reader().selectors.optDouble("max_weight", 220.0).let { if (unit == "kg") it / 2.2046226 else it }
        if (target > limit) return fail(action, "over_limit", "${show(target)} is above the ${show(limit)} limit.")
        var now = read() ?: return fail(action, "not_readable", "The value can no longer be read.")
        if (abs(now - target) < 0.05) return CommandResult(true, action, "already", true, show(now))
        val up = target > now
        repeat(250) {
            if (cancelled) return fail(action, "cancelled", "Stopped at ${show(now)}.")
            if (!pressKey("", if (up) plus else minus)) return notFound(action, if (up) plus else minus)
            var next: Double? = null
            if (!waitFor(1200) { o -> get(o)?.let { v -> (v != now).also { if (it) next = v } } == true })
                return fail(action, "no_change", "Stuck at ${show(now)}; the machine did not accept more.")
            val stepSize = abs(next!! - now)
            if ((next!! > now) != up) return fail(action, "wrong_direction", "The value moved the wrong way; stopped at ${show(next!!)}.")
            now = next!!
            val left = if (up) target - now else now - target
            if (abs(left) < 0.05) return CommandResult(true, action, "done", true, show(now))
            // The machine moves in fixed steps. When the target falls between two, settle on the lighter one.
            if (up && left < 0) {
                val heavy = now
                if (pressKey("", minus)) waitFor(1200) { o -> get(o)?.let { v -> (v != heavy).also { if (it) now = v } } == true }
            }
            if (left < 0 || up && left < stepSize - 0.05) return CommandResult(true, action, "nearest", true, show(now))
        }
        return fail(action, "too_many_steps", "Stopped at ${show(now)}.")
    }

    private fun bands(action: String, params: JSONObject, prefix: String): CommandResult {
        val list = params.optJSONArray("bands") ?: JSONArray()
        if (list.length() == 0) return fail(action, "missing_band", "No band colour was given.")
        for (i in 0 until list.length()) {
            if (cancelled) return fail(action, "cancelled", "Stopped after $i of ${list.length()} bands.")
            val r = pressOnce(action, prefix + list.optString(i))
            if (!r.ok) return fail(action, r.reason, "${r.detail} $i of ${list.length()} bands were done.")
            ui.sleep(250)
        }
        return CommandResult(true, action, "pressed", null)
    }
}
