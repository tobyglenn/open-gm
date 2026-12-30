package com.opengm.helper

import org.json.JSONArray
import org.json.JSONObject

/**
 * Decides when Auto Skip Rest presses "End rest". It has no Android types, so it runs in plain JVM tests.
 * Each rest gets [MAX] presses at most, so a button that does nothing, or is not what it seems, is left alone.
 */
class AutoSkipRest(private val now: () -> Long) {
    enum class Step { NONE, LOOK_AGAIN, PRESS }

    private var since = 0L
    private var last = 0L
    /** Presses so far on the rest that is showing. */
    var tries = 0
        private set
    var skipped = 0
        private set
    /** The rest could not be ended. Cleared by the next one that is. */
    var stuck = false
        private set
    /** Buttons on a page that looks like a rest but has no known "End rest", so it can be put right. */
    var unknown: List<String> = emptyList()
        private set

    /** [resting] is null when Speediance is not in front. */
    fun look(resting: Boolean?): Step {
        val t = now()
        if (resting != true) {
            if (resting == false && tries > 0) { skipped++; stuck = false; unknown = emptyList() }
            since = 0; tries = 0
            return Step.NONE
        }
        if (since == 0L) { since = t; return Step.LOOK_AGAIN }
        // Seen twice, so a page that is still sliding in is never pressed.
        if (t - since < SETTLE || tries > 0 && t - last < RETRY) return Step.LOOK_AGAIN
        if (tries >= MAX) { stuck = true; return Step.NONE }
        return Step.PRESS
    }

    fun pressed() { tries++; last = now() }

    fun notice(buttons: List<String>) { if (buttons.isNotEmpty()) unknown = buttons }

    fun toJson(enabled: Boolean): JSONObject = JSONObject().put("enabled", enabled).put("skipped", skipped)
        .put("stuck", enabled && stuck).put("unknown_buttons", JSONArray(if (enabled) unknown else emptyList<String>()))

    companion object {
        const val SETTLE = 600L
        const val RETRY = 3000L
        const val MAX = 2
    }
}
