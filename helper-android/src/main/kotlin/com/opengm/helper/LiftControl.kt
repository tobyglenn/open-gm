package com.opengm.helper

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.min

/** Works Speediance's Free Lift page through what a scan learned: number wheels, pop-up menus and Pilates bands. */
class LiftControl(private val ui: MachineUi, private val map: ScreenMap, private val maxWeight: Double, private val cancelled: () -> Boolean) {
    /** Bands in the order they were added. The page shows only their colours, which cannot be read, so they are remembered. */
    private val bands get() = memory.getOrPut(ui) { ArrayList() }

    fun page(): LiftScreen? = ui.nodes()?.let { LiftScreen.of(it) }?.takeIf { language(it) != null }
    fun language(s: LiftScreen) = map.languageOf(s.main.label, s.modeLabel.label)
    fun mode(s: LiftScreen): String? = language(s)?.let { map.modeKey(it, s.modeLabel.label) }

    /** False only when the button really says "turn on"; true only for a known "turn off". Anything else stays unknown. */
    fun weightOn(s: LiftScreen): Boolean? = if (map.isTurnOn(s.main.label)) false else if (map.isTurnOff(s.main.label)) true else null

    fun observe(s: LiftScreen, base: Observation): Observation {
        val mode = mode(s)
        val on = weightOn(s)
        val first = s.wheels.firstOrNull()
        val badge = s.badges.firstOrNull()?.let { Wheel.number(it) }
        val lifting = mode in LIFTING
        return base.copy(
            page = "lift",
            mode = when (mode) { "rowing", "skiing" -> "rowing"; "pilates" -> "pilates"; else -> "free_lift" },
            weightOn = on,
            weight = if (!lifting) null else if (first?.isExtra == true) badge else first?.value,
            weightRight = if (!lifting || s.wheels.size < 2) null else s.wheels[1].let { if (it.isExtra) s.badges[1]?.let(Wheel::number) else it.value },
            unit = s.unit ?: base.unit,
            extraWeight = if (mode != "chain" && mode != "eccentric") null else if (first?.isExtra == true) first.value else badge,
            rowingLevel = if (mode == "rowing" || mode == "skiing") first?.value?.toInt() else null,
            resistanceMode = mode.takeIf { it in LIFTING || it == "constant_speed" },
            implement = if (s.wheels.size == 2) "dumbbell" else null  // one wheel is a barbell or one handle; the page does not say which
        )
    }

    /** From the home page to Free Lift, which always opens with the weight off. False when this is not the home page. */
    fun openFromHome(): Boolean {
        repeat(3) {
            val b = ui.nodes()?.let { map.homeButton(it) } ?: return page() != null
            if (!ui.tapAt(b.cx, b.cy)) return false
            if (until(3000) { p -> p.takeIf { it.wheels.isNotEmpty() || it.bandButtons.isNotEmpty() } } != null) {
                ui.sleep(700)  // the page is still sliding in
                return page() != null
            }
        }
        return false
    }

    /** What is open now, for somebody who cannot see the machine. */
    fun describe(): String {
        val o = page()?.let { observe(it, Observation()) } ?: return "Free Lift is open."
        fun show(v: Double) = if (v == Math.rint(v)) v.toInt().toString() else v.toString()
        val sides = o.weight?.let { w -> show(w) + (o.weightRight?.takeIf { it != w }?.let { " and " + show(it) } ?: "") + " ${o.unit.orEmpty()}".trimEnd() + if (o.weightRight == null) "" else " a side" }
        return when {
            o.mode == "pilates" -> "Pilates is open."
            o.mode == "rowing" -> "Rowing is open" + (o.rowingLevel?.let { " at level $it." } ?: ".")
            sides != null -> "Free Lift is open, set to $sides."
            else -> "Free Lift is open."
        }
    }

    private fun ok(action: String, reason: String, confirmed: Boolean?, detail: String = "") = CommandResult(true, action, reason, confirmed, detail)
    private fun fail(action: String, reason: String, detail: String) = CommandResult(false, action, reason, false, detail)

    private fun <T : Any> until(ms: Long, get: (LiftScreen) -> T?): T? {
        var left = ms
        while (left > 0 && !cancelled()) {
            page()?.let(get)?.let { return it }
            ui.sleep(100)
            left -= 100
        }
        return null
    }

    /** Null when this command has no special handling on this page, so the general way is used. */
    fun run(action: String, p: JSONObject, s: LiftScreen): CommandResult? {
        val mode = mode(s)
        val lifting = mode in LIFTING
        val unit = p.optString("unit")
        // While the weight is on, Speediance takes the wheels away and locks the mode and accessory buttons.
        if ((action in SETTINGS || action == "open_mode") && s.wheels.isEmpty() && s.bandButtons.isEmpty() && weightOn(s) == true)
            return fail(action, "weight_is_on", "Turn the weight off first. Speediance can't change this while the weight is on.")
        return when (action) {
            "turn_on", "turn_off" -> toggle(action, s, action == "turn_on")
            // The phone's Free Lift, Pilates and Rowing buttons
            "open_mode" -> {
                val want = p.optString("mode")
                val now = observe(s, Observation()).mode
                if (now == want) return ok(action, "opened", true, describe())
                val key = when (want) { "free_lift" -> "standard"; "pilates", "rowing" -> want; else -> return fail(action, "unknown_mode", "OpenGM can't open that.") }
                val done = menu(action, s, LiftScreen.MODE_X, LiftScreen.MODE_MENU, "modes", key, false) { mode(it) == key }
                if (done.ok) ok(action, "opened", true, describe()) else done
            }
            "set_mode" -> {
                val want = p.optString("mode")
                menu(action, s, LiftScreen.MODE_X, LiftScreen.MODE_MENU, "modes", want, mode == want) { mode(it) == want }
            }
            "set_barbell" -> menu(action, s, LiftScreen.ACCESSORY_X, LiftScreen.ACCESSORY_MENU, "accessories", "barbell", false) { it.wheels.size == 1 }
            "set_dumbbell" -> menu(action, s, LiftScreen.ACCESSORY_X, LiftScreen.ACCESSORY_MENU, "accessories", "dual_load", s.wheels.size == 2) { it.wheels.size == 2 }
            "add_weight", "remove_weight", "set_weight", "change_weight" -> {
                if (!lifting) return fail(action, "weight_not_readable", "There is no weight to change in this mode.")
                val by = when (action) { "add_weight" -> 1; "remove_weight" -> -1; else -> 0 }
                val v = convert(if (by == 0) p.optDouble("to_weight", p.optDouble("weight", Double.NaN)) else p.optDouble("delta", 5.0), unit, s.unit)
                if (v.isNaN()) return fail(action, "missing_weight", "No weight was given.")
                wheels(action, false) { now -> (if (by == 0) v else now + by * v).coerceAtLeast(0.0) }
            }
            "set_extra_weight" -> {
                if (mode != "chain" && mode != "eccentric") return fail(action, "extra_weight_not_readable", "Switch to Chain or Eccentric first.")
                val v = convert(p.optDouble("weight", Double.NaN), unit, s.unit)
                if (v.isNaN()) fail(action, "missing_weight", "No weight was given.") else wheels(action, true) { v }
            }
            "add_levels", "remove_levels" -> {
                if (mode != "rowing" && mode != "skiing") return fail(action, "level_not_readable", "Switch to Rowing first.")
                val by = p.optInt("delta", 1) * if (action == "add_levels") 1 else -1
                wheels(action, false) { now -> (now + by).coerceAtLeast(1.0) }
            }
            "add_band", "remove_band", "set_bands", "remove_all_bands" ->
                if (s.bandButtons.isEmpty()) fail(action, "control_not_found", "Switch to Pilates first.")
                else bands(action, s, p.optJSONArray("bands")?.strings().orEmpty())
            "set_assistance" -> {
                if (mode != "standard" && mode != "eccentric") return fail(action, "control_not_found", "Speediance only has the spotter in Standard and Eccentric.")
                spotter(action, p.optString("level"))
            }
            "flip_screen" -> {
                val b = s.flip ?: return null
                if (ui.tapAt(b.cx, b.cy)) ok(action, "pressed", null) else fail(action, "tap_failed", "The tap did not go through.")
            }
            else -> null
        }
    }

    /** Speediance calls assistance "Spotter": Off, I and II. Its newer sheet has no levels, so that is switched to the older menu first. */
    private fun spotter(action: String, level: String): CommandResult {
        val row = LEVELS.indexOf(level)
        if (row < 0) return fail(action, "unknown_level", "Choose zero, low or high.")
        repeat(3) {
            val s = page() ?: return fail(action, "not_readable", "The page changed.")
            if (!ui.tapAt(s.x(LiftScreen.SPOTTER_X), LiftScreen.BAR_Y)) return fail(action, "tap_failed", "The tap did not go through.")
            val open = seen(3000) { n -> LiftScreen.spotterRows(n) ?: LiftScreen.spotterLegacy(n)?.let { listOf(it) } } ?: return fail(action, "control_not_found", "The Spotter menu did not open.")
            ui.sleep(400)  // it slides into place
            val now = ui.nodes().orEmpty()
            val rows = LiftScreen.spotterRows(now)
            val b = if (rows != null) rows[row] else LiftScreen.spotterLegacy(now) ?: open.singleOrNull() ?: return fail(action, "control_not_found", "The Spotter menu moved.")
            if (!ui.tapAt(b.cx, b.cy)) return fail(action, "tap_failed", "The tap did not go through.")
            until(3000) { true } ?: return fail(action, "no_change", "The Spotter menu did not close.")
            ui.sleep(300)
            // The tick in the menu cannot be read, so a menu that closed on the chosen row is as much as can be known.
            if (rows != null) return ok(action, "pressed", null, "Spotter " + listOf("off", "I", "II")[row])
        }
        return fail(action, "control_not_found", "The older Spotter menu did not open.")
    }

    private fun <T : Any> seen(ms: Long, get: (List<UiNode>) -> T?): T? {
        var left = ms
        while (left > 0 && !cancelled()) {
            ui.nodes()?.let(get)?.let { return it }
            ui.sleep(100)
            left -= 100
        }
        return null
    }

    // For the scanner, which has to leave the page exactly as it found it

    fun accessory(key: String): Boolean = page()?.let { s ->
        menu("set_accessory", s, LiftScreen.ACCESSORY_X, LiftScreen.ACCESSORY_MENU, "accessories", key, key == "dual_load" && s.wheels.size == 2) { (it.wheels.size == 2) == (key == "dual_load") }.ok
    } == true

    /** Turns one wheel down as far as it goes. Each accessory has its own lightest weight, and the page shows no other sign of which is chosen. */
    fun lightest(): Double? = if (spin("set_weight", 0, 0.0).ok) page()?.wheels?.getOrNull(0)?.value else null

    /** One value per wheel, so uneven sides stay uneven. */
    fun each(values: List<Double?>, extra: Boolean): Boolean = values.indices.all { i ->
        val v = values[i] ?: return@all true
        val good = face(i, extra) && spin("set_weight", i, v).ok && page()?.wheels?.getOrNull(i)?.value == v
        if (extra) face(i, false)
        good
    }

    private fun convert(v: Double, from: String, to: String?) = when {
        to == null || from.isEmpty() || from == to -> v
        to == "kg" -> v / 2.2046226
        else -> v * 2.2046226
    }

    private fun toggle(action: String, s: LiftScreen, want: Boolean): CommandResult {
        val latest = page() ?: return fail(action, "state_unknown", "Check the control on the machine.")
        val now = weightOn(latest)
        if (now == want) return ok(action, "already", true)
        if (now == null || now != weightOn(s) || mode(s) != mode(latest))
            return fail(action, "state_unknown", "The weight state is unclear. Check it on the machine.")
        if (!ui.pressButton(latest.main)) return fail(action, "tap_failed", "The tap did not go through.")
        // A transition, countdown or disappearing button is not a confirmation. A new
        // language can supply an off label only after the display settles.
        if (want && until(4000) { p -> true.takeIf { weightOn(p) != false } } == true) learnTurnOff()
        if (until(if (want) 1200 else 4000) { p -> true.takeIf { weightOn(p) == want } } != true)
            return fail(action, "no_change", "Could not confirm the change. Check the weight on the machine.")
        return ok(action, "done", true)
    }

    /** Once the button has settled on a word that is not "turn on", that word is this language's "turn off". */
    private fun learnTurnOff() {
        var last = ""
        var same = 0
        repeat(40) {
            if (cancelled()) return
            val s = page() ?: return
            val now = s.main.label.trim()
            if (map.isTurnOff(now) || map.isTurnOn(now)) return
            if (now == last && now.any { it.isLetter() }) { if (++same >= 10) return map.learnTurnOff(language(s) ?: return, now) } else same = 0
            last = now
            ui.sleep(100)
        }
    }

    fun openMenu(barX: Double, edge: Double): Pair<LiftScreen, List<UiNode>>? {
        val s = page() ?: return null
        s.menu(edge).takeIf { it.isNotEmpty() }?.let { return s to it }
        if (!ui.tapAt(s.x(barX), LiftScreen.BAR_Y)) return null
        val open = until(2500) { p -> p.menu(edge).takeIf { it.isNotEmpty() }?.let { p to it } } ?: return null
        ui.sleep(300)  // rows slide into place
        return page()?.let { p -> p.menu(edge).takeIf { it.isNotEmpty() }?.let { p to it } } ?: open
    }

    /** Taps an empty part of the page, which only closes the menu. */
    fun closeMenu(edge: Double): Boolean {
        if (page()?.menu(edge)?.isEmpty() == true) return true
        ui.tapAt(.5, .45)
        return until(2000) { if (it.menu(edge).isEmpty()) true else null } == true
    }

    private fun menu(action: String, s: LiftScreen, barX: Double, edge: Double, group: String, want: String, already: Boolean, done: (LiftScreen) -> Boolean): CommandResult {
        if (already) return ok(action, "already", true)
        val word = language(s)?.let { map.language(it) }?.optJSONObject(group)?.optString(want).orEmpty()
        if (word.isEmpty()) return fail(action, "control_not_found", "This Speediance version has no ${want.replace('_', ' ')} choice.")
        val (page, rows) = openMenu(barX, edge) ?: return fail(action, "control_not_found", "The menu did not open.")
        // Hungarian says "Súlyzó" for both Non-Barbell and Barbell, so for a word used twice the order decides.
        val words = language(s)?.let { map.language(it) }?.optJSONObject(group)
        val nth = ORDER.takeWhile { it != want }.count { ScreenMap.same(words?.optString(it).orEmpty(), word) }
        val row = rows.filter { ScreenMap.same(it.label, word) }.getOrNull(nth)
        if (row == null) { closeMenu(edge); return fail(action, "control_not_found", "\"$word\" is not in the menu.") }
        if (LiftScreen.inMainButton(row.cx, LiftScreen.rowY(row)) || page.menu(edge).isEmpty()) return fail(action, "control_not_found", "The menu moved.")
        ui.tapAt(row.cx, LiftScreen.rowY(row))
        if (want == "pilates") bands.clear()
        return if (until(3000) { p -> if (p.menu(edge).isEmpty() && done(p)) true else null } == true) ok(action, "done", if (want == "barbell") null else true)
        else fail(action, "no_change", "The machine did not switch.")
    }

    /** Sets every wheel on the page (left and right move together). [extra] works on the added chain or eccentric weight. */
    private fun wheels(action: String, extra: Boolean, target: (Double) -> Double): CommandResult {
        val s = page() ?: return fail(action, "not_readable", "The page changed.")
        if (s.wheels.isEmpty()) return fail(action, "control_not_found", "There is no number wheel on this page.")
        if (!action.endsWith("levels") && s.unit !in setOf("kg", "lbs"))
            return fail(action, "unit_unknown", "Check the weight unit on the machine.")
        // The machine's 220 lb / 100 kg rating is shared between both cables.
        val limit = if (action.endsWith("levels")) 20.0 else {
            val total = if (s.unit != "kg") maxWeight else if (maxWeight == 220.0) 100.0 else maxWeight / 2.2046226
            total / s.wheels.size
        }
        // Check both sides before moving either wheel. A heavier second side must not
        // leave the first side adjusted when the request exceeds the configured limit.
        for ((i, wheel) in s.wheels.withIndex()) {
            val value = if (wheel.isExtra == extra) wheel.value else s.badges.getOrNull(i)?.let(Wheel::number)
            val goal = target(value ?: return fail(action, "not_readable", "Check both weight displays."))
            if (!goal.isFinite() || goal < 0 || !limit.isFinite() || goal > limit)
                return fail(action, "over_limit", "The requested setting is outside the limit.")
        }
        val unit = if (action.endsWith("levels")) "" else " " + s.unit.orEmpty()
        var worst: CommandResult? = null
        val reached = ArrayList<String>()
        for (i in s.wheels.indices) {
            if (!face(i, extra)) return fail(action, "control_not_found", "Could not switch the wheel between weight and extra weight.")
            val now = page()?.wheels?.getOrNull(i)?.value ?: return fail(action, "not_readable", "The value can no longer be read.")
            val goal = target(now)
            if (goal > limit) return fail(action, "over_limit", "${show(goal)} is above the ${show(limit)} limit.")
            val r = spin(action, i, goal)
            if (extra) face(i, false)
            if (!r.ok) return CommandResult(false, action, r.reason, false, r.detail + unit)
            if (r.reason != "already") worst = if (r.reason == "nearest" || worst == null) r else worst
            reached += r.detail
        }
        return ok(action, worst?.reason ?: "already", true, reached.distinct().joinToString(" and ") + unit)
    }

    /** Chain and Eccentric show two numbers per side; tapping the small one brings it to the wheel. */
    private fun face(i: Int, extra: Boolean): Boolean {
        val s = page() ?: return false
        if (s.wheels.getOrNull(i)?.isExtra == extra) return true
        val b = s.badges.getOrNull(i) ?: return false
        ui.tapAt(b.cx, b.cy)
        return until(2000) { p -> if (p.wheels.getOrNull(i)?.isExtra == extra) true else null } == true
    }

    private fun show(v: Double) = if (v == Math.rint(v)) v.toLong().toString() else "%.1f".format(v)

    /**
     * Tapping a visible number goes exactly to it, so that is used whenever the goal is in sight. Further away, one slow
     * slide of a few steps at a time: it never overshoots, and the goal is never passed on the way up.
     */
    private fun spin(action: String, i: Int, goal: Double): CommandResult {
        var stuck = 0
        repeat(120) {
            if (cancelled()) return fail(action, "cancelled", "Stopped at ${show(page()?.wheels?.getOrNull(i)?.value ?: return fail(action, "cancelled", "Stopped."))}")
            val w = page()?.wheels?.getOrNull(i) ?: return fail(action, "not_readable", "The page changed.")
            val now = w.value ?: return fail(action, "not_readable", "The value can no longer be read.")
            if (abs(now - goal) < .05) return ok(action, if (it == 0) "already" else "done", true, show(now))
            val chosen = w.chosen!!
            val near = w.items.filter { n -> n !== chosen && n.cx > w.box.left + .01 && n.cx < w.box.right - .01 }
                .mapNotNull { n -> Wheel.number(n)?.let { v -> v to n } }
            val up = goal > now
            // Never aim past the goal when loading; when the goal falls between two steps, settle on the lighter one.
            val best = near.filter { (v, _) -> if (up) v > now && v <= goal + .05 else v < now && v >= goal - .05 }.maxByOrNull { (v, _) -> abs(v - now) }
            val beyond = near.any { (v, _) -> if (up) v > goal + .05 else v < goal - .05 }
            val lower = if (!up && beyond && best == null) near.filter { (v, _) -> v < goal }.maxByOrNull { (v, _) -> v } else null
            if (up && best == null && beyond) return ok(action, "nearest", true, show(now))
            // The edge numbers are faded and partly hidden; a slide is surer when the goal is not in sight yet.
            val inSight = best != null && (abs(best.first - goal) < .05 || beyond)
            val pick = if (inSight) best else lower
            val moved = if (pick != null) {
                // The next number along is partly under the small "+0" button, so aim past that button's edge.
                val n = pick.second
                val b = page()?.badges?.getOrNull(i)?.takeIf { it.contains(n.cx, n.cy) }
                ui.tapAt(if (b == null) n.cx else if (n.cx > chosen.cx) (b.right + n.right) / 2 else (b.left + n.left) / 2, n.cy)
            }
            else {
                val next = near.filter { (v, _) -> (v > now) == up && v != now }.minByOrNull { (v, _) -> abs(v - now) }
                val dir = next?.let { (_, n) -> if (n.cx > chosen.cx) -1 else 1 } ?: near.firstOrNull()?.let { (_, n) -> if (n.cx > chosen.cx) 1 else -1 }
                    ?: return fail(action, "no_change", "Stuck at ${show(now)}")
                if (next == null && !up) return ok(action, "nearest", true, show(now))  // already the lightest it goes
                val perStep = next?.let { (v, _) -> abs(v - now) } ?: 1.0
                val steps = min(MAX_SLIDE, (abs(goal - now) / perStep + .01).toInt()).coerceAtLeast(1)
                val travel = min(steps, ((w.box.right - w.box.left - .06) / w.step).toInt()) * w.step
                val from = if (dir < 0) w.box.right - .03 else w.box.left + .03
                ui.drag(from, SLIDE_Y(w), from + dir * travel, SLIDE_Y(w), 1200)
            }
            if (!moved) return fail(action, "tap_failed", "The touch did not go through.")
            val changed = settle(i, now)
            if (changed == null) { if (++stuck >= 2) return fail(action, "no_change", "Stuck at ${show(now)}; the machine did not accept more.") }
            else {
                stuck = 0
                if ((changed > now) != up) return fail(action, "wrong_direction", "The value moved the wrong way; stopped at ${show(changed)}.")
            }
        }
        return fail(action, "too_many_steps", "It took too long.")
    }

    /** Waits for the wheel to stop on a new number. */
    private fun settle(i: Int, before: Double): Double? {
        var last: Double? = null
        var same = 0
        repeat(20) {
            if (cancelled()) return null
            ui.sleep(120)
            val v = page()?.wheels?.getOrNull(i)?.value
            if (v != null && v != before && v == last) { if (++same >= 2) return v } else same = 0
            last = v
        }
        return last?.takeIf { it != before }
    }

    private fun bands(action: String, s: LiftScreen, colours: List<String>): CommandResult {
        val clear = s.bandTray.firstOrNull()
        val count = (s.bandTray.size - 1).coerceAtLeast(0)
        if (action != "remove_all_bands") {
            if (colours.isEmpty()) return fail(action, "missing_band", "No band colour was given.")
            colours.firstOrNull { it !in COLOURS }?.let { return fail(action, "missing_band", "There is no $it band.") }
        }
        if (count != bands.size) bands.clear()
        if (action == "remove_all_bands" || action == "set_bands") {
            if (clear != null) {
                ui.tapAt(clear.cx, clear.cy)
                until(2000) { if (it.bandTray.isEmpty()) true else null } ?: return fail(action, "no_change", "The bands were not cleared.")
            }
            bands.clear()
            if (action == "remove_all_bands") return ok(action, "done", true)
        }
        if (action == "remove_band") {
            if (count > 0 && bands.isEmpty()) return fail(action, "bands_unknown", "These bands were added on the machine, so I can't tell which is which. Say \"set bands\" or \"remove all bands\".")
            for (c in colours) {
                val at = bands.lastIndexOf(c)
                if (at < 0) return fail(action, "control_not_found", "There is no $c band on.")
                val b = page()?.bandTray?.getOrNull(at + 1) ?: return fail(action, "not_readable", "The bands can no longer be read.")
                ui.tapAt(b.cx, b.cy)
                until(2000) { if ((it.bandTray.size - 1).coerceAtLeast(0) == bands.size - 1) true else null } ?: return fail(action, "no_change", "The $c band was not removed.")
                bands.removeAt(at)
            }
            return ok(action, "done", true)
        }
        for (c in colours) {
            if (cancelled()) return fail(action, "cancelled", "Stopped.")
            val p = page() ?: return fail(action, "not_readable", "The page changed.")
            val had = (p.bandTray.size - 1).coerceAtLeast(0)
            val b = p.bandButtons.getOrNull(COLOURS.indexOf(c)) ?: return fail(action, "control_not_found", "The bands are not on this page.")
            ui.tapAt(b.cx, b.cy)
            until(2000) { if (it.bandTray.size - 1 == had + 1) true else null } ?: return fail(action, "no_change", "The $c band was not added. The machine takes five at most.")
            if (had == bands.size) bands += c
        }
        return ok(action, "done", true)
    }

    companion object {
        val SETTINGS = setOf("set_mode", "set_barbell", "set_dumbbell", "add_weight", "remove_weight", "set_weight", "change_weight",
            "set_extra_weight", "add_levels", "remove_levels", "add_band", "remove_band", "set_bands", "remove_all_bands", "set_assistance")
        private val ORDER = listOf("non_barbell", "barbell", "dual_load")
        private val LEVELS = listOf("zero", "low", "high")
        val LIFTING = setOf("standard", "chain", "eccentric")
        val COLOURS = listOf("yellow", "pink", "blue", "orange", "green", "purple")
        private const val MAX_SLIDE = 5
        private val SLIDE_Y = { w: Wheel -> w.box.top + (w.box.bottom - w.box.top) * .5 }
        private val memory = java.util.WeakHashMap<MachineUi, ArrayList<String>>()
    }
}
