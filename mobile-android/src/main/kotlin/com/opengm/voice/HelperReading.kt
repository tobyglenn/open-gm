package com.opengm.voice

import org.json.JSONObject

/** What the helper on the machine says about itself, and what that allows. Apart from Android, so it can be tested on a computer. */
class HelperReading(health: JSONObject, state: JSONObject) {
    private val on = health.optJSONObject("capabilities") ?: JSONObject()
    val version: String = health.optString("version")
    val screenControl = on.optBoolean("accessibility")
    val touch = on.optBoolean("touch")
    val bluetooth = on.optBoolean("bluetooth")
    val canOpen = on.optBoolean("remote_care")
    val selfCare = on.optBoolean("self_care")
    private val weight = state.opt("weight_on") as? Boolean
    /** An update takes the helper away for some seconds, so the weight has to be known to be off. Not known is not off. */
    val safeToUpdate = weight == false || state.optString("page") == "home" && weight != true
    fun olderThan(packed: String?) = packed != null && version.isNotEmpty() && compare(version, packed) < 0

    companion object {
        fun compare(a: String, b: String): Int {
            fun parts(s: String) = s.split('.', '-').map { it.toIntOrNull() ?: 0 }
            val x = parts(a); val y = parts(b)
            for (i in 0 until maxOf(x.size, y.size)) (x.getOrElse(i) { 0 }).compareTo(y.getOrElse(i) { 0 }).let { if (it != 0) return it }
            return 0
        }
    }
}
