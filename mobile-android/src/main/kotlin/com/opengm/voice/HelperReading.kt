package com.opengm.voice

import org.json.JSONObject

/** What the helper on the machine says about itself, and what that allows. Apart from Android, so it can be tested on a computer. */
class HelperReading(health: JSONObject, state: JSONObject) {
    private val on = health.optJSONObject("capabilities") ?: JSONObject()
    val version: String = health.optString("version")
    /** Only ever goes up, unlike the version, which went back to 1.0.0. Helpers from before that do not say theirs. */
    val build = health.optLong("build")
    val screenControl = on.optBoolean("accessibility")
    val touch = on.optBoolean("touch")
    val bluetooth = on.optBoolean("bluetooth")
    val canOpen = on.optBoolean("remote_care")
    val selfCare = on.optBoolean("self_care")
    private val weight = state.opt("weight_on") as? Boolean
    /** An update takes the helper away for some seconds, so the weight has to be known to be off. Not known is not off. */
    val safeToUpdate = weight == false || state.optString("page") == "home" && weight != true
    fun olderThan(packed: Long?) = packed != null && version.isNotEmpty() && build < packed
}
