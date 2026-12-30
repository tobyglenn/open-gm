package com.opengm.voice

import android.app.AlertDialog
import android.graphics.Color
import android.widget.LinearLayout
import android.widget.ScrollView
import org.json.JSONObject
import java.text.NumberFormat
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.util.Locale

/** A read-only agenda. The app never schedules or edits a workout from this screen. */
class TrainingCalendar(private val ui: UiActivity, private val remote: Remote) {
    private val today = LocalDate.now()
    private val route = remote.link
    private val manager = remote.managerBase()
    private val sample = remote.demoMode
    private val monthTitle = DateTimeFormatter.ofPattern("MMMM yyyy", Locale.ENGLISH)
    private val dayTitle = DateTimeFormatter.ofPattern("EEE, MMM d", Locale.ENGLISH)
    private val content = LinearLayout(ui).apply { orientation = LinearLayout.VERTICAL }
    private val scroll = ScrollView(ui).apply { addView(content) }
    private val monthHeading = ui.label("", 22f, ui.textPrimary, true)
    private var month = YearMonth.from(today)
    private var detail: AlertDialog? = null
    private lateinit var dialog: AlertDialog
    @Volatile private var revision = 0

    fun show(saved: Boolean = false) = with(ui) {
        val body = LinearLayout(ui).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
            setPadding(dp(16), dp(14), dp(16), dp(4))
            val heading = if (saved) "My workouts" else "Training calendar"
            addView(label(if (sample) "Demo · $heading" else heading, if (saved) 22f else 14f, if (sample) amber else green, true)
                .apply { if (saved) setPadding(0, 0, 0, dp(14)) })
            if (!saved) {
                addView(monthHeading.apply { setPadding(0, dp(4), 0, dp(6)) })
                fun nav(name: String, months: Long) = Triple(name, surfaceAlt) {
                    load(if (months == 0L) YearMonth.from(today) else month.plusMonths(months))
                }
                addView(sectionRow(nav("Previous", -1), nav("Today", 0), nav("Next", 1)))
            }
            addView(scroll, LinearLayout.LayoutParams(-1, -2, 1f))
        }
        dialog = AlertDialog.Builder(ui).setView(body).setPositiveButton("Done", null).create()
        dialog.setOnDismissListener { revision++; detail?.dismiss() }
        dialog.show()
        if (saved) loadSaved() else load(month)
    }

    fun dismiss() {
        if (::dialog.isInitialized) dialog.dismiss()
        detail?.dismiss()
    }

    private fun number(v: Double) = NumberFormat.getNumberInstance().apply { maximumFractionDigits = 1 }.format(v)

    private fun request(path: String, sampleData: () -> JSONObject, done: (JSONObject) -> Unit) {
        val version = ++revision
        if (route !== remote.link || !dialog.isShowing) return
        if (sample) return done(sampleData())
        val base = manager ?: return
        val target = remote.target
        fun current() = route === remote.link && revision == version && !remote.demoMode
        Thread {
            val value = try {
                managerCall("GET", base + path, null, target.managerToken, target.managerPin, ::current)
            } catch (e: Exception) {
                JSONObject().put("error", e.message ?: "Open Manager did not answer.")
            }
            ui.runOnUiThread { if (current() && dialog.isShowing && !ui.isDestroyed) done(value) }
        }.start()
    }

    private fun JSONObject.workoutCode() = optString("code").takeIf {
        !isNull("code") && it.matches(Regex("[A-Za-z0-9_-]{1,128}"))
    }

    private fun loadSaved() {
        content.removeAllViews()
        content.addView(ui.label("Loading workouts…", 14f, ui.textMuted))
        request("/api/v1/workouts", { DemoData.workouts() }) { data ->
            content.removeAllViews()
            if (data.optJSONArray("workouts") == null) {
                content.addView(ui.label(data.optString("error", "Workouts could not be loaded."), 14f, ui.amber))
                content.addView(ui.fullButton("Try again", ui.surfaceAlt, ui.textPrimary) { loadSaved() })
                return@request
            }
            val workouts = data.items("workouts")
            if (workouts.isEmpty()) content.addView(ui.label("No saved workouts yet.", 15f, ui.textMuted))
            for (workout in workouts) {
                val name = workout.optString("name", "Workout")
                val code = workout.workoutCode()
                if (code == null) content.addView(ui.label("$name · Unavailable", 15f, ui.textMuted))
                else content.addView(ui.fullButton(name, ui.surfaceAlt, ui.textPrimary) { showWorkout(name, code, "Back to workouts") })
            }
        }
    }

    private fun showWorkout(name: String, code: String, back: String) {
        val body = LinearLayout(ui).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(ui.bg)
            setPadding(ui.dp(16), ui.dp(16), ui.dp(16), ui.dp(4))
        }
        detail = AlertDialog.Builder(ui).setView(ScrollView(ui).apply { addView(body) })
            .setPositiveButton(back, null).create().apply {
                setOnDismissListener { revision++ }
                show()
            }
        fun load() {
            body.removeAllViews()
            body.addView(ui.label(if (sample) "Demo · $name" else name, 22f, ui.textPrimary, true))
            val loading = ui.label("Loading exercises…", 14f, ui.textMuted)
            body.addView(loading)
            request("/api/v1/workouts/$code", { DemoData.detail(code, today) }) { result ->
                if (detail?.isShowing != true) return@request
                body.removeView(loading)
                if (result.optJSONArray("exercises") == null) {
                    body.addView(ui.label(result.optString("error", "Exercises could not be loaded."), 14f, ui.amber))
                    body.addView(ui.fullButton("Try again", ui.surfaceAlt, ui.textPrimary) { load() })
                    return@request
                }
                val exercises = result.items("exercises")
                val count = when (exercises.size) {
                    0 -> "No exercises in this workout."
                    1 -> "1 exercise"
                    else -> "${exercises.size} exercises"
                }
                body.addView(ui.label(count, 15f, ui.green, true).apply { setPadding(0, ui.dp(6), 0, ui.dp(12)) })
                for ((index, exercise) in exercises.withIndex()) {
                    val sets = exercise.optJSONArray("sets")?.length() ?: 0
                    val suffix = when (sets) { 0 -> ""; 1 -> " · 1 set"; else -> " · $sets sets" }
                    body.addView(ui.label("${index + 1}. ${exercise.optString("name", "Exercise")}$suffix", 16f, ui.textPrimary)
                        .apply { setPadding(0, ui.dp(10), 0, ui.dp(10)) })
                }
            }
        }
        load()
    }

    private fun load(next: YearMonth) {
        if (next.year !in 1..9998) return
        month = next
        monthHeading.text = month.format(monthTitle)
        scroll.scrollTo(0, 0)
        content.removeAllViews()
        content.addView(ui.label("Loading training days…", 14f, ui.textMuted))
        request("/api/v1/calendar?month=$month", { DemoData.month(month, today) }) { data ->
            content.removeAllViews()
            val days = data.optJSONObject("days")
            if (days == null || data.optString("month", month.toString()) != month.toString()) {
                content.addView(ui.label(data.optString("error", "The calendar could not be loaded."), 14f, ui.amber))
                content.addView(ui.fullButton("Try again", ui.surfaceAlt, ui.textPrimary) { load(month) })
            } else render(days, data.optString("unit"))
        }
    }

    private fun JSONObject.items(key: String): List<JSONObject> {
        val array = optJSONArray(key) ?: return emptyList()
        return (0 until array.length()).mapNotNull { array.optJSONObject(it) }
    }

    private fun render(days: JSONObject, unit: String) = with(ui) {
        val dates = days.keys().asSequence().mapNotNull { runCatching { LocalDate.parse(it) }.getOrNull() }
            .filter { YearMonth.from(it) == month }.sorted().toList()
        if (dates.isEmpty()) content.addView(label("No workouts planned or recorded this month.", 15f, textMuted))
        var target: LinearLayout? = null
        for (date in dates) {
            val day = days.optJSONObject(date.toString()) ?: continue
            val workouts = day.items("done")
            val planned = day.items("planned").filterNot { it.optString("status") == "done" && workouts.isNotEmpty() }
            if (planned.isEmpty() && workouts.isEmpty()) continue
            val card = card().apply {
                val name = if (date == today) "Today · ${date.format(dayTitle)}" else date.format(dayTitle)
                addView(label(name, 17f, textPrimary, true))
                for (workout in workouts) {
                    val title = label("Completed · ${workout.optString("title", "Workout")}", 15f, green, true)
                        .apply { setPadding(0, dp(8), 0, dp(4)) }
                    addView(title)
                    val info = summary(workout, unit, "duration_min")
                    if (info.isNotBlank()) addView(label(info, 14f, textMuted))
                    val id = workout.optString("id").takeUnless { workout.isNull("id") }
                    if (workout.optString("source") == "speediance" && id != null && id.matches(Regex("[A-Za-z0-9_-]{1,128}"))) {
                        title.setOnClickListener { showSession(id) }
                        addView(fullButton("View session", surfaceAlt, textPrimary) { showSession(id) }
                            .apply { (layoutParams as LinearLayout.LayoutParams).topMargin = dp(8) })
                    }
                }
                for (workout in planned) {
                    val state = when (workout.optString("status")) {
                        "missed" -> "Missed"
                        "different" -> "Replaced"
                        "done" -> "Completed"
                        else -> "Planned"
                    }
                    val color = if (state == "Planned") Color.rgb(135, 190, 255) else if (state == "Completed") green else amber
                    val name = workout.optString("title", "Workout")
                    val code = workout.workoutCode()
                    if (code != null) {
                        addView(fullButton("$state · $name  ›", surfaceAlt, color) { showWorkout(name, code, "Back to calendar") })
                    } else addView(label("$state · $name", 15f, color, true).apply { setPadding(0, dp(8), 0, dp(4)) })
                }
            }
            content.addView(card)
            if (date >= today && target == null) target = card
        }
        if (month == YearMonth.from(today)) target?.let { card ->
            scroll.post { if (card.parent === content) scroll.scrollTo(0, card.top) }
        }
    }

    private fun summary(workout: JSONObject, unit: String, minutes: String): String {
        val fields = listOf(minutes to "min", "calories" to "kcal", "volume" to unit)
        return fields.mapNotNull { (key, label) ->
            workout.optDouble(key, 0.0).takeIf { it > 0 }?.let { "${number(it)} $label" }
        }.joinToString("  ·  ")
    }

    private fun showSession(id: String) {
        val body = LinearLayout(ui).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(ui.bg)
            setPadding(ui.dp(16), ui.dp(16), ui.dp(16), ui.dp(4))
            addView(ui.label("Loading session…", 14f, ui.textMuted))
        }
        detail = AlertDialog.Builder(ui).setView(ScrollView(ui).apply { addView(body) })
            .setPositiveButton("Back to calendar", null).create().apply {
                setOnDismissListener { revision++ }
                show()
            }
        request("/api/v1/history/sessions/$id", { DemoData.detail(id, today) }) { result ->
            if (detail?.isShowing != true) return@request
            body.removeAllViews()
            with(ui) {
                if (result.has("error")) {
                    body.addView(label(result.optString("error"), 15f, amber))
                    return@with
                }
                val unit = result.optString("unit")
                val date = runCatching { LocalDate.parse(result.optString("date")).format(dayTitle) }.getOrDefault("")
                body.addView(label(if (sample) "Demo · $date" else date, 14f, if (sample) amber else green, true))
                body.addView(label(result.optString("title", "Session"), 23f, textPrimary, true))
                body.addView(label(summary(result, unit, "minutes"), 14f, textMuted).apply { setPadding(0, dp(6), 0, dp(14)) })
                val exercises = result.items("exercises")
                if (exercises.isEmpty()) body.addView(label("No set details were recorded for this session.", 14f, textMuted))
                for (exercise in exercises) {
                    body.addView(card().apply {
                        addView(label(exercise.optString("name", "Exercise"), 16f, textPrimary, true))
                        for ((i, set) in exercise.items("sets").withIndex()) {
                            val side = when (set.optString("side")) { "L" -> " left"; "R" -> " right"; else -> "" }
                            val reps = set.optInt("reps")
                            val seconds = set.optDouble("seconds", 0.0)
                            val target = set.optInt("target")
                            val weight = set.optDouble("weight", 0.0)
                            val items = mutableListOf("Set ${i + 1}$side")
                            if (reps > 0) items += if (target > 0 && target != reps && seconds == 0.0) "$reps of $target reps" else "$reps reps"
                            if (seconds > 0) items += "${number(seconds)} s"
                            if (weight > 0) items += "${number(weight)} $unit"
                            addView(label(items.joinToString("  ·  "), 14f, textMuted).apply { setPadding(0, dp(8), 0, 0) })
                        }
                    })
                }
            }
        }
    }
}
