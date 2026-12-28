package com.opengm.voice

import org.json.JSONObject

data class ParsedAction(
    val action: String,
    val params: Map<String, Any> = emptyMap(),
    val matchedPhrase: String = ""
)

data class ParseResult(
    val matched: Boolean,
    val reason: String? = null,
    val wakeWordMatched: Boolean = false,
    val actions: List<ParsedAction> = emptyList(),
    val raw: String = ""
)

class CommandParser(private val contract: JSONObject) {
    private val unitAliases = mapOf(
        "kg" to "kg", "kgs" to "kg", "kilo" to "kg", "kilos" to "kg", "kilogram" to "kg", "kilograms" to "kg",
        "lb" to "lbs", "lbs" to "lbs", "pound" to "lbs", "pounds" to "lbs"
    )
    private val bandsObj = contract.getJSONObject("pilates_bands")
    private val bandColors: List<String> = bandsObj.keys().asSequence().toList()
    private val commandsObj = contract.getJSONObject("commands")
    private val defaultWake = contract.getJSONObject("wake_word").optString("default", "fred").lowercase()
    private val maxActions = contract.getJSONObject("chaining").optInt("max_actions", 2)
    private val softSeparator = contract.getJSONObject("chaining").optString("soft_separator", " and ")
    private val separators: List<String> = contract.getJSONObject("chaining").getJSONArray("separators").let { arr ->
        (0 until arr.length()).map { arr.getString(it) }
    }

    private val GROUP = Regex("""\$(\d)""")
    private class Natural(val say: Regex, val means: String, val modes: List<String>?)
    private fun words(a: org.json.JSONArray?): List<String>? = a?.let { x -> (0 until x.length()).map { x.getString(it) } }
    private val strip = words(contract.optJSONObject("natural")?.optJSONArray("strip")).orEmpty().map { Regex(it) }
    private val natural: List<Natural> = contract.optJSONObject("natural")?.optJSONArray("rules")?.let { a ->
        (0 until a.length()).map { a.getJSONObject(it) }.map { Natural(Regex(it.getString("say")), it.getString("means"), words(it.optJSONArray("modes"))) }
    }.orEmpty()

    /** What to show somebody who asks what they can say: a title and examples, for one mode. */
    fun help(mode: String): List<Pair<String, List<String>>> = contract.optJSONArray("help")?.let { a -> (0 until a.length()).map { a.getJSONObject(it) } }.orEmpty()
        .filter { words(it.optJSONArray("modes"))?.contains(mode) != false }.map { it.getString("title") to words(it.getJSONArray("say")).orEmpty() }

    fun parse(
        utterance: String,
        mode: String = "free_lift",
        wakeWordEnabled: Boolean = false,
        wakeWord: String = defaultWake,
        bandKeyword: String = "band",
        customPhrases: Map<String, String> = emptyMap(),
        defaultUnit: String = "lbs",
        ringMode: Boolean = false,
        predefinedGuided: Boolean = true,
        guidedPilates: Boolean = true
    ): ParseResult {
        if (utterance.length > 512) return ParseResult(false, "too_long", raw = utterance.take(512))
        var text = normalize(utterance)
        if (text.isEmpty()) return ParseResult(false, "empty", false, emptyList(), utterance)

        val prefixes = mutableListOf("hey ${wakeWord.lowercase()}", wakeWord.lowercase())
        val aliases = contract.getJSONObject("wake_word").optJSONArray("aliases")
        if (aliases != null && wakeWord.lowercase() == defaultWake) {
            for (i in 0 until aliases.length()) {
                val a = aliases.getString(i).lowercase()
                if (a !in prefixes) prefixes.add(a)
            }
        }
        prefixes.sortByDescending { it.length }

        var wakeMatched = false
        for (p in prefixes) {
            if (text == p) return ParseResult(false, "wake_word_only", true, emptyList(), utterance)
            if (text.startsWith("$p ")) {
                wakeMatched = true
                text = text.removePrefix(p).trim(' ', ',', '.')
                break
            }
        }
        if (wakeWordEnabled && !wakeMatched) {
            return ParseResult(false, "missing_wake_word", false, emptyList(), utterance)
        }

        val customNorm = customPhrases.mapKeys { normalize(it.key) }

        fun one(seg: String): List<ParsedAction>? =
            parseSegment(seg, mode, bandKeyword.lowercase(), defaultUnit, ringMode, predefinedGuided, guidedPilates)?.let { listOf(it) }

        fun all(whole: String, custom: Map<String, String>): List<ParsedAction>? {
            fun resolve(seg: String): List<ParsedAction>? {
                val target = custom[seg] ?: return one(seg)
                // Safety phrases must keep their meaning, even with a saved phrase from an older app.
                val builtin = one(seg)
                if (builtin?.singleOrNull()?.action in VoiceGuard.ALWAYS_ALLOWED) return builtin
                if (commandsObj.has(target)) {
                    return if (allowed(target, mode, ringMode, predefinedGuided, guidedPilates)) listOf(ParsedAction(target, emptyMap(), seg)) else null
                }
                // A custom phrase may also stand for a whole spoken command, amounts included.
                return all(normalize(target), emptyMap())
            }
            val found = mutableListOf<ParsedAction>()
            for (seg in splitChained(whole)) {
                var got = resolve(seg)
                if (got == null && seg.contains(softSeparator)) {
                    val halves = seg.split(softSeparator).map { resolve(it.trim()) }
                    if (halves.all { it != null }) got = halves.flatMap { it!! }
                }
                // Never run half of a chain: "change 5 to <garbled> then turn on" must not turn on.
                found += got ?: return null
            }
            return found
        }

        val parsed = all(text, customNorm).orEmpty()
        val tooMany = parsed.size > maxActions
        val actions = if (tooMany) emptyList() else parsed
        val reason = if (actions.isNotEmpty()) null else if (tooMany) "too_many_actions" else "unrecognized_command"
        return ParseResult(actions.isNotEmpty(), reason, wakeMatched, actions, utterance)
    }

    fun isProtectedByDefault(action: String): Boolean {
        return commandsObj.optJSONObject(action)?.optBoolean("protected_default", false) ?: false
    }

    private fun normalize(s: String): String = wordsToDigits(
        s.lowercase().replace('\u2019', '\'')
            .replace(Regex("(?<=\\d)\\.(?=\\d)"), "\u0001") // keep decimal points
            .replace(Regex("[.!?;:,]+"), " ")
            .replace("\u0001", ".")
            .replace(Regex("(?<=[a-z])-(?=[a-z])"), " ") // "twenty-five"
            .replace(Regex("\\s+"), " ").trim()
    )

    private fun splitChained(text: String): List<String> {
        var parts = listOf(text)
        for (sep in separators) {
            parts = parts.flatMap { p ->
                if (p.contains(sep)) p.split(sep).map { it.trim(' ', ',') }.filter { it.isNotEmpty() }
                else listOf(p)
            }
        }
        return parts
    }

    private fun parseNumber(token: String): Double? = token.toDoubleOrNull()?.takeIf { it.isFinite() && it <= 1000 }
    private fun parseUnit(token: String?, def: String): String = unitAliases[token?.lowercase()] ?: def

    private fun allowed(action: String, mode: String, ringMode: Boolean, predefined: Boolean, guidedPilates: Boolean): Boolean {
        val spec = commandsObj.optJSONObject(action) ?: return false
        val modes = spec.optJSONArray("modes") ?: return false
        val okMode = (0 until modes.length()).any { modes.optString(it) == mode }
        if (!okMode) return false
        if (spec.optBoolean("requires_ring_mode", false) && !ringMode) return false
        if (action == "continue_training" && !predefined) return false
        if (action == "more_time_15s" && mode == "pilates" && !guidedPilates) return false
        return true
    }

    /** "2 pink bands and a blue band" gives pink, pink, blue; null when it holds anything that is not a band. */
    private fun bandList(text: String, bandKeyword: String): List<String>? {
        val filler = setOf("and", "a", "an", "the", "to", "another", "more", "band", "bands", bandKeyword, "${bandKeyword}s")
        val out = ArrayList<String>()
        var count = 0
        for (t in text.split(" ").filter { it.isNotEmpty() }) {
            val n = t.toIntOrNull()
            when {
                t in bandColors -> { repeat(maxOf(count, 1)) { out += t }; count = 0 }
                n != null && n in 1..6 -> count = n
                t == "both" || t == "double" -> count = 2
                t !in filler -> return null
            }
        }
        return out.takeIf { it.isNotEmpty() && count == 0 }
    }

    /** The exact wording first, then everyday ways of saying the same thing (the contract's "natural" rules). */
    private fun parseSegment(
        seg: String, mode: String, bandKeyword: String,
        defaultUnit: String, ringMode: Boolean, predefined: Boolean, guidedPilates: Boolean
    ): ParsedAction? {
        fun exact(s: String) = parseExact(s, mode, bandKeyword, defaultUnit, ringMode, predefined, guidedPilates)?.let { ParsedAction(it.action, it.params, seg) }
        exact(seg)?.let { return it }
        val plain = strip.fold(seg.trim(' ', ',')) { s, r -> r.replace(s, "").trim() }
        if (plain != seg) exact(plain)?.let { return it }
        for (rule in natural) {
            if (rule.modes?.contains(mode) == false) continue
            val m = rule.say.matchEntire(plain) ?: continue
            val means = GROUP.replace(rule.means) { g -> m.groupValues.getOrElse(g.groupValues[1].toInt()) { "" } }
            exact(normalize(means))?.let { return it }
        }
        return null
    }

    private fun parseExact(
        rawSeg: String, mode: String, bandKeyword: String,
        defaultUnit: String, ringMode: Boolean, predefined: Boolean, guidedPilates: Boolean
    ): ParsedAction? {
        val seg = rawSeg.trim(' ', ',')
        if (seg.isEmpty()) return null

        Regex("""^(?:change|from)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?\s+to\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$""")
            .matchEntire(seg)?.let { m ->
                val v1 = parseNumber(m.groupValues[1])
                val v2 = parseNumber(m.groupValues[3])
                if (v1 != null && v2 != null && allowed("change_weight", mode, ringMode, predefined, guidedPilates)) {
                    val unit = parseUnit(m.groupValues[4].ifEmpty { m.groupValues[2].ifEmpty { null } }, defaultUnit)
                    return ParsedAction("change_weight", mapOf("from_weight" to v1, "to_weight" to v2, "unit" to unit), seg)
                }
            }

        Regex("""^(?:set extra(?: weight)?(?: to)?|extra weight)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$""")
            .matchEntire(seg)?.let { m ->
                val v = parseNumber(m.groupValues[1])
                if (v != null && allowed("set_extra_weight", mode, ringMode, predefined, guidedPilates)) {
                    return ParsedAction("set_extra_weight", mapOf("weight" to v, "unit" to parseUnit(m.groupValues[2].ifEmpty { null }, defaultUnit)), seg)
                }
            }

        Regex("""^(?:set(?: the)?(?: weight)?(?: to)?|weight)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$""")
            .matchEntire(seg)?.let { m ->
                val v = parseNumber(m.groupValues[1])
                if (v != null && allowed("set_weight", mode, ringMode, predefined, guidedPilates)) {
                    return ParsedAction("set_weight", mapOf("weight" to v, "unit" to parseUnit(m.groupValues[2].ifEmpty { null }, defaultUnit)), seg)
                }
            }

        Regex("""^(?:add|increase by|up|plus)\s+(\d+(?:\.\d+)?)\s*levels?$""").matchEntire(seg)?.let { m ->
            val v = parseNumber(m.groupValues[1])
            if (v != null && allowed("add_levels", mode, ringMode, predefined, guidedPilates)) {
                return ParsedAction("add_levels", mapOf("delta" to v.toInt()), seg)
            }
        }

        Regex("""^(?:remove|decrease by|down|minus)\s+(\d+(?:\.\d+)?)\s*levels?$""").matchEntire(seg)?.let { m ->
            val v = parseNumber(m.groupValues[1])
            if (v != null && allowed("remove_levels", mode, ringMode, predefined, guidedPilates)) {
                return ParsedAction("remove_levels", mapOf("delta" to v.toInt()), seg)
            }
        }

        Regex("""^(?:add|increase by|up|plus)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$""")
            .matchEntire(seg)?.let { m ->
                val v = parseNumber(m.groupValues[1])
                if (v != null && allowed("add_weight", mode, ringMode, predefined, guidedPilates)) {
                    return ParsedAction("add_weight", mapOf("delta" to v, "unit" to parseUnit(m.groupValues[2].ifEmpty { null }, defaultUnit)), seg)
                }
            }

        Regex("""^(?:remove|decrease by|drop|down|minus)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?$""")
            .matchEntire(seg)?.let { m ->
                val v = parseNumber(m.groupValues[1])
                if (v != null && allowed("remove_weight", mode, ringMode, predefined, guidedPilates)) {
                    return ParsedAction("remove_weight", mapOf("delta" to v, "unit" to parseUnit(m.groupValues[2].ifEmpty { null }, defaultUnit)), seg)
                }
            }

        if (mode == "pilates") {
            if (seg in setOf("remove all bands", "clear bands", "all bands off", "remove all ${bandKeyword}s")) {
                return ParsedAction("remove_all_bands", emptyMap(), seg)
            }
            Regex("""^(add|remove|set)\s+(?:bands?\s+)?(.+)$""").matchEntire(seg)?.let { m ->
                val verb = m.groupValues[1]
                val tokens = bandList(m.groupValues[2], bandKeyword)
                if (tokens != null) {
                    val action = when (verb) { "add" -> "add_band"; "remove" -> "remove_band"; else -> "set_bands" }
                    val maxKg = tokens.sumOf { bandsObj.getJSONObject(it).getDouble("max_kg") }
                    return ParsedAction(action, mapOf("bands" to tokens, "max_kg" to maxKg), seg)
                }
            }
        }

        val resModes = contract.getJSONObject("resistance_modes")
        for (k in resModes.keys()) {
            val spec = resModes.getJSONObject(k)
            val aliases = spec.getJSONArray("aliases")
            for (i in 0 until aliases.length()) {
                val a = normalize(aliases.getString(i))
                if (seg in setOf("set $a", "set $a mode", "$a mode") && allowed("set_mode", mode, ringMode, predefined, guidedPilates)) {
                    return ParsedAction("set_mode", mapOf("mode" to k, "api_value" to spec.getInt("api_value")), seg)
                }
            }
        }

        val assistModes = contract.getJSONObject("assistance_modes")
        for (k in assistModes.keys()) {
            val spec = assistModes.getJSONObject(k)
            val aliases = spec.getJSONArray("aliases")
            for (i in 0 until aliases.length()) {
                val a = normalize(aliases.getString(i))
                if (seg in setOf("set $a", a) && allowed("set_assistance", mode, ringMode, predefined, guidedPilates)) {
                    return ParsedAction("set_assistance", mapOf("level" to k, "level_value" to spec.getInt("level")), seg)
                }
            }
        }

        val phrases = mutableListOf<Pair<String, String>>()
        for (action in commandsObj.keys()) {
            val arr = commandsObj.getJSONObject(action).optJSONArray("phrases") ?: continue
            for (i in 0 until arr.length()) {
                phrases.add(normalize(arr.getString(i)) to action)
            }
        }
        phrases.sortByDescending { it.first.length }
        for ((p, action) in phrases) {
            if (seg == p && allowed(action, mode, ringMode, predefined, guidedPilates)) {
                return ParsedAction(action, emptyMap(), p)
            }
        }
        return null
    }

    companion object {
        private val numberWords = mapOf(
            "zero" to 0, "one" to 1, "two" to 2, "three" to 3, "four" to 4, "five" to 5,
            "six" to 6, "seven" to 7, "eight" to 8, "nine" to 9, "ten" to 10,
            "eleven" to 11, "twelve" to 12, "thirteen" to 13, "fourteen" to 14, "fifteen" to 15,
            "sixteen" to 16, "seventeen" to 17, "eighteen" to 18, "nineteen" to 19, "twenty" to 20,
            "thirty" to 30, "forty" to 40, "fifty" to 50, "sixty" to 60, "seventy" to 70, "eighty" to 80, "ninety" to 90
        )

        /** Rewrites spoken numbers as digits ("one hundred thirty five" -> "135", "two point five" -> "2.5"). */
        fun wordsToDigits(text: String): String {
            val t = text.split(" ")
            fun n(i: Int): Int? = t.getOrNull(i)?.let { numberWords[it] }
            val out = mutableListOf<String>()
            var i = 0
            while (i < t.size) {
                val aHundred = t[i] == "a" && t.getOrNull(i + 1) == "hundred"
                val first = if (aHundred) 1 else n(i)
                if (first == null) { out.add(t[i]); i++; continue }
                var total: Int = first
                var last = total
                i++
                if (t.getOrNull(i) == "hundred" && total in 1..9) {
                    total *= 100; last = 100; i++
                    if (t.getOrNull(i) == "and" && n(i + 1) != null) i++
                    n(i)?.takeIf { it > 0 }?.let { last = it; total += it; i++ }
                }
                if (last in 20..90) n(i)?.takeIf { it in 1..9 }?.let { total += it; i++ }
                var value = "$total"
                if (t.getOrNull(i) == "point") n(i + 1)?.takeIf { it <= 9 }?.let { value += ".$it"; i += 2 }
                out.add(value)
            }
            return out.joinToString(" ")
        }
    }
}
