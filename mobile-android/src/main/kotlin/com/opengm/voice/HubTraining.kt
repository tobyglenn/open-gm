package com.opengm.voice

import android.app.AlertDialog
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import org.json.JSONObject
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.util.Locale

/** The calendar you can plan on, and the progress page. */
class HubTraining(private val ui: HubActivity) {
    private val hub get() = ui.hub
    private val today: LocalDate get() = LocalDate.now()

    // Calendar

    private var month = YearMonth.now()
    private var day = LocalDate.now()
    private val sets = mutableMapOf<String, String>()
    private fun path() = "calendar?month=$month"
    private val workouts get() = hub["workouts"]["workouts"].list

    fun loadCalendar() { val at = path(); val picked = day
        ui.work {
            hub.load("account", at); if (hub.connected) hub.load("workouts")
            for (x in hub[at]["days"][picked.toString()]["done"].list) if (x["source"].text == "speediance" && x["id"].text !in sets) runCatching {
                val s = hub.api("history/sessions/${HubClient.escape(x["id"].text)}"); val text = s["exercises"].list.joinToString("\n") { "${it["name"].text}: ${setText(it["sets"].list)}" }
                ui.runOnUiThread { sets[x["id"].text] = text }
            }
        }
    }
    private fun show(d: LocalDate) { day = d; month = YearMonth.from(d); ui.draw(); loadCalendar() }

    /** Open Manager checks both dates before it removes an existing booking. */
    private fun schedule(code: String, to: LocalDate, on: Boolean = true, from: LocalDate? = null, done: String) = ui.work({ ui.say(done); if (on) show(to) else loadCalendar() }) {
        val b = JSONObject().put("date", to.toString()).put("code", code).put("scheduled", on)
        if (from != null && from >= today) b.put("from_date", from.toString())
        if (!hub.api("calendar", "POST", b)["saved"].bool) throw HubError("Speediance did not confirm the calendar change. Refresh before trying again.")
    }

    private fun mark(p: J): Triple<String, String, Int> = when (p["status"].text) {
        "done" -> Triple("✓", "Done", ui.green); "different" -> Triple("⇄", "You did something else", ui.amber); "missed" -> Triple("✕", "Missed", Color.rgb(248, 113, 113))
        else -> Triple("○", if (p["yours"].bool) "Planned" else "Planned by a Speediance program", ui.textMuted)
    }

    fun calendar() = with(ui) {
        val data = hub[path()]; val all = data["days"].dict; val unit = data["unit"].text
        val sunday = getSharedPreferences("hub", 0).getBoolean("sunday", java.time.temporal.WeekFields.of(Locale.getDefault()).firstDayOfWeek == java.time.DayOfWeek.SUNDAY)
        section(month.format(MONTH)) {
            addView(sectionRow(small("Previous") { month = month.minusMonths(1); day = if (month == YearMonth.now()) today else month.atDay(1); show(day) }, small("Today") { show(today) }, small("Next") { month = month.plusMonths(1); day = if (month == YearMonth.now()) today else month.atDay(1); show(day) }))
            val names = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun").let { if (sunday) listOf("Sun") + it.dropLast(1) else it }
            fun row() = LinearLayout(ui).also { addView(it) }
            fun LinearLayout.cell(v: View, high: Int) = addView(v, LinearLayout.LayoutParams(0, high, 1f).apply { setMargins(dp(2), dp(2), dp(2), dp(2)) })
            row().apply { for (n in names) cell(label(n, 11f, textMuted).apply { gravity = Gravity.CENTER }, -2) }
            val first = month.atDay(1); val lead = if (sunday) first.dayOfWeek.value % 7 else first.dayOfWeek.value - 1
            for (week in (List(lead) { 0 } + (1..month.lengthOfMonth())).chunked(7)) row().apply { for (n in week + List(7 - week.size) { 0 }) {
                if (n == 0) { cell(View(ui), dp(50)); continue }
                val d = month.atDay(n); val on = all[d.toString()] ?: J(null)
                val marks = on["done"].list.map { Triple("✓", "${it["title"].text} done", green) } + on["planned"].list.filter { it["status"].text != "done" }.map { p -> mark(p).let { Triple(it.first, "${p["title"].text} ${it.second}", it.third) } }
                cell(LinearLayout(ui).apply {
                    orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; background = rounded(if (d == today) greenDark else bg, if (d == day) green else stroke, 8); isClickable = true
                    contentDescription = d.format(J.DAY) + (if (marks.isEmpty()) ", nothing" else marks.joinToString("") { ", ${it.second}" }) + if (d == day) ", selected" else ""
                    addView(label("$n", 13f, if (d == today) Color.WHITE else textMuted, d == today).apply { gravity = Gravity.CENTER; importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO })
                    addView(LinearLayout(ui).apply { gravity = Gravity.CENTER; minimumHeight = dp(16); importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS; for (m in marks.take(3)) addView(label(m.first, 12f, m.third, true)) })
                    setOnClickListener { show(d) }
                }, dp(50))
            } }
            val plans = all.values.flatMap { it["planned"].list }; fun n(s: String) = plans.count { it["status"].text == s }
            addView(dim("${all.values.sumOf { it["done"].list.size }} completed this month." + listOf(n("done") to "done as planned", n("different") to "swapped for something else", n("missed") to "missed", n("planned") to "still ahead").filter { it.first > 0 }.joinToString("") { " ${it.first} ${it.second}." }).apply { setPadding(0, dp(8), 0, dp(4)) })
            addView(toggle("Week starts on Sunday", "", sunday) { getSharedPreferences("hub", 0).edit().putBoolean("sunday", it).apply(); draw() })
        }
        val on = all[day.toString()] ?: J(null)
        section(day.format(LONG)) {
            if (on["planned"].list.isEmpty() && on["done"].list.isEmpty()) addView(dim(if (day < today) "Nothing planned or done." else "Nothing planned yet."))
            for (p in on["planned"].list) {
                val code = p["code"].text; val yours = p["yours"].bool && code.isNotEmpty(); val title = p["title"].text; val from = day; val acts = mutableListOf<Triple<String, Int, () -> Unit>>()
                if (yours || code.isNotEmpty() && workouts.any { it["code"].text == code }) acts += small("Look") { HubWorkouts(ui).preview(code, title) }
                if (yours && day >= today && p["status"].text != "done") {
                    acts += small("Move") { date(from) { to -> if (to < today) say("Pick today or a later day.", true) else if (to != from) schedule(code, to, from = from, done = "Moved to ${to.format(J.DAY)}.") } }
                    acts += small("Take off") { ask("Take $title off ${from.format(J.DAY)}?", "Take it off") { schedule(code, from, false, done = "Taken off the calendar.") } }
                } else if (yours && p["status"].text == "missed") acts += small("Do it today") { schedule(code, today, done = "Added to today.") }
                addView(entry(title, mark(p).second, *acts.toTypedArray()))
            }
            for (x in on["done"].list) addView(entry("✓ ${x["title"].text}", listOfNotNull(if (x["duration_min"].number > 0) "${x["duration_min"].count} min" else null, if (x["volume"].number > 0) "${x["volume"].count} $unit" else null, if (x["calories"].number > 0) "${x["calories"].count} kcal" else null).joinToString(", ") + sets[x["id"].text]?.let { "\n$it" }.orEmpty()))
            if (day >= today && workouts.isNotEmpty()) addView(fullButton("Add a workout", green, bg) { val to = day; AlertDialog.Builder(ui).setTitle("Add to ${to.format(J.DAY)}").setItems(workouts.map { it["name"].text }.toTypedArray()) { _, i -> schedule(workouts[i]["code"].text, to, done = "Added to ${to.format(J.DAY)}.") }.show() })
        }
        if (hub.loaded("account") && !hub.connected) signInCard("Sign in to Speediance to see your workouts and plan them.")
    }

    // Progress

    private var note = ""
    private var measure = "volume"
    private var exercise = ""
    private var shown = 10
    private var records = 8
    private val open = mutableMapOf<String, J>()
    private fun weeks() = "history/analytics?weeks=${ui.value("weeks", "12")}"
    private fun one() = "history/exercises/${HubClient.escape(exercise)}"

    private fun read() { hub.load("account", weeks(), "history/sessions"); if (exercise.isEmpty()) exercise = hub[weeks()]["records"][0]["exercise_id"].text; if (exercise.isNotEmpty()) hub.load(one()) }
    fun loadProgress() = ui.work({ if (hub.behind) sync(false) }) { read() }
    private fun sync(asked: Boolean) { hub.caughtUp(); var n = 0
        ui.work({ note = ""; if (asked) ui.say(if (n > 0) "$n session${if (n == 1) "" else "s"} copied." else "Your history is up to date.") }) {
            try { n = hub.sync { s -> ui.runOnUiThread { note = s; ui.draw() } }; read() } catch (e: Exception) { ui.runOnUiThread { note = "" }; throw e }
        }
    }

    fun progress() = with(ui) {
        val data = hub[weeks()]; val unit = data["unit"].text.ifEmpty { "kg" }; val rows = data["weeks"].list
        content.addView(dim(note.ifEmpty { if (data["synced_to"].exists) "Up to date through ${data["synced_to"].day}." else "Your finished training." }))
        content.addView(columns(choice("weeks", "Period", RANGES, "12") { reload() }, if (hub.connected || !hub.loaded("account")) fullButton("Sync now", green, bg) { sync(true) }.apply { isEnabled = !busy } else fullButton("Sign in", green, bg) { signIn() }).apply { setPadding(0, 0, 0, dp(12)) })
        section("Last 4 full weeks") {
            val full = rows.dropLast(1); val now = full.takeLast(4); val before = full.dropLast(4).takeLast(4)
            addView(figures(*listOf("sessions" to "Sessions", "minutes" to "Minutes", "volume" to "Volume ($unit)", "calories" to "Calories").map { (k, name) ->
                val a = now.sumOf { it[k].number }; val b = before.sumOf { it[k].number }; val pct = if (b > 0) Math.round((a - b) / b * 100) else null
                Triple(name, J.figure(a, 0), if (pct == null) "Nothing earlier to compare" else if (pct == 0L) "Same as the 4 weeks before" else "${if (pct > 0) "Up" else "Down"} ${Math.abs(pct)}% on the 4 weeks before")
            }.toTypedArray()))
        }
        section("Per week") {
            addView(sectionRow(*listOf("volume" to "Volume", "minutes" to "Time", "calories" to "Calories", "sessions" to "Sessions").map { (k, name) -> small(name, if (k == measure) greenDark else surfaceAlt) { measure = k; draw() } }.toTypedArray()))
            val points = rows.mapNotNull { w -> J.date(w["week"].text)?.let { it to w[measure].number } }; val word = mapOf("volume" to unit, "minutes" to "min", "calories" to "kcal", "sessions" to "sessions")[measure]
            if (points.none { it.second > 0 }) addView(dim(if (hub.loaded(weeks())) "No training in this period yet." else "Loading your history.")) else {
                fun say(i: Int) = "${J.figure(points[i].second, 0)} $word, week of ${points[i].first.format(J.DAY)}"
                val line = strong(say(points.lastIndex)); addView(line); addView(HubChart(ui, points, true, "$measure per week") { i -> i?.let { line.text = say(it) } }); addView(dim("Touch a bar to read its week."))
            }
        }
        section("Training days, last 12 months") { if (J.date(data["heatmap"]["start"].text) == null) addView(dim("Your training days appear here.")) else { addView(HubHeatMap(ui, data["heatmap"])); addView(dim("${data["heatmap"]["days"].dict.size} training days. A stronger color means more minutes.")) } }
        section("Sets per muscle") { val m = data["muscles"].dict.map { it.key to it.value.number }.sortedByDescending { it.second }; addView(if (m.isEmpty()) dim("No sets in this period yet.") else ranked(m)) }
        section("Personal records", "Pick an exercise to see every session of it.") {
            val all = data["records"].list; val find = text("record-find"); val found = all.filter { it["name"].text.contains(find, true) }
            addView(field("record-find", "Search exercises") { content.removeCallbacks(again); content.postDelayed(again, 250) })
            if (found.isEmpty()) addView(dim(if (all.isEmpty()) "Records appear after your first sync." else "No exercise matches."))
            for (r in found.take(records)) { val id = r["exercise_id"].text
                addView(entry(r["name"].text, listOf(r["muscle"].text, if (r["weight"].number > 0) "${r["weight"].short} $unit × ${r["weight_reps"].int}" else "Timed", if (r["one_rep_max"].number > 0) "est. max ${r["one_rep_max"].short}" else "", r["weight_date"].day).filter { it.isNotEmpty() }.joinToString(", "))
                    .apply { isClickable = true; if (id == exercise) background = rounded(surfaceAlt, green, 12); setOnClickListener { exercise = id; work { hub.load(one()) } } }) }
            if (found.size > records) addView(fullButton("Show all ${found.size}", surfaceAlt, textPrimary) { records = 500; draw() })
        }
        if (exercise.isNotEmpty()) hub[one()].let { x -> section(x["name"].text.ifEmpty { "Exercise" }) {
            addView(segments("record-measure", listOf("top_weight" to "Top weight", "one_rep_max" to "Est. max", "volume" to "Volume"))); val key = value("record-measure", "top_weight")
            val points = x["sessions"].list.mapNotNull { s -> J.date(s["date"].text)?.let { it to s[key].number } }
            if (points.isEmpty()) addView(dim(if (hub.loaded(one())) "No sessions yet." else "Loading.")) else {
                fun say(i: Int) = "${J.figure(points[i].second, 1)} $unit, ${points[i].first.format(J.DAY)}"
                val line = strong(say(points.lastIndex)); addView(line); addView(HubChart(ui, points, false, "${x["name"].text} over time") { i -> i?.let { line.text = say(it) } })
                for (s in x["sessions"].list.takeLast(5).reversed()) addView(label("${s["date"].day}: ${setText(s["sets"].list)}", 13f, textMuted).apply { setPadding(0, dp(4), 0, dp(4)) })
            }
        } }
        section("Sessions, set by set") {
            val all = hub["history/sessions"]["sessions"].list
            if (all.isEmpty()) addView(dim(if (hub.connected) "No sessions yet. Sync to bring them in." else "Sign in to Speediance to bring in your finished sessions."))
            for (s in all.take(shown)) { val id = s["id"].text; val d = open[id]
                val facts = listOfNotNull(s["activity_date"].day, if (s["duration_min"].number > 0) "${s["duration_min"].count} min" else null, if (s["volume"].number > 0) "${s["volume"].count} $unit" else null, if (s["distance_m"].number > 0) "${J.figure(s["distance_m"].number / 1000, 1)} km" else null, if (s["calories"].number > 0) "${s["calories"].count} kcal" else null).joinToString(", ")
                addView(entry(s["title"].text, facts + if (d == null) "" else if (s["source"].text != "speediance") "\nThis activity has no sets." else d["exercises"].list.joinToString("") { "\n${it["name"].text}: ${setText(it["sets"].list)}" }).apply { isClickable = true; setOnClickListener {
                    if (open.remove(id) != null) draw() else if (s["source"].text != "speediance") { open[id] = J(null); draw() } else work { val got = hub.api("history/sessions/${HubClient.escape(id)}"); runOnUiThread { open[id] = got } }
                } }) }
            if (all.size > shown) addView(fullButton("Show more", surfaceAlt, textPrimary) { shown += 20; draw() })
        }
    }
    private val again = Runnable { ui.draw() }

    private companion object {
        val RANGES = listOf("8" to "8 weeks", "12" to "12 weeks", "26" to "6 months", "52" to "1 year")
        val MONTH: DateTimeFormatter = DateTimeFormatter.ofPattern("MMMM yyyy", Locale.ENGLISH)
        val LONG: DateTimeFormatter = DateTimeFormatter.ofPattern("EEEE, MMMM d", Locale.ENGLISH)
    }
}
