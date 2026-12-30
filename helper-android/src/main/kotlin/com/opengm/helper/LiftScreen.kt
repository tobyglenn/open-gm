package com.opengm.helper

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/**
 * What a scan learned about one Speediance version: every language's words for the same controls.
 * Shape: {"version": 31700, "languages": {"English": {"rtl": false, "turn_on": "TURN ON", "modes": {"chain": "Chain"}, ...}}}
 */
class ScreenMap(val json: JSONObject) {
    val version get() = json.optInt("version")
    private val languages = json.optJSONObject("languages") ?: JSONObject()
    val names: List<String> get() = languages.keys().asSequence().toList()
    fun language(name: String): JSONObject? = languages.optJSONObject(name)

    /** The language whose "turn on" button or mode name is on screen. Both are checked, as the button changes once the weight is on. */
    fun languageOf(main: String, mode: String): String? {
        val hits = names.filter { modeKey(it, mode) != null }
        // "Standard" and "Pilates" are the same word in several languages, so the one last seen for certain breaks a tie.
        hits.filter { same(language(it)!!.optString("turn_on"), main) }.let { sure -> (sure.firstOrNull { it == last } ?: sure.firstOrNull())?.let { last = it; return it } }
        return hits.firstOrNull { it == last } ?: hits.singleOrNull() ?: hits.firstOrNull { it == "English" }
    }
    @Volatile private var last = ""

    /** The scan never turns the weight on, so the "turn off" word is picked up the first time somebody does. */
    fun learnTurnOff(language: String, label: String) { language(language)?.put("turn_off", label.trim().lineSequence().first().trim()) }

    /** Free Lift on Speediance's home page: the upper quick start button. The same words are also at the bottom of the page. */
    fun homeButton(nodes: List<UiNode>): UiNode? = nodes.filter { it.clickable && it.top in .42.. .56 && it.right - it.left in .2.. .35 && it.bottom - it.top in .025.. .05 }
        .singleOrNull { n -> names.any { same(language(it)!!.optString("home_free_lift"), n.label) } }

    fun modeKey(language: String, label: String): String? = keyOf(language(language)?.optJSONObject("modes"), label)

    /** True when [label] means "turn on" in any language, so it can never be mistaken for a way to switch the weight off. */
    fun isTurnOn(label: String) = names.any { same(language(it)!!.optString("turn_on"), label) }
    fun isTurnOff(label: String) = names.any { same(language(it)!!.optString("turn_off"), label) }

    companion object {
        /** Languages read on exactly this Speediance version. Words from an older one still help, but have to be scanned again. */
        fun learnedFor(version: Int, vararg maps: JSONObject?): Set<String> =
            maps.filter { it != null && it.optInt("version") == version }.flatMap { it!!.optJSONObject("languages")?.keys()?.asSequence()?.toList().orEmpty() }.toSet()

        /** A language that did not work this time keeps what an earlier scan of the same version learned. */
        fun combine(earlier: JSONObject?, new: JSONObject): JSONObject {
            if (earlier == null || earlier.optInt("version") != new.optInt("version")) return new
            val out = JSONObject(earlier.toString())
            val languages = out.optJSONObject("languages") ?: JSONObject().also { out.put("languages", it) }
            new.getJSONObject("languages").let { n -> for (k in n.keys()) languages.put(k, n.get(k)) }
            return out
        }

        fun norm(s: String) = tidy(s.trim().lineSequence().firstOrNull().orEmpty())
        // Every language's words are compared on every look at the screen, so their plain form is kept.
        private val known = java.util.concurrent.ConcurrentHashMap<String, String>()
        private fun word(s: String) = known.getOrPut(s) { norm(s) }
        /** [a] is a word from the map, [b] what is on screen. */
        fun same(a: String, b: String) = a.isNotBlank() && word(a) == norm(b)
        fun keyOf(o: JSONObject?, label: String): String? {
            val seen = norm(label)
            return o?.keys()?.asSequence()?.firstOrNull { k -> o.optString(k).let { it.isNotBlank() && word(it) == seen } }
        }
    }
}

/** A row of numbers with the chosen one in the middle. */
class Wheel(val box: UiNode, val items: List<UiNode>) {
    val chosen: UiNode? = items.minByOrNull { abs(it.cx - box.cx) }?.takeIf { abs(it.cx - box.cx) < (it.right - it.left) / 2 }
    val step get() = chosen?.let { it.right - it.left } ?: 0.0
    val isExtra get() = chosen?.label?.trim()?.startsWith("+") == true
    val value: Double? get() = chosen?.let { number(it) }

    companion object {
        private val NUMBER = Regex("^\\+?\\s*(\\d+(?:[.,]\\d+)?)$")
        fun number(n: UiNode): Double? = NUMBER.find(n.label.trim())?.groupValues?.get(1)?.replace(',', '.')?.toDoubleOrNull()
    }
}

/**
 * Speediance's Free Lift page, recognised by where things are rather than by what they are called, so it reads the
 * same in every language. In right-to-left languages the page is an exact mirror image; [x] converts positions.
 */
class LiftScreen private constructor(val nodes: List<UiNode>, val main: UiNode, val modeLabel: UiNode, val rtl: Boolean) {
    val wheels: List<Wheel> = wheelBoxes(nodes).map { box ->
        Wheel(box, nodes.filter { it !== box && it.label.isNotBlank() && !it.clickable && abs(it.top - box.top) < .004 && abs(it.bottom - box.bottom) < .004 && it.cx in box.left..box.right })
    }.sortedBy { it.box.left }  // left weight first; the machine's left stays on the left only where the page is not mirrored
        .let { if (rtl) it.reversed() else it }

    /** The small "+0" (or, while that is being changed, the plain weight) sitting on top of each wheel. */
    val badges: List<UiNode?> = wheels.map { w ->
        nodes.firstOrNull { it !== w.box && it.clickable && Wheel.number(it) != null && it.cx in w.box.left..w.box.right && it.cy in w.box.top - .02..w.box.bottom + .02 && it.right - it.left < .25 }
    }

    /** Pilates bands: six buttons in a row, always yellow, pink, blue, orange, green, purple. */
    val bandButtons: List<UiNode> = nodes.filter { it.clickable && it.label.isNotBlank() && it.top in .80.. .84 && it.right - it.left in .10.. .18 && it.bottom - it.top in .025.. .05 }
        .sortedBy { if (rtl) -it.left else it.left }.let { if (it.size == 6) it else emptyList() }

    /** The small unnamed buttons under them: first "clear all", then one per band in the order they were added. */
    val bandTray: List<UiNode> = if (bandButtons.isEmpty()) emptyList() else
        nodes.filter { it.clickable && it.label.isBlank() && it.top in .85.. .87 && it.bottom - it.top < .03 }.sortedBy { if (rtl) -it.left else it.left }

    fun x(v: Double) = if (rtl) 1 - v else v

    /** The unnamed corner button that turns the display upside down, for lying on the bench. */
    val flip: UiNode? = nodes.firstOrNull { it.clickable && it.label.isBlank() && it.top in .03.. .05 && it.bottom < .075 && abs((if (rtl) 1 - it.cx else it.cx) - .9585) < .02 }

    val unit: String? = nodes.firstNotNullOfOrNull { UNIT.find(it.label)?.groupValues?.get(1)?.lowercase() }
        ?.let { if (it == "lb") "lbs" else it }

    /** Rows of the menu that is open, top to bottom. It is as wide as its longest word, .275 in English and .4 in Hungarian. [start] is its near edge: 0.035 for modes, 0.255 for accessories. */
    fun menu(start: Double): List<UiNode> = nodes.filter { n ->
        n.clickable && n.label.isNotBlank() && n.right - n.left in .2.. .55 && n.top > .5 && n.bottom < .94 && abs((if (rtl) 1 - n.right else n.left) - start) < .01  // the speed box, always there, starts at .272
    }.sortedBy { it.top }

    companion object {
        private val UNIT = Regex("\\((lbs?|kg)\\)", RegexOption.IGNORE_CASE)
        const val MODE_X = .13
        const val ACCESSORY_X = .29
        const val BAR_Y = .964
        const val MODE_MENU = .035
        const val ACCESSORY_MENU = .255
        const val SPOTTER_X = .734

        /** The older Spotter menu, which covers the page: Off, I, II and "switch to new". Null when it is not open. */
        fun spotterRows(nodes: List<UiNode>): List<UiNode>? {
            if (of(nodes) != null) return null
            val rows = nodes.filter { it.clickable && it.label.isNotBlank() && it.top > .75 && it.bottom < .94 && it.right - it.left in .2.. .6 && it.bottom - it.top in .025.. .04 }.sortedBy { it.top }
            return rows.takeIf { it.size == 4 && it.zipWithNext().all { (a, b) -> abs(a.bottom - b.top) < .004 && abs(a.left - b.left) < .004 } }
        }

        /** The newer Spotter sheet has sliders instead of levels. This is its "switch to legacy" button, which leads to the levels. */
        fun spotterLegacy(nodes: List<UiNode>): UiNode? {
            if (of(nodes) != null) return null
            val bottom = nodes.count { it.clickable && it.label.isNotBlank() && it.top in .90.. .94 && it.right - it.left in .35.. .45 }
            return if (bottom != 2) null else nodes.singleOrNull { it.clickable && it.label.isNotBlank() && it.top in .46.. .51 && it.bottom < .53 && it.right - it.left in .08.. .5 }
        }
        /** Presses anywhere in this box could turn the weight on. */
        fun inMainButton(x: Double, y: Double) = y > .925 && x in .32.. .68

        /** The first row of a menu section also covers the section's title, so aim at the row itself, near the bottom. */
        fun rowY(n: UiNode) = n.bottom - .0155

        fun wheelBoxes(nodes: List<UiNode>) = nodes.filter {
            it.clickable && it.label.isBlank() && it.top in .78.. .84 && it.bottom - it.top in .07.. .11 && it.right - it.left > .4
        }

        fun of(nodes: List<UiNode>): LiftScreen? {
            val main = nodes.firstOrNull { it.clickable && it.label.isNotBlank() && it.top in .91.. .96 && abs(it.cx - .5) < .02 && it.right - it.left in .2.. .36 } ?: return null
            val mode = nodes.firstOrNull { !it.clickable && it.label.isNotBlank() && it.top in .94.. .97 && it.bottom < .99 && (abs(it.left - .033) < .015 || abs(it.right - .967) < .015) } ?: return null
            return LiftScreen(nodes, main, mode, rtl = mode.cx > .5)
        }
    }
}

fun JSONArray.strings(): List<String> = List(length()) { optString(it) }
