package com.opengm.helper

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/** One visible element, with bounds as fractions of the screen. [ref] is the platform node. */
class UiNode(
    val text: String, val desc: String, val viewId: String, val clickable: Boolean, val selected: Boolean,
    val left: Double, val top: Double, val right: Double, val bottom: Double, val ref: Any? = null
) {
    /** Speediance puts its words in the description, not the text. */
    val label get() = text.ifBlank { desc }
    val cx get() = (left + right) / 2
    val cy get() = (top + bottom) / 2
    val area get() = (right - left) * (bottom - top)
    fun contains(x: Double, y: Double) = x in left..right && y in top..bottom
}

/** Where a command should press: an element, or a taught position. */
class Target(val node: UiNode?, val x: Double, val y: Double)

/** What the Speediance screen shows. Null means it could not be read; nothing here is ever guessed. */
data class Observation(
    val mode: String? = null,
    val weightOn: Boolean? = null,
    val weight: Double? = null,
    /** The right side's weight when left and right are set separately. */
    val weightRight: Double? = null,
    val unit: String? = null,
    val extraWeight: Double? = null,
    val rowingLevel: Int? = null,
    val exerciseName: String? = null,
    val implement: String? = null,
    val resistanceMode: String? = null,
    val assistance: String? = null,
    val powerWatts: Double? = null,
    val calories: Double? = null,
    val volume: Double? = null,
    /** "home" or "lift" (Free Lift, with its Pilates and rowing modes); null for any other page. */
    val page: String? = null
) {
    /** Speediance hides the weights while the weight is on, and they cannot be changed then, so what was set just before still holds. */
    fun keepWeight(set: Observation?): Observation =
        if (weightOn != true || weight != null || set == null || resistanceMode == null || mode != set.mode || resistanceMode != set.resistanceMode) this
        else copy(weight = set.weight, weightRight = set.weightRight, extraWeight = set.extraWeight, implement = set.implement)
}

/** Finds controls and values using selectors.json. No Android types, so it runs in plain JVM tests. */
class ScreenReader(val selectors: JSONObject) {
    private fun JSONObject?.strings(key: String): List<String> =
        this?.optJSONArray(key)?.let { a -> List(a.length()) { a.optString(it) } }.orEmpty().filter { it.isNotBlank() }

    private fun norm(s: String) = s.trim().replace(Regex("\\s+"), " ").lowercase()

    private fun matches(node: UiNode, label: String): Boolean {
        val want = norm(label.removeSuffix("*"))
        return listOf(norm(node.text), norm(node.desc)).any { if (label.endsWith("*")) it.contains(want) else it == want }
    }

    fun find(key: String, nodes: List<UiNode>): Target? {
        val spec = selectors.optJSONObject("actions")?.optJSONObject(key) ?: return null
        val hit = spec.strings("view_ids").firstNotNullOfOrNull { id -> nodes.firstOrNull { it.viewId == id } }
            ?: spec.strings("texts").firstNotNullOfOrNull { t ->
                nodes.filter { matches(it, t) }.maxByOrNull { if (it.clickable) 1 else 0 }
            }
        if (hit != null) return Target(hit, hit.cx, hit.cy)
        val tap = spec.optJSONArray("tap") ?: return null
        return Target(null, tap.optDouble(0), tap.optDouble(1))
    }

    /** Like [find], but only for elements really on screen; taught positions prove nothing about the current state. */
    private fun shows(key: String, nodes: List<UiNode>) = find(key, nodes)?.node != null

    private val number = Regex("^(\\d+(?:[.,]\\d+)?)(?:\\s*(lbs?|kg))?$", RegexOption.IGNORE_CASE)

    private fun readText(name: String, nodes: List<UiNode>): String? {
        val spec = selectors.optJSONObject("readers")?.optJSONObject(name) ?: return null
        spec.strings("view_ids").firstNotNullOfOrNull { id -> nodes.firstOrNull { it.viewId == id && it.text.isNotBlank() } }?.let { return it.text }
        spec.optJSONArray("region")?.let { r ->
            nodes.filter { it.text.isNotBlank() && it.cx in r.optDouble(0)..r.optDouble(2) && it.cy in r.optDouble(1)..r.optDouble(3) }
                .minByOrNull { it.area }?.let { return it.text }
        }
        val numeric = nodes.filter { number.matches(it.text.trim()) }
        spec.strings("between").takeIf { it.size == 2 }?.let { (lo, hi) ->
            val a = find(lo, nodes)?.node
            val b = find(hi, nodes)?.node
            if (a != null && b != null) {
                val row = maxOf(a.bottom - a.top, b.bottom - b.top)
                numeric.filter { it.cx > minOf(a.cx, b.cx) && it.cx < maxOf(a.cx, b.cx) && abs(it.cy - (a.cy + b.cy) / 2) <= row }
                    .minByOrNull { abs(it.cx - (a.cx + b.cx) / 2) }?.let { return it.text }
            }
        }
        spec.optString("pattern").takeIf { it.isNotEmpty() }?.let { p ->
            val re = Regex(p, RegexOption.IGNORE_CASE)
            val hits = nodes.filter { re.matches(it.text.trim()) }
            if (hits.size == 1) return hits[0].text  // two candidates would be a guess
        }
        for (label in spec.strings("near")) {
            val at = nodes.firstOrNull { matches(it, label) } ?: continue
            numeric.filter { abs(it.cx - at.cx) + abs(it.cy - at.cy) < 0.15 }
                .minByOrNull { abs(it.cx - at.cx) + abs(it.cy - at.cy) }?.let { return it.text }
        }
        return null
    }

    private fun value(name: String, nodes: List<UiNode>) =
        readText(name, nodes)?.let { Regex("\\d+(?:[.,]\\d+)?").find(it)?.value?.replace(',', '.')?.toDoubleOrNull() }

    private fun chosen(prefix: String, options: List<String>, nodes: List<UiNode>) =
        options.filter { find("$prefix$it", nodes)?.node?.selected == true }.singleOrNull()

    fun read(nodes: List<UiNode>, exerciseNames: Set<String>): Observation {
        val on = shows("turn_off", nodes) || shows("cancel_turn_off", nodes)
        val off = shows("turn_on", nodes)
        val weightText = readText("weight", nodes)
        val modes = selectors.optJSONObject("modes")
        val byName = exerciseNames.associateBy { norm(it) }
        val mode = listOf("rowing", "pilates", "free_lift", "guided").firstOrNull { m -> modes.strings(m).any { t -> nodes.any { matches(it, t) } } }
        return Observation(
            mode = mode,
            weightOn = if (on == off) null else on,
            weight = if (mode == "rowing") null else value("weight", nodes),
            unit = weightText?.let { Regex("lb|kg", RegexOption.IGNORE_CASE).find(it)?.value?.lowercase() }?.let { if (it == "lb") "lbs" else it }
                ?: nodes.map { norm(it.text) }.filter { it == "lbs" || it == "lb" || it == "kg" }.distinct().singleOrNull()?.let { if (it == "lb") "lbs" else it },
            extraWeight = value("extra_weight", nodes),
            rowingLevel = if (mode == "rowing") value("rowing_level", nodes)?.toInt() else null,
            exerciseName = readText("exercise_name", nodes)?.trim()
                ?: nodes.firstNotNullOfOrNull { byName[norm(it.label)] },
            implement = chosen("set_", listOf("barbell", "dumbbell"), nodes),
            resistanceMode = chosen("mode_", listOf("standard", "chain", "eccentric", "constant_speed"), nodes),
            assistance = chosen("assistance_", listOf("zero", "low", "high"), nodes),
            powerWatts = value("power_watts", nodes),
            calories = value("calories", nodes),
            volume = value("volume", nodes)
        )
    }

    /** Learns a control or value from a point the user picked on the mirrored screen. Returns the updated spec, or null. */
    fun teach(key: String, isReader: Boolean, x: Double, y: Double, nodes: List<UiNode>): JSONObject? {
        val group = if (isReader) "readers" else "actions"
        val hits = nodes.filter { it.contains(x, y) }.sortedBy { it.area }
        val spec = selectors.optJSONObject(group)?.optJSONObject(key) ?: JSONObject()
        if (isReader) {
            val node = hits.firstOrNull { it.text.isNotBlank() } ?: return null
            if (unique(node, nodes)) spec.put("view_ids", JSONArray().put(node.viewId))
            spec.put("region", JSONArray(listOf(node.left - 0.01, node.top - 0.01, node.right + 0.01, node.bottom + 0.01)))
        } else {
            hits.firstOrNull { it.viewId.isNotEmpty() && it.area < 0.25 && unique(it, nodes) }?.let { spec.put("view_ids", JSONArray().put(it.viewId)) }
            spec.put("tap", JSONArray(listOf(x, y)))
        }
        selectors.put(group, (selectors.optJSONObject(group) ?: JSONObject()).put(key, spec))
        return spec
    }

    private fun unique(node: UiNode, nodes: List<UiNode>) = node.viewId.isNotEmpty() && nodes.count { it.viewId == node.viewId } == 1
}
