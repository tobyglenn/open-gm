package com.opengm.helper

import org.json.JSONObject

/**
 * Walks Speediance's own pages by itself and writes down what every control is called, in every language, so OpenGM keeps
 * working after Speediance changes its screens. It starts from the home page and only ever:
 *  - opens and leaves Free Lift, and its mode and accessory menus;
 *  - moves the weight wheel, with the weight off, and tries each mode, then puts the mode, accessory and weights back;
 *  - switches language, and always switches back.
 * It never touches the button that turns the weight on, looks at the page before every tap, and stops as soon as a page
 * is not what it expected.
 */
class Scanner(private val ui: MachineUi, private val known: ScreenMap, private val version: Int, private val report: (JSONObject) -> Unit) {
    class Stop(val reason: String, message: String) : Exception(message)

    @Volatile private var cancelled = false
    private val status = JSONObject().put("state", "running").put("version", version).put("step", "Starting").put("done", 0).put("total", 0)
    private val learned = JSONObject()
    private val problems = JSONObject()
    /** Also lets go of the wheel as soon as somebody turns the weight on. */
    private val lift = LiftControl(ui, known, 220.0) { cancelled || turnOn.let { t -> t != null && ui.nodes()?.let { LiftScreen.of(it) }?.let { !ScreenMap.same(it.main.label, t) } == true } }

    /** Once it is putting things back, stopping would only leave them half done. */
    fun cancel() { if (!finishing) cancelled = true }
    @Volatile private var finishing = false

    private fun say(step: String, done: Int? = null, total: Int? = null) {
        status.put("step", step)
        done?.let { status.put("done", it) }
        total?.let { status.put("total", it) }
        report(status)
    }

    /** Runs the whole scan and returns the new map, or null when nothing usable was learned. [status] says why. */
    fun run(onlyCurrent: Boolean, skip: Set<String> = emptySet()): JSONObject? {
        var original: String? = null
        var current: String? = null
        try {
            val home = expect("Speediance's home page. Go there on the Gym Monster, then scan again", 3000, "not_home") { homePage(it) }
            // The language is known from the words on the home page; the settings rows are then known too.
            original = known.names.firstOrNull { n -> home.any { ScreenMap.same(it.label, known.language(n)!!.optString("home_free_lift")) } }
                ?: throw Stop("unknown_language", "Set Speediance to English first, then scan again.")
            current = original
            say("Reading Free Lift in $original")
            val first = freeLift(original, null, isRtl(original))
            learned.put(original, first)
            settings(isRtl(original))
            val before = known.language(original)!!
            val rows = settingsRows()
            val at = rows.indexOfFirst { ScreenMap.same(it.label, before.optString("settings_language")) }
            if (at < 0) throw Stop("settings_changed", "The language setting was not where it should be.")
            rowAt = at
            rowCount = rows.size
            first.put("settings_language", rows[at].label)
            val names = if (onlyCurrent) emptyList() else languages(at, rows.size).filter { it != original && it !in skip }
            say("Reading Free Lift in $original", 1, names.size + 1)
            val again = ArrayList<String>()
            fun one(i: Int, name: String) {
                say("Reading Free Lift in $name", i, names.size + 1)
                try {
                    val shown = settingsRows()[at].label
                    pick(name, at, rows.size)
                    current = name
                    val rtl = settingsRtl()
                    val mine = JSONObject().put("settings_language", settingsRows()[at].label)
                    if (listOf(shown, first.optString("settings_language")).any { ScreenMap.same(it, mine.optString("settings_language")) }) throw Stop("not_translated", "Speediance did not change its words for this language.")
                    leaveSettings(rtl)
                    learned.put(name, freeLift(name, first, rtl).also { it.put("settings_language", mine.optString("settings_language")) })
                    settings(rtl)
                } catch (e: Stop) {
                    if (e.reason in FATAL) throw e
                    problems.put(name, e.message + " Seen: " + seen())
                    if (e.reason != "not_translated") again += name
                    recover()
                }
            }
            names.forEachIndexed { i, name -> one(i + 1, name) }
            // A page that was slow to draw usually works the second time.
            for (name in again.toList()) { problems.remove(name); one(names.size, name) }
            status.put("state", "done").put("reason", "")
        } catch (e: Stop) {
            status.put("state", "stopped").put("reason", e.reason).put("message", e.message)
        } catch (e: Exception) {
            status.put("state", "stopped").put("reason", "error").put("message", e.toString())
        }
        finishing = true
        cancelled = false
        val end = status.optString("state")
        status.put("state", "running")  // not finished before everything is back
        val restored = original == null || original == current || restore(original)
        if (original != null && !restored) status.put("state", "stopped").put("reason", "language_left").put("message", "Speediance is still in $current. Change it back in its Settings, on the row with the globe.")
        else if (original != null) runCatching { cancelled = false; if (!handsOff) tidy(); settingsRtlOrNull()?.let { leaveSettings(it) } }
        if (status.optString("state") == "running") status.put("state", end)
        status.put("languages", learned.length()).put("problems", problems)
        say(if (status.optString("state") == "done") "Finished" else "Stopped")
        return if (learned.length() == 0) null else JSONObject().put("version", version).put("languages", learned)
    }

    // Looking and touching

    private fun nodes(): List<UiNode> = ui.nodes() ?: throw Stop("speediance_not_in_front", "Speediance was closed or another app opened.")

    private fun <T : Any> expect(what: String, ms: Long, reason: String = "unexpected_page", get: (List<UiNode>) -> T?): T {
        var left = ms
        while (left > 0) {
            if (cancelled) throw Stop("cancelled", "You stopped the scan.")
            ui.nodes()?.let(get)?.let { return it }
            ui.sleep(150)
            left -= 150
        }
        nodes()
        throw Stop(reason, "This is not $what.")
    }

    /** What was on the page when something went wrong, short enough to send along. */
    private fun seen() = ui.nodes()?.filter { it.label.isNotBlank() && it.right - it.left < .99 }?.take(6)?.joinToString(", ") { line(it.label).take(18) } ?: "nothing"

    /** Speediance ignores a tap now and then while it is redrawing, so press again as long as the page has not changed. */
    private fun <T : Any> leave(what: String, press: () -> Unit, still: (List<UiNode>) -> Boolean, get: (List<UiNode>) -> T?): T {
        repeat(3) {
            press()
            var left = 2500
            while (left > 0) {
                if (cancelled) throw Stop("cancelled", "You stopped the scan.")
                ui.nodes()?.let(get)?.let { return it }
                ui.sleep(150)
                left -= 150
            }
            if (!still(nodes())) return expect(what, 5000, get = get)
        }
        return expect(what, 1000, get = get)
    }

    private fun touch(x: Double, y: Double) {
        if (cancelled) throw Stop("cancelled", "You stopped the scan.")
        if (LiftScreen.inMainButton(x, y)) throw Stop("error", "Refused to touch the weight button.")
        nodes().let { n -> LiftScreen.of(n)?.takeIf { it.wheels.isNotEmpty() || it.bandButtons.isNotEmpty() }?.let(::weightOff) }
        if (!ui.tapAt(x, y)) throw Stop("tap_failed", "Touch control is off. It stops when the Gym Monster restarts; open the setup page in OpenGM to start it again.")
    }

    /** On a page that is already known, the button must still say "turn on". */
    private fun weightOff(s: LiftScreen) {
        val start = turnOn ?: return
        if (!ScreenMap.same(s.main.label, start)) weightMayBeOn("The weight button changed to \"${s.main.label.take(30)}\", so the scan stopped.")
    }
    private var turnOn: String? = null
    /** Set once the weight may be on: from then on nothing on that page is touched, not even the way out. */
    private var handsOff = false
    private fun weightMayBeOn(message: String): Nothing { handsOff = true; throw Stop("weight_on", message) }

    // Pages

    private fun mirror(n: UiNode, rtl: Boolean) = if (rtl) 1 - n.right else n.left

    /** The home page has three buttons along the bottom and no number wheel. */
    private fun homePage(n: List<UiNode>): List<UiNode>? {
        val bar = n.filter { it.clickable && it.label.isNotBlank() && it.top in .92.. .96 && it.bottom > .98 && it.right - it.left in .24.. .3 }
        return if (bar.size == 3 && LiftScreen.wheelBoxes(n).isEmpty()) n else null
    }

    private fun isRtl(name: String) = known.language(name)?.optBoolean("rtl") == true

    private fun freeLift(name: String, like: JSONObject?, rtl: Boolean): JSONObject {
        val home = expect("the home page", 6000) { homePage(it) }
        // Free Lift is the upper of the two quick start buttons.
        val quick = home.filter { it.clickable && it.label.isNotBlank() && kotlin.math.abs(mirror(it, rtl) - .046) < .015 && it.top in .42.. .56 && it.bottom - it.top in .025.. .05 }.sortedBy { it.top }
        if (quick.size != 2) throw Stop("home_changed", "The Free Lift button was not where it should be.")
        turnOn = null
        touch(quick[0].cx, quick[0].cy)
        // The page always opens with the weight off, so the very first word is "turn on"; if it changes now, somebody pressed it.
        val opened = expect("the Free Lift page", 9000) { n -> LiftScreen.of(n)?.takeIf { it.wheels.isNotEmpty() || it.bandButtons.isNotEmpty() } }
        ui.sleep(700)
        val s = expect("the Free Lift page", 3000) { n -> LiftScreen.of(n)?.takeIf { it.wheels.isNotEmpty() || it.bandButtons.isNotEmpty() } }
        if (like == null && !known.isTurnOn(s.main.label)) weightMayBeOn("The weight button says \"${s.main.label.take(30)}\". Turn the weight off, then scan again.")
        if (!ScreenMap.same(s.main.label, opened.main.label)) weightMayBeOn("The weight button changed, so the scan stopped.")
        if (known.isTurnOff(s.main.label)) weightMayBeOn("The weight is on. Turn it off, then scan again.")
        turnOn = s.main.label
        val out = JSONObject().put("rtl", s.rtl).put("home_free_lift", quick[0].label).put("turn_on", line(s.main.label))
        try {
            out.put("modes", menu(LiftScreen.MODE_X, LiftScreen.MODE_MENU, "modes", like, name))
            out.put("accessories", menu(LiftScreen.ACCESSORY_X, LiftScreen.ACCESSORY_MENU, "accessories", like, name))
            known.language(name)?.optString("turn_off")?.takeIf { it.isNotEmpty() }?.let { out.put("turn_off", it) }
            if (like == null) check(name, s)
        } finally {
            leaveLift()
        }
        return out
    }

    private fun page() = expect("the Free Lift page", 3000) { LiftScreen.of(it) }

    private fun menu(barX: Double, edge: Double, group: String, like: JSONObject?, name: String): JSONObject {
        var s = page()
        weightOff(s)
        touch(s.x(barX), LiftScreen.BAR_Y)
        expect("the $group menu", 3000) { n -> LiftScreen.of(n)?.menu(edge)?.takeIf { it.isNotEmpty() } }
        ui.sleep(500)
        s = page()
        val rows = s.menu(edge)
        val out = JSONObject()
        if (like == null) {
            // Known words first; a choice this scan has never seen is kept under its own name.
            val words = known.language(name)?.optJSONObject(group)
            for (r in rows) out.put(ScreenMap.keyOf(words, r.label) ?: slug(r.label), line(r.label))
            words?.keys()?.forEach { if (!out.has(it)) problems.put("$group.$it", "Not in this version") }
        } else {
            // Same version, same page: the order is the same in every language.
            val keys = like.getJSONObject(group).let { o -> order.getOrPut(group) { o.keys().asSequence().toList() } }
            if (keys.size != rows.size) throw Stop("menu_changed", "The $group menu has ${rows.size} choices instead of ${keys.size}.")
            keys.zip(rows).forEach { (k, r) -> out.put(k, line(r.label)) }
        }
        if (like == null) order[group] = rows.map { r -> out.keys().asSequence().first { out.optString(it) == line(r.label) } }
        touch(.5, .45)
        expect("the Free Lift page", 3000) { n -> LiftScreen.of(n)?.takeIf { it.menu(edge).isEmpty() } }
        return out
    }
    private val order = HashMap<String, List<String>>()
    private fun line(s: String) = s.trim().lineSequence().first().trim()
    private fun slug(s: String) = "new_" + ScreenMap.norm(s).replace(Regex("[^a-z0-9]+"), "_").trim('_')

    /** Tries every mode and one step of the wheel, then puts everything back. Only in the first language: the rest share the page. */
    private fun check(name: String, start: LiftScreen) {
        val modes = JSONObject()
        val before = Setup(lift.mode(start), values(start), start.badges.map { b -> b?.let(Wheel::number) })
        var lightest: Double? = null
        var weights: List<Double?>? = null
        try {
            for (m in listOf("standard", "chain", "eccentric", "constant_speed", "pilates", "rowing")) {
                say("Checking ${m.replace('_', ' ')}")
                weightOff(page())
                val r = lift.run("set_mode", JSONObject().put("mode", m), page())
                ui.sleep(500)
                val s = page()
                val good = r?.ok == true && when (m) {
                    "pilates" -> s.bandButtons.size == 6
                    "standard" -> s.wheels.isNotEmpty() && s.badges.all { it == null }
                    "chain", "eccentric" -> s.wheels.isNotEmpty() && s.badges.all { it != null }
                    else -> s.wheels.isNotEmpty() && s.wheels.all { it.value != null }  // speed is per side with two handles
                }
                modes.put(m, good)
                if (m == "standard") {
                    if (!good) break  // without this page nothing else could be put back
                    weights = values(s)
                    modes.put("wheel", wheel(s))
                    if (s.wheels.size == 1) lightest = lift.lightest()
                }
            }
            status.put("checks", modes)
        } finally {
            if (!handsOff) {
                val stopped = cancelled
                finishing = true; cancelled = false
                try { putBack(before, weights, lightest) } finally { finishing = false; cancelled = stopped }
            }
        }
    }

    private data class Setup(val mode: String?, val weights: List<Double?>, val extra: List<Double?>)
    private fun values(s: LiftScreen) = s.wheels.map { it.value }

    /** Pilates and Rowing choose an accessory of their own, and that can raise the weight, so all of it is set again and then compared. */
    private fun putBack(before: Setup, weights: List<Double?>?, lightest: Double?) {
        say("Putting your settings back")
        fun mode(m: String) { weightOff(page()); lift.run("set_mode", JSONObject().put("mode", m), page()); ui.sleep(500); weightOff(page()) }
        if (weights != null) {
            mode("standard")
            if (weights.size == 2) lift.accessory("dual_load")
            else for (key in listOf("barbell", "non_barbell")) {
                lift.accessory(key)
                ui.sleep(300)
                weightOff(page())
                if (lift.lightest() == lightest) break
            }
            weightOff(page())
            lift.each(weights, false)
        }
        before.mode?.let { mode(it) }
        var now = page()
        if (before.extra.any { it != null } && now.badges.map { b -> b?.let(Wheel::number) } != before.extra) { lift.each(before.extra, true); ui.sleep(300); now = page() }
        weightOff(now)
        if (Setup(lift.mode(now), values(now), now.badges.map { b -> b?.let(Wheel::number) }) != before) problems.put("restore", "Check the mode, accessory and weight on the Free Lift page.")
    }

    private fun wheel(s: LiftScreen): Boolean {
        val v = s.wheels[0].value ?: return false
        val up = lift.run("set_weight", JSONObject().put("weight", v + 1), s)
        val moved = page().wheels.getOrNull(0)?.value
        weightOff(page())
        val back = lift.run("set_weight", JSONObject().put("weight", v), page())
        return up?.ok == true && moved == v + 1 && back?.ok == true && page().wheels.getOrNull(0)?.value == v
    }

    private fun leaveLift() {
        val s = ui.nodes()?.let { LiftScreen.of(it) } ?: return
        if (s.wheels.isEmpty() && s.bandButtons.isEmpty()) return
        val exit = s.nodes.firstOrNull { it.clickable && it.label.isBlank() && it.top in .03.. .05 && kotlin.math.abs(mirror(it, s.rtl) - .022) < .015 && it.right - it.left < .07 }
            ?: throw Stop("page_changed", "The way out of Free Lift was not where it should be.")
        if (handsOff) throw Stop("weight_on", "The weight may be on.")
        weightOff(s)
        leave("the home page", { ui.nodes()?.let { LiftScreen.of(it) }?.let(::weightOff); ui.tapAt(exit.cx, exit.cy) },
            { n -> LiftScreen.of(n)?.let { it.wheels.isNotEmpty() || it.bandButtons.isNotEmpty() } == true }) { homePage(it) }
        turnOn = null
        ui.sleep(500)
    }

    // Settings. Only the language row is ever touched; its neighbours clear data or update the machine.

    private fun rowsOf(n: List<UiNode>) = n.filter { it.clickable && it.label.isNotBlank() && it.left in .02.. .09 && it.right > .91 && it.bottom - it.top in .05.. .08 && it.top > .08 }.sortedBy { it.top }
    private fun isSettings(n: List<UiNode>) = rowsOf(n).size in 8..16 && n.none { it.label.trim() == "Deutsch" } && n.none { it.label.trim() == "English" && it.clickable }
    private fun settingsRows(): List<UiNode> = rowsOf(expect("the Settings page", 6000) { n -> n.takeIf { isSettings(it) } })
    private fun arrow(n: List<UiNode>) = n.firstOrNull { it.clickable && it.label.isBlank() && it.top in .02.. .06 && it.right - it.left in .03.. .06 && it.bottom - it.top in .03.. .06 }
    private fun settingsRtlOrNull(): Boolean? = ui.nodes()?.takeIf { isSettings(it) }?.let { arrow(it) }?.let { it.cx > .5 }
    private fun settingsRtl(): Boolean = expect("the Settings page", 6000) { n -> n.takeIf { isSettings(it) }?.let { arrow(it) } }.cx > .5

    /** The first choice (Settings) in the small menu behind the home page's three dots, when it is open. */
    private fun dotsMenu(n: List<UiNode>): UiNode? =
        n.filter { it.clickable && it.label.isBlank() && it.right - it.left in .15.. .3 && it.bottom - it.top in .03.. .05 && it.top in .07.. .2 }.sortedBy { it.top }.takeIf { it.size >= 2 }?.first()

    private fun settings(rtl: Boolean) {
        val home = expect("the home page", 6000) { homePage(it) }
        val dots = home.filter { it.clickable && it.label.isBlank() && it.top in .03.. .06 && it.right - it.left in .04.. .07 }.maxByOrNull { if (rtl) -it.left else it.left }
            ?: throw Stop("home_changed", "The menu on the home page was not where it should be.")
        touch(dots.cx, dots.cy)
        val item = expect("the home page's menu", 3000) { dotsMenu(it) }
        ui.sleep(300)
        touch(item.cx, item.cy)
        settingsRows()
        ui.sleep(400)
    }

    private fun leaveSettings(rtl: Boolean) {
        val back = expect("the Settings page", 4000) { n -> n.takeIf { isSettings(it) }?.let { arrow(it) } }
        leave("the home page", { touch(back.cx, back.cy) }, ::isSettings) { homePage(it) }
        ui.sleep(700)
    }

    private fun languageRows(n: List<UiNode>) = n.filter { it.clickable && it.label.isNotBlank() && it.left < .02 && it.right > .98 && it.bottom - it.top in .04.. .08 && it.top > .2 }.sortedBy { it.top }

    private fun openLanguages(at: Int, count: Int): List<UiNode> {
        val rows = settingsRows()
        if (rows.size != count) throw Stop("settings_changed", "The Settings page has ${rows.size} rows instead of $count.")
        touch(.5, rows[at].cy)
        val list = expect("the language list", 5000, "settings_changed") { n -> languageRows(n).takeIf { l -> l.size >= 5 && l.any { it.label.trim() == "English" } } }
        ui.sleep(400)
        return list
    }

    private fun languages(at: Int, count: Int): List<String> {
        val all = LinkedHashSet(openLanguages(at, count).map { it.label.trim() })
        repeat(6) {
            val before = all.size
            ui.drag(.5, .85, .5, .4, 700)
            ui.sleep(900)
            all += languageRows(nodes()).map { it.label.trim() }
            if (all.size == before) return finishList(all)
        }
        return finishList(all)
    }

    /** Leaves the language list without choosing anything new. */
    private fun finishList(all: Set<String>): List<String> {
        val back = arrow(nodes()) ?: throw Stop("settings_changed", "The way back from the language list was not found.")
        leave("the Settings page", { touch(back.cx, back.cy) }, { languageRows(it).size >= 5 }) { n -> n.takeIf { isSettings(it) } }
        ui.sleep(400)
        return all.toList()
    }

    private fun pick(name: String, at: Int, count: Int) {
        openLanguages(at, count)
        repeat(6) {
            val row = languageRows(nodes()).firstOrNull { it.label.trim() == name && it.bottom < .97 }
            if (row != null) {
                touch(.2, row.cy)  // clear of the middle, where other pages keep the weight button
                ui.sleep(1500)
                settingsRows()
                ui.sleep(700)
                return
            }
            ui.drag(.5, .85, .5, .5, 700)
            ui.sleep(900)
        }
        throw Stop("settings_changed", "$name was not in the language list.")
    }

    /** Closes an open menu, leaves Free Lift, and leaves the language list. */
    private fun tidy() {
        if (handsOff) throw Stop("weight_on", "The weight may be on.")
        LiftScreen.of(nodes())?.takeIf { it.menu(LiftScreen.MODE_MENU).isNotEmpty() || it.menu(LiftScreen.ACCESSORY_MENU).isNotEmpty() }?.let { touch(.5, .45); ui.sleep(800) }
        leaveLift()
        ui.sleep(400)
        if (dotsMenu(nodes()) != null) { touch(.5, .3); ui.sleep(800) }
        if (languageRows(nodes()).size >= 5) arrow(nodes())?.let { touch(it.cx, it.cy); ui.sleep(1200) }
    }

    /** After a problem in one language: get back to Settings, or give up on the whole scan. */
    private fun recover() {
        tidy()
        if (!isSettings(nodes())) {
            val home = expect("a page I know", 4000, "lost") { homePage(it) }
            // The three small buttons sit on the far side from the name, which tells which way the page reads.
            val dots = home.filter { it.clickable && it.label.isBlank() && it.top in .03.. .06 && it.right - it.left in .04.. .07 }
            settings(dots.isNotEmpty() && dots.map { it.cx }.average() < .5)
        }
    }

    /** Which Settings row opens the language list; found by name in the first language, and the same place in the others. */
    private var rowAt = -1
    private var rowCount = 0

    private fun restore(original: String): Boolean {
        cancelled = false
        repeat(2) {
            say("Switching back to $original")
            val ok = runCatching {
                recover()
                pick(original, rowAt, rowCount)
                settingsRows().any { ScreenMap.same(it.label, known.language(original)!!.optString("settings_language")) }
            }.getOrDefault(false)
            if (ok) return true
        }
        return false
    }

    companion object {
        private val FATAL = setOf("cancelled", "weight_on", "speediance_not_in_front", "tap_failed", "error", "lost", "settings_changed")
    }
}
