package com.opengm.voice

import android.annotation.TargetApi
import android.content.Context
import android.content.pm.PackageManager
import android.health.connect.HealthConnectManager
import android.health.connect.ReadRecordsRequestUsingFilters
import android.health.connect.ReadRecordsResponse
import android.health.connect.TimeInstantRangeFilter
import android.health.connect.datatypes.ActiveCaloriesBurnedRecord
import android.health.connect.datatypes.BodyFatRecord
import android.health.connect.datatypes.DistanceRecord
import android.health.connect.datatypes.ExerciseSessionRecord
import android.health.connect.datatypes.ExerciseSessionType
import android.health.connect.datatypes.HeartRateVariabilityRmssdRecord
import android.health.connect.datatypes.IntervalRecord
import android.health.connect.datatypes.Record
import android.health.connect.datatypes.RestingHeartRateRecord
import android.health.connect.datatypes.SleepSessionRecord
import android.health.connect.datatypes.StepsRecord
import android.health.connect.datatypes.Vo2MaxRecord
import android.health.connect.datatypes.WeightRecord
import android.os.Build
import android.os.OutcomeReceiver
import org.json.JSONArray
import org.json.JSONObject
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/** Reads the last 30 days from Health Connect and shapes them for Open Manager's /health/import. Read-only. */
object HealthSync {
    private val TYPES = listOf("SLEEP", "RESTING_HEART_RATE", "HEART_RATE_VARIABILITY", "WEIGHT", "BODY_FAT", "VO2_MAX", "STEPS", "EXERCISE", "DISTANCE", "ACTIVE_CALORIES_BURNED")
    val PERMISSIONS = TYPES.map { "android.permission.health.READ_$it" }.toTypedArray()

    fun unavailableReason(): String? = if (Build.VERSION.SDK_INT < 34) "Health Connect sync needs Android 14 or later." else null
    fun anyGranted(c: Context) = PERMISSIONS.any { c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

    @TargetApi(34)
    private fun <T : Record> read(c: Context, type: Class<T>, from: Instant): List<T> {
        val permission = when (type) {
            RestingHeartRateRecord::class.java -> "RESTING_HEART_RATE"
            HeartRateVariabilityRmssdRecord::class.java -> "HEART_RATE_VARIABILITY"
            WeightRecord::class.java -> "WEIGHT"
            BodyFatRecord::class.java -> "BODY_FAT"
            Vo2MaxRecord::class.java -> "VO2_MAX"
            SleepSessionRecord::class.java -> "SLEEP"
            StepsRecord::class.java -> "STEPS"
            DistanceRecord::class.java -> "DISTANCE"
            ActiveCaloriesBurnedRecord::class.java -> "ACTIVE_CALORIES_BURNED"
            ExerciseSessionRecord::class.java -> "EXERCISE"
            else -> return emptyList()
        }
        if (c.checkSelfPermission("android.permission.health.READ_$permission") != PackageManager.PERMISSION_GRANTED) return emptyList()
        val manager = checkNotNull(c.getSystemService(HealthConnectManager::class.java))
        val out = ArrayList<T>()
        var page = -1L
        val end = Instant.now()
        do {
            val request = ReadRecordsRequestUsingFilters.Builder(type)
                .setTimeRangeFilter(TimeInstantRangeFilter.Builder().setStartTime(from).setEndTime(end).build()).setPageSize(1000)
                .apply { if (page != -1L) setPageToken(page) }.build()
            val f = CompletableFuture<ReadRecordsResponse<T>>()
            manager.readRecords(request, Runnable::run, object : OutcomeReceiver<ReadRecordsResponse<T>, android.health.connect.HealthConnectException> {
                override fun onResult(r: ReadRecordsResponse<T>) { f.complete(r) }
                override fun onError(e: android.health.connect.HealthConnectException) { f.completeExceptionally(e) }
            })
            val r = f.get(20, TimeUnit.SECONDS)  // Aborted or incomplete reads must not look like successful imports.
            out += r.records
            page = r.nextPageToken
            check(page == -1L || out.size < 100_000) { "Health Connect returned too many records." }
        } while (page != -1L)
        return out
    }

    @TargetApi(34)
    fun collect(c: Context, days: Long = 30): JSONObject {
        val from = Instant.now().minus(Duration.ofDays(days))
        val zone = ZoneId.systemDefault()
        val metrics = JSONArray()
        fun metric(key: String, value: Double, unit: String, at: Instant) {
            metrics.put(JSONObject().put("metric_key", key).put("value", Math.round(value * 100) / 100.0).put("unit", unit).put("recorded_at", at.toString()))
        }
        fun day(t: Instant) = t.atZone(zone).toLocalDate()
        for (r in read(c, RestingHeartRateRecord::class.java, from)) metric("resting_hr", r.beatsPerMinute.toDouble(), "bpm", r.time)
        for (r in read(c, HeartRateVariabilityRmssdRecord::class.java, from)) metric("hrv", r.heartRateVariabilityMillis, "ms", r.time)
        for (r in read(c, WeightRecord::class.java, from)) metric("body_weight", r.weight.inGrams / 1000, "kg", r.time)
        for (r in read(c, BodyFatRecord::class.java, from)) metric("body_fat", r.percentage.value, "%", r.time)
        for (r in read(c, Vo2MaxRecord::class.java, from)) metric("vo2max", r.vo2MillilitersPerMinuteKilogram, "ml/kg/min", r.time)
        read(c, SleepSessionRecord::class.java, from).groupBy { day(it.endTime) }.forEach { (_, l) ->
            metric("sleep_hours", l.sumOf { Duration.between(it.startTime, it.endTime).toMinutes() } / 60.0, "h", l.maxOf { it.endTime })
        }
        // One app per day, the one that counted most, so a watch and a phone are not added together.
        read(c, StepsRecord::class.java, from).groupBy { day(it.startTime) }.forEach { (d, l) ->
            metric("steps", l.groupBy { it.metadata.dataOrigin.packageName }.maxOf { (_, v) -> v.sumOf { it.count } }.toDouble(), "steps", d.atTime(12, 0).atZone(zone).toInstant())
        }
        val distances = read(c, DistanceRecord::class.java, from)
        val calories = read(c, ActiveCaloriesBurnedRecord::class.java, from)
        val activities = JSONArray()
        for (s in read(c, ExerciseSessionRecord::class.java, from)) {
            fun <T : IntervalRecord> List<T>.during() = filter { it.metadata.dataOrigin == s.metadata.dataOrigin && it.startTime >= s.startTime && it.endTime <= s.endTime }
            val kind = KINDS[s.exerciseType] ?: "workout"
            activities.put(JSONObject().put("external_id", "hc-" + s.metadata.id).put("activity_type", kind)
                .put("title", s.title?.toString()?.takeIf { it.isNotBlank() } ?: kind.replaceFirstChar { it.uppercase() }).put("activity_date", day(s.startTime).toString())
                .put("started_at", s.startTime.toString()).put("duration_min", Duration.between(s.startTime, s.endTime).toMinutes())
                .put("distance_m", distances.during().sumOf { it.distance.inMeters }).put("calories", calories.during().sumOf { it.energy.inCalories / 1000 }))
        }
        return JSONObject().put("source", "health_connect").put("metrics", metrics).put("activities", activities)
    }

    private val KINDS = if (Build.VERSION.SDK_INT < 34) emptyMap() else mapOf(
        ExerciseSessionType.EXERCISE_SESSION_TYPE_RUNNING to "run", ExerciseSessionType.EXERCISE_SESSION_TYPE_RUNNING_TREADMILL to "run",
        ExerciseSessionType.EXERCISE_SESSION_TYPE_BIKING to "ride", ExerciseSessionType.EXERCISE_SESSION_TYPE_BIKING_STATIONARY to "ride",
        ExerciseSessionType.EXERCISE_SESSION_TYPE_WALKING to "walk", ExerciseSessionType.EXERCISE_SESSION_TYPE_HIKING to "hike",
        ExerciseSessionType.EXERCISE_SESSION_TYPE_ROWING_MACHINE to "row", ExerciseSessionType.EXERCISE_SESSION_TYPE_SWIMMING_POOL to "swim",
        ExerciseSessionType.EXERCISE_SESSION_TYPE_STRENGTH_TRAINING to "strength")
}
