package com.opengm.voice

import org.json.JSONObject

/** What the Gym Monster is showing, and so which layout the app shows. The iPhone app has the same rules; both are tested with contracts/machine-scenes.json. */
enum class MachineScene {
    OFFLINE, HOME, LIFT, SET, REST, PILATES, ROWING, WORKOUT, OTHER;

    companion object {
        fun of(state: JSONObject?): MachineScene {
            if (state == null || state.opt("controller_ready") == false) return OFFLINE
            val page = state.opt("page") as? String
            val mode = state.opt("mode") as? String
            return when {
                page == "home" -> HOME
                page == "rest" -> REST
                mode == "pilates" -> PILATES
                mode == "rowing" -> ROWING
                mode == "guided" || page == "workout" -> WORKOUT
                // Between "on" and "off" the machine is still in the set, and nothing can be adjusted.
                page == "lift" -> if (state.opt("weight_on") == false) LIFT else SET
                else -> OTHER
            }
        }
    }
}

/** The numbers of the workout in progress. A value the machine doesn't show is null. */
class WorkoutProgress(state: JSONObject?) {
    private val w = state?.optJSONObject("workout") ?: JSONObject()
    private fun text(o: JSONObject?, k: String) = (o?.opt(k) as? String)?.takeIf { it.isNotBlank() }
    private fun number(k: String) = (w.opt(k) as? Number)?.toDouble()
    private fun whole(k: String) = number(k)?.takeIf { it == Math.rint(it) }?.toInt()
    val exercise = text(w, "exercise") ?: text(state, "exercise_name")
    val next = text(w, "next_exercise")
    val set = whole("set")
    val sets = whole("sets")
    val reps = whole("reps")
    val target = whole("reps_target")
    val volume = number("volume")
    val calories = number("calories")
    val clock = whole("seconds")?.let { if (it >= 3600) "%d:%02d:%02d".format(it / 3600, it / 60 % 60, it % 60) else "%d:%02d".format(it / 60, it % 60) }
}
