package com.opengm.voice

import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate
import java.time.YearMonth

/** A local sample session for trying Open Manager without pairing, a health grant or a network connection. */
object DemoData {
    private fun readiness() = JSONObject().put("score", 82).put("label", "Good")
        .put("reasons", JSONArray(listOf("7.6 hours of sleep", "Heart rate variability close to your usual range")))

    fun dashboard() = JSONObject().put("unit", "lbs").put("window_days", 7).put("readiness", readiness())
        .put("today", JSONObject().put("volume", 2400).put("sessions", 1).put("duration_min", 36).put("calories", 184))
        .put("stats", JSONObject().put("volume_this_week", 8650).put("streak_days", 4).put("sessions_this_week", 5)
            .put("duration_min_this_week", 165).put("calories_this_week", 840)
            .put("prs", JSONObject().put("Barbell bench press", 65).put("Seated row", 55)))

    private data class Sample(val offset: Long, val name: String, val minutes: Int = 0, val volume: Int = 0, val kcal: Int = 0)
    private val samples = listOf(
        Sample(-5, "Rowing", 22, 0, 120), Sample(-3, "Full body", 38, 3050, 220),
        Sample(-2, "Lower body", 39, 3200, 226), Sample(-1, "Walking", 30, 0, 90),
        Sample(0, "Upper body", 36, 2400, 184), Sample(1, "Pilates"), Sample(3, "Lower body")
    )

    fun workouts() = JSONObject().put("workouts", JSONArray(samples.filter { it.volume > 0 }.map {
        JSONObject().put("name", it.name).put("code", "sample${it.offset}")
    }))

    fun month(month: YearMonth, today: LocalDate = LocalDate.now()): JSONObject {
        val days = JSONObject()
        for (s in samples) {
            val day = today.plusDays(s.offset)
            if (YearMonth.from(day) != month) continue
            val plan = JSONArray()
            val done = JSONArray()
            if (s.offset >= 0) plan.put(JSONObject().put("title", s.name).put("status", if (s.offset == 0L) "done" else "planned")
                .apply { if (s.offset == 3L) put("code", "sample-2") })
            if (s.offset <= 0) done.put(JSONObject().put("title", s.name).put("id", "sample${s.offset}")
                .put("source", if (s.volume > 0) "speediance" else "health_connect")
                .put("duration_min", s.minutes).put("volume", s.volume).put("calories", s.kcal))
            days.put(day.toString(), JSONObject().put("planned", plan).put("done", done))
        }
        return JSONObject().put("month", month.toString()).put("unit", "lbs").put("days", days)
    }

    fun detail(id: String, today: LocalDate = LocalDate.now()): JSONObject {
        val s = samples.firstOrNull { "sample${it.offset}" == id && it.volume > 0 } ?: return JSONObject().put("error", "No sample session available.")
        fun exercise(name: String, count: Int, reps: Int, weight: Int) = JSONObject().put("name", name)
            .put("sets", JSONArray(List(count) { JSONObject().put("reps", reps).put("target", reps).put("weight", weight) }))
        val exercises = when (s.offset) {
            0L -> listOf(exercise("Barbell bench press", 3, 8, 55), exercise("Cable row", 3, 8, 45))
            -2L -> listOf(exercise("Squat", 4, 10, 50), exercise("Romanian deadlift", 3, 10, 40))
            else -> listOf(exercise("Barbell bench press", 3, 10, 65), exercise("Seated row", 2, 10, 55))
        }
        return JSONObject().put("title", s.name).put("date", today.plusDays(s.offset).toString()).put("minutes", s.minutes)
            .put("calories", s.kcal).put("volume", s.volume).put("unit", "lbs").put("exercises", JSONArray(exercises))
    }

    fun health(): JSONObject {
        fun measurement(value: Number, unit: String) = JSONObject().put("value", value).put("unit", unit)
        return JSONObject().put("readiness", readiness())
            .put("metrics", JSONObject().put("sleep_hours", measurement(7.6, "h"))
                .put("resting_hr", measurement(58, "bpm")).put("hrv", measurement(62, "ms")).put("steps", measurement(6420, "steps")))
    }

    fun coach(message: String): String {
        val lower = message.lowercase()
        return when {
            listOf("hurt", "injur", "pain").any { lower.contains(it) } ->
                "Stop an exercise that hurts. Ask a qualified health professional about persistent pain before resuming."
            listOf("sleep", "tired", "recover", "rest").any { lower.contains(it) } ->
                "For this sample week, move strength training back a day and leave today open for rest. Check how you feel tomorrow."
            listOf("skip", "miss", "move").any { lower.contains(it) } ->
                "A missed day can stay a rest day. In this sample plan, move the next workout to Friday and keep Saturday free."
            else -> "Here’s a sample week with three short sessions. Try upper body on Monday, lower body on Wednesday and a full-body session on Friday. Keep a rest day between sessions."
        }
    }
}
