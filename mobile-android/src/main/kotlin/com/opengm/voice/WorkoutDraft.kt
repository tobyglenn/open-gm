package com.opengm.voice

import org.json.JSONObject

/** Render exactly what will be saved. Reject incomplete previews instead of guessing sets or weights. */
class WorkoutDraft private constructor(
    val id: String, val name: String, val summary: String, val exercises: List<Pair<String, List<String>>>,
    val warnings: List<String>
) {
    companion object {
        private fun JSONObject.required(key: String): String =
            (opt(key) as? String)?.takeIf { it.isNotBlank() } ?: throw IllegalArgumentException("Missing $key")

        private fun JSONObject.amount(key: String, positive: Boolean = false): String {
            val n = (opt(key) as? Number)?.toDouble() ?: throw IllegalArgumentException("Missing $key")
            require(n.isFinite() && n >= 0 && (!positive || n > 0))
            return java.math.BigDecimal.valueOf(n).stripTrailingZeros().toPlainString()
        }

        fun parse(reply: JSONObject): WorkoutDraft {
            require(!reply.has("error"))
            val id = reply.required("draft_id")
            val name = reply.required("name")
            val unit = reply.required("unit")
            require(unit == "kg" || unit == "lbs")
            val list = reply.getJSONArray("exercises")
            require(list.length() in 1..100)
            val exercises = List(list.length()) { i ->
                val exercise = list.getJSONObject(i)
                require(exercise.opt("preset_id") == -1)
                val sets = exercise.getJSONArray("sets")
                require(sets.length() in 1..100)
                exercise.required("name") to List(sets.length()) { j ->
                    val set = sets.getJSONObject(j)
                    val measure = when (set.required("unit")) {
                        "sec" -> "sec"
                        "reps" -> "reps"
                        else -> throw IllegalArgumentException("Unknown exercise unit")
                    }
                    "${j + 1}.  ${set.amount("reps", positive = true)} $measure  ·  ${set.amount("weight")} $unit  ·  ${set.amount("rest")} s rest"
                }
            }
            val warnings = reply.getJSONArray("warnings")
            return WorkoutDraft(id, name, reply.optString("summary"), exercises, List(warnings.length()) { warnings.getString(it) })
        }
    }
}
