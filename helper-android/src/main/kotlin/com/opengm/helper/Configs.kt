package com.opengm.helper

import org.json.JSONObject
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

data class AutoExtraWeightConfig(
    val enabled: Boolean = false,
    val targetPct: Double = 50.0,
    val barbellMin: Double = 5.0,
    val barbellMax: Double = 30.0,
    val nonBarbellMin: Double = 2.0,
    val nonBarbellMax: Double = 15.0,
    val unit: String = "lbs"
) {
    fun valid(): Boolean {
        val limit = if (unit == "kg") 100.0 else 220.0
        return unit in setOf("kg", "lbs") && targetPct in 0.0..100.0 &&
            barbellMin in 0.0..barbellMax && barbellMax <= limit &&
            nonBarbellMin in 0.0..nonBarbellMax && nonBarbellMax <= limit
    }

    fun compute(mainWeight: Double, implement: String): Double {
        if (!enabled || !valid()) return 0.0
        val isBarbell = implement.equals("barbell", ignoreCase = true)
        val lo = if (isBarbell) barbellMin else nonBarbellMin
        val hi = max(lo, if (isBarbell) barbellMax else nonBarbellMax)
        val pct = max(0.0, min(100.0, targetPct))
        val raw = mainWeight * (pct / 100.0)
        val clamped = max(lo, min(hi, raw))
        return round(clamped * 2.0) / 2.0
    }

    fun toJson(): JSONObject = JSONObject()
        .put("enabled", enabled)
        .put("target_pct", targetPct)
        .put("barbell_min", barbellMin)
        .put("barbell_max", barbellMax)
        .put("non_barbell_min", nonBarbellMin)
        .put("non_barbell_max", nonBarbellMax)
        .put("unit", unit)

    companion object {
        fun fromJson(obj: JSONObject, base: AutoExtraWeightConfig = AutoExtraWeightConfig()): AutoExtraWeightConfig {
            return AutoExtraWeightConfig(
                enabled = obj.optBoolean("enabled", base.enabled),
                targetPct = obj.optDouble("target_pct", base.targetPct),
                barbellMin = obj.optDouble("barbell_min", base.barbellMin),
                barbellMax = obj.optDouble("barbell_max", base.barbellMax),
                nonBarbellMin = obj.optDouble("non_barbell_min", base.nonBarbellMin),
                nonBarbellMax = obj.optDouble("non_barbell_max", base.nonBarbellMax),
                unit = obj.optString("unit", base.unit)
            )
        }
    }
}

data class OverlayConfig(
    val statsBar: Boolean = true,
    val exerciseCard: Boolean = true,
    val progressPanel: Boolean = false,
    val customNoteBanner: Boolean = true,
    /** Corners for the two larger cards: top_left, top_right, bottom_left or bottom_right. */
    val exerciseCorner: String = "top_left",
    val progressCorner: String = "top_right"
) {
    fun toJson(): JSONObject = JSONObject()
        .put("stats_bar", statsBar)
        .put("exercise_card", exerciseCard)
        .put("progress_panel", progressPanel)
        .put("custom_note_banner", customNoteBanner)
        .put("exercise_corner", exerciseCorner)
        .put("progress_corner", progressCorner)

    companion object {
        fun fromJson(obj: JSONObject, base: OverlayConfig = OverlayConfig()): OverlayConfig = OverlayConfig(
            statsBar = obj.optBoolean("stats_bar", base.statsBar),
            exerciseCard = obj.optBoolean("exercise_card", base.exerciseCard),
            progressPanel = obj.optBoolean("progress_panel", base.progressPanel),
            customNoteBanner = obj.optBoolean("custom_note_banner", base.customNoteBanner),
            exerciseCorner = obj.optString("exercise_corner", base.exerciseCorner),
            progressCorner = obj.optString("progress_corner", base.progressCorner)
        )
    }
}
