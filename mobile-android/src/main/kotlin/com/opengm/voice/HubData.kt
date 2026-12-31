package com.opengm.voice

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.io.IOException
import java.text.NumberFormat
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/** A value from Open Manager's answers. Missing pieces read as empty, never crash. */
class J(value: Any?) {
    val v: Any? = if (value == JSONObject.NULL) null else value
    operator fun get(key: String) = J((v as? JSONObject)?.opt(key))
    operator fun get(i: Int) = J((v as? JSONArray)?.let { if (i in 0 until it.length()) it.opt(i) else null })
    val exists get() = v != null
    val text: String get() = when (val x = v) {
        is String -> x
        is Number -> x.toDouble().let { if (it == Math.rint(it) && Math.abs(it) < 1e15) x.toLong().toString() else x.toString() }
        else -> ""
    }
    val number: Double get() = ((v as? Number)?.toDouble() ?: text.toDoubleOrNull() ?: 0.0).let { if (it.isNaN() || it.isInfinite()) 0.0 else it }
    val long: Long get() = (v as? Number)?.toLong() ?: text.toLongOrNull() ?: 0
    val int: Int get() = long.toInt()
    val bool: Boolean get() = v == true || v is Number && number != 0.0
    val list: List<J> get() = (v as? JSONArray)?.let { a -> (0 until a.length()).map { J(a.opt(it)) } }.orEmpty()
    val texts: List<String> get() = list.map { it.text }
    val dict: Map<String, J> get() = (v as? JSONObject)?.let { o -> o.keys().asSequence().associateWith { J(o.opt(it)) } }.orEmpty()
    /** A whole number with separators, as "1,240". */
    val count: String get() = figure(number, 0)
    /** Without needless decimals, as "42.5" or "40". */
    val short: String get() = figure(number, 1)
    /** "2026-12-26T01:07" as "Dec 26". */
    val day: String get() = date(text)?.format(DAY) ?: text

    companion object {
        val DAY: DateTimeFormatter = DateTimeFormatter.ofPattern("MMM d", Locale.ENGLISH)
        fun date(s: String): LocalDate? = runCatching { LocalDate.parse(s.take(10)) }.getOrNull()
        fun figure(n: Double, decimals: Int): String = NumberFormat.getNumberInstance().apply { maximumFractionDigits = decimals }.format(n)
        fun parse(s: String): J = J(runCatching { JSONTokener(s).nextValue() }.getOrNull()?.takeIf { it is JSONObject || it is JSONArray })
        /** A number someone typed, with a comma or a point. */
        fun typed(s: String): Double? = s.trim().replace(',', '.').toDoubleOrNull()?.takeIf { !it.isNaN() && !it.isInfinite() }
    }
}

class HubError(message: String, val code: Int = 0) : IOException(message)

/** Reads and changes what the Hub shows, through Open Manager on the paired computer. Never call it on the main thread. */
class HubClient(private val send: (method: String, path: String, body: JSONObject?, revision: String) -> Pair<Int, String>) {
    private val answers = ConcurrentHashMap<String, J>()
    /** Exercise name to its Speediance number. */
    @Volatile var library: Map<String, String> = emptyMap()
    /** Someone signed in, signed out or changed the units, so an open draft no longer belongs here. */
    @Volatile var onSessionChange: () -> Unit = {}

    operator fun get(path: String): J = answers[path] ?: J(null)
    fun loaded(path: String) = answers.containsKey(path)
    val connected get() = this["account"]["connected"].bool
    val unit get() = this["account"]["unit"].text.ifEmpty { "kg" }
    val lbs get() = unit == "lbs"
    private val revision get() = this["account"]["session_revision"].text

    fun refreshAccount() {
        val account = api("account")
        if (!account["connected"].exists || account["unit"].text !in listOf("kg", "lbs")) throw HubError("Open Manager did not return account settings. Restart it on your computer.")
        val old = this["account"]
        if (loaded("account") && listOf("session_revision", "connected", "unit").any { old[it].v != account[it].v }) {
            answers.clear(); library = emptyMap(); onSessionChange()
        }
        answers["account"] = account
    }

    fun api(path: String, method: String = "GET", body: JSONObject? = null): J {
        if (method != "GET" && !loaded("account")) refreshAccount()
        val (code, text) = send(method, "/api/v1/$path", body, if (method == "GET") "" else revision)
        if (code == 409 && method != "GET") runCatching { refreshAccount() }
        val answer = J.parse(text)
        if (code !in 200..299) throw HubError(answer["error"].text.ifEmpty { "Open Manager answered $code." }, code)
        if (!answer.exists) throw HubError("Open Manager returned an unexpected response. Check the result before trying again.")
        return answer
    }

    /** A file, such as a table to open elsewhere. */
    fun download(path: String): String {
        val (code, text) = send("GET", "/api/v1/$path", null, "")
        if (code != 200) throw HubError(J.parse(text)["error"].text.ifEmpty { "Could not make that file." }, code)
        return text
    }

    fun load(vararg paths: String) { for (p in paths) if (p == "account") refreshAccount() else answers[p] = api(p) }

    fun signIn(email: String, password: String, region: String) {
        api("account/login", "POST", JSONObject().put("email", email).put("password", password).put("region", region))
        refreshAccount()
        if (!connected) throw HubError("You are not signed in yet. Try again.")
    }

    /** Whether this sign-in's history still has to be brought in since the app opened. */
    val behind get() = connected && fresh != revision
    fun caughtUp() { fresh = revision }

    /** Copies finished sessions from Speediance, a few at a time. */
    fun sync(progress: (String) -> Unit): Int {
        var read = 0; var left = 0
        do {
            val r = api("history/sync", "POST"); val remaining = r["remaining"].int
            if (!r["read"].exists || !r["remaining"].exists || remaining < 0 || left > 0 && remaining >= left)
                throw HubError("History sync paused because no progress was reported. Try syncing again later.")
            read += r["read"].int; left = remaining
            progress(if (left > 0) "Copying your sessions: $read done, $left to go." else "")
        } while (left > 0)
        caughtUp()
        return read
    }

    fun loadLibrary() {
        if (library.isNotEmpty()) return
        library = api("library?limit=2000&hidden=1")["exercises"].list.groupBy { it["name"].text }.flatMap { (name, group) ->
            group.map { (if (group.size > 1) "$name (${it["exercise_id"].text})" else name) to it["exercise_id"].text }
        }.toMap()
    }

    fun exerciseId(name: String): String = library[name] ?: throw HubError("Pick an exercise from the list.")

    /** Builds editable exercises from a saved workout or an exported file. */
    fun items(list: List<J>, unit: String): List<WorkoutItem> {
        fun id(e: J) = (if (e["exercise_id"].exists) e["exercise_id"] else e["id"]).text
        if (list.size > 50) throw HubError("Speediance allows 50 exercises in one workout.")
        if (list.any { (id(it).toLongOrNull() ?: 0) <= 0 }) throw HubError("A workout is missing an exercise number.")
        val facts = list.map(::id).distinct().associateWith { one ->
            try { api("exercises/${escape(one)}") } catch (e: HubError) { if (e.code == 404) J(JSONObject().put("unavailable", true)) else throw e }
        }
        return list.map { WorkoutItem.restored(it, facts.getValue(id(it)), unit, lbs) }
    }

    fun open(code: String): HubDraft {
        refreshAccount()
        val w = api("workouts/${escape(code)}")
        if (w["id"].long <= 0) throw HubError("Speediance did not return a workout ID. Refresh the list and try again.")
        return HubDraft(w["id"].long, w["name"].text, items(w["exercises"].list, w["unit"].text).toMutableList())
    }

    /** Returns the saved workout's number. */
    fun save(d: HubDraft): Long {
        val r = api(d.id?.let { "workouts/$it" } ?: "workouts", if (d.id == null) "POST" else "PUT", d.body())
        val id = r["id"].long
        if (!r["saved"].bool || id <= 0 || d.id != null && d.id != id) throw HubError("Check your workouts before trying again. The save was not confirmed.")
        return id
    }

    companion object {
        @Volatile private var fresh = ""
        fun escape(s: String): String = java.net.URLEncoder.encode(s, "UTF-8").replace("+", "%20")
    }
}

class WorkoutSet(var reps: Int, var weight: Double, var rest: Int, var mode: Int = 1, var unit: String = "reps") {
    fun copy() = WorkoutSet(reps, weight, rest, mode, unit)
    fun body(): JSONObject = JSONObject().put("reps", reps).put("weight", weight).put("rest", rest).put("mode", mode).put("unit", unit)

    companion object {
        fun from(j: J): WorkoutSet {
            fun value(key: String, fallback: Double?, range: IntRange, whole: Boolean = true): Double {
                val x = if (j[key].text.isEmpty()) fallback else J.typed(j[key].text)
                if (x == null || x < range.first || x > range.last || whole && x != Math.rint(x)) throw HubError("A set has an invalid target, weight, rest time or resistance mode.")
                return x
            }
            return WorkoutSet(value("reps", null, 1..9999).toInt(), value("weight", 0.0, 0..250, false), value("rest", 60.0, 0..600).toInt(),
                value("mode", 1.0, 1..3).toInt(), if (j["unit"].text == "sec") "sec" else "reps")
        }
    }
}

/** What a set may hold: the same limits as the Mac and web builders. */
class SetRules(var weight: ClosedFloatingPointRange<Double>, var step: Double, var reps: IntRange, val rest: IntRange, var startWeight: Double, var startReps: Int, val startRest: Int)

class WorkoutItem(f: J) {
    val exerciseId = f["exercise_id"].text
    val name = f["name"].text
    val muscle = f["muscle"].text
    val oneSide = f["one_side_at_a_time"].bool
    val unavailable = f["unavailable"].bool
    private val barbell = f["barbell"].bool
    val vita = f["vita"].bool
    val goal = f["goal"].text   // reps, sec or kcal; empty when each set can choose
    val presets = f["presets"].list.map { it.int }.filter { it != -1 && it in PRESETS }
    val coaches = f["coaches"].list.map { it["id"].long to it["name"].text }
    val cable = f["cable_position"].text.toIntOrNull()
    private val met = f["met"].number.takeIf { it > 0 } ?: 5.0
    var coach: Long? = (coaches.firstOrNull { it.first == f["preferred_variant_id"].long } ?: coaches.firstOrNull())?.first
    var preset = -1
    val sets = mutableListOf<WorkoutSet>()

    fun rules(lbs: Boolean): SetRules {
        val r = when (preset) {
            0 -> SetRules(1.0..250.0, 1.0, 1..99, 0..300, 10.0, 10, 60)
            1 -> SetRules(9.0..13.0, 1.0, 8..12, 45..120, 13.0, 12, 60)
            3 -> SetRules(15.0..20.0, 1.0, 13..20, 30..180, 17.0, 15, 45)
            5 -> SetRules(4.0..9.0, 1.0, 2..8, 60..180, 7.0, 6, 90)
            else -> {
                val w = if (lbs) (if (oneSide) 8.0..110.0 else 15.0..220.0) else if (oneSide) 3.5..50.0 else if (barbell) 7.0..100.0 else 3.5..100.0
                SetRules(w, if (lbs) 1.0 else 0.5, 1..99, 0..300, 10.0.coerceIn(w), 10, 60)
            }
        }
        if (vita) { r.weight = 1.0..10.0; r.step = 1.0; r.startWeight = 5.0 }
        if (goal == "kcal") r.reps = 1..9999
        if (goal == "sec") { r.reps = 1..3600; if (preset == -1) r.startReps = 30 }
        return r
    }

    /** Three sets at the weight Speediance suggests. */
    fun fillStart(lbs: Boolean, suggested: Double) {
        val r = rules(lbs); val w = if (suggested > 0) (Math.rint(suggested / r.step) * r.step).coerceIn(r.weight) else r.startWeight
        sets.clear(); repeat(if (oneSide) 6 else 3) { sets += WorkoutSet(r.startReps, w, r.startRest, unit = if (goal == "sec") "sec" else "reps") }
    }

    fun use(p: Int, lbs: Boolean) {
        if (p == preset) return
        preset = p; val r = rules(lbs)
        for (s in sets) { s.weight = r.startWeight; s.reps = r.startReps; s.rest = r.startRest }
    }
    fun addSet() { sets += sets.takeLast(if (oneSide) 2 else 1).map { it.copy() } }
    val fewest get() = if (oneSide) 2 else 1
    fun dropSet(i: Int) { if (sets.size <= fewest) return; val from = if (oneSide) i / 2 * 2 else i; repeat(fewest) { if (from < sets.size) sets.removeAt(from) } }
    fun setName(i: Int) = if (oneSide) "${i / 2 + 1} ${if (i % 2 == 0) "L" else "R"}" else "${i + 1}"

    fun unitOf(s: WorkoutSet) = goal.ifEmpty { s.unit }
    fun active(): Double = sets.sumOf { when (unitOf(it)) { "sec" -> it.reps.toDouble(); "reps" -> it.reps * 3.0; else -> 0.0 } }
    fun volume(): Double = if (vita || preset != -1) 0.0 else sets.sumOf { if (unitOf(it) == "reps") it.reps * it.weight else 0.0 }
    fun calories() = met * 70 * active() / 3600

    fun body(): JSONObject = JSONObject().put("exercise_id", exerciseId).put("name", name).put("preset_id", preset).put("both_sides_listed", true)
        .put("sets", JSONArray(sets.map { it.body() })).apply { coach?.let { put("variant_id", it) } }

    /** The same row the web and Mac versions put in a file. */
    fun fileRow(): JSONObject = JSONObject().put("id", exerciseId.toLongOrNull() ?: 0).put("title", name).put("preset", preset).put("isUnilateralExpanded", oneSide)
        .put("both_sides_listed", true).put("sets", JSONArray(sets.map { it.body() })).apply {
            coach?.let { put("variant_id", it) }; if (vita) put("level", true); if (unavailable) put("unavailable", true)
        }

    companion object {
        val PRESETS = mapOf(-1 to "Your own weights", 0 to "Rep maximum", 1 to "Gain muscle", 3 to "Stamina", 5 to "Strength")

        fun convert(w: Double, from: String, lbs: Boolean): Double =
            if (from.isEmpty() || (from == "lbs") == lbs) w else if (lbs) Math.round(w * 2.2).toDouble() else Math.round(w / 2.2 * 2) / 2.0

        fun restored(e: J, facts: J, unit: String, lbs: Boolean): WorkoutItem {
            val source = unit.lowercase(Locale.ROOT)
            if (source !in listOf("", "kg", "lbs")) throw HubError("Use kg or lbs as the workout unit.")
            val known = if (!facts["unavailable"].bool) facts else {
                val name = e["name"].text.ifEmpty { e["title"].text }
                if (name.isEmpty()) throw HubError("This workout has an exercise that is not in your Speediance library.")
                J(JSONObject().put("exercise_id", (if (e["exercise_id"].exists) e["exercise_id"] else e["id"]).text).put("name", name).put("unavailable", true)
                    .put("vita", e["level"].bool).put("one_side_at_a_time", e["one_side_at_a_time"].bool || e["isUnilateralExpanded"].bool))
            }
            val x = WorkoutItem(known)
            (if (e["preset_id"].exists) e["preset_id"] else e["preset"]).let { if (it.exists) x.preset = it.text.toIntOrNull()?.takeIf { n -> n >= -1 } ?: throw HubError("Check the exercise preset.") }
            (if (e["variant_id"].exists) e["variant_id"] else e["selectedVariantId"]).let { if (it.exists) x.coach = it.text.toLongOrNull()?.takeIf { n -> n > 0 } ?: throw HubError("Check the selected coach.") }
            for (row in e["sets"].list) {
                val s = WorkoutSet.from(row)
                if (x.goal == "sec") s.unit = "sec"
                if (x.preset == -1 && !x.vita) s.weight = convert(s.weight, source, lbs)
                val most = if (x.goal == "kcal") 9999 else if (s.unit == "sec") 3600 else 999
                val whole = s.weight == Math.rint(s.weight)
                if (s.reps > most || s.weight !in 0.0..250.0 || x.vita && !(whole && s.weight in 1.0..10.0) || x.preset != -1 && !whole) throw HubError("Check the sets for ${x.name}.")
                x.sets += s
                if (x.oneSide && !e["both_sides_listed"].bool && !e["isUnilateralExpanded"].bool) x.sets += s.copy()
            }
            if (x.sets.isEmpty()) throw HubError("${x.name} has no sets.")
            return x
        }
    }
}

class HubDraft(var id: Long? = null, var name: String = "Custom workout", val items: MutableList<WorkoutItem> = mutableListOf()) {
    fun body(): JSONObject = JSONObject().put("name", name.trim().ifEmpty { "Custom workout" }).put("exercises", JSONArray(items.map { it.body() }))
    fun file(unit: String): JSONObject = JSONObject().put("name", name).put("unit", unit).put("exercises", JSONArray(items.map { it.fileRow() }))
    /** Compares two states of the same draft. */
    fun print() = body().toString()
    val unavailable get() = items.any { it.unavailable }

    fun facts(unit: String): String {
        val rest = items.sumOf { x -> x.sets.sumOf { it.rest } }; val seconds = rest + items.sumOf { it.active() }
        val volume = items.sumOf { it.volume() }; val calories = items.sumOf { it.calories() }
        return listOfNotNull("${items.size} of 50 exercises", if (seconds > 0) "about ${maxOf(1, Math.round(seconds / 60))} min" else null,
            if (volume > 0) "${J.figure(volume, 0)} $unit" else null, if (calories >= 1) "${J.figure(calories, 0)} kcal" else null).joinToString(", ")
    }

    companion object {
        /** The workouts in a file, each checked for the parts it must have. */
        fun read(text: String): List<J> {
            if (text.length > 8 * 1024 * 1024) throw HubError("Choose a workout file of 8 MB or less.")
            val j = J.parse(text); val all = if (j["exercises"].exists) listOf(j) else j.list
            if (all.isEmpty() || all.any { it["exercises"].list.isEmpty() }) throw HubError("That is not an Open GM workout.")
            return all
        }
    }
}

/** Finished sets in one line, as "10 × 40, 8 × 42.5, L 12 in 20 s". */
fun setText(sets: List<J>): String = sets.joinToString(", ") { s ->
    val side = s["side"].text.let { if (it.isEmpty()) "" else "$it " }; val reps = s["reps"].int; val sec = s["seconds"].number
    side + if (reps > 0 && sec > 0) "$reps in ${s["seconds"].short} s" else if (reps > 0) "$reps × ${s["weight"].short}" else "${s["seconds"].short} s"
}
