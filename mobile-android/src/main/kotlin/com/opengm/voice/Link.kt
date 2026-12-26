package com.opengm.voice

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

/** One way to reach the helper. [request] throws IOException when the machine did not answer. */
interface Transport {
    val name: String
    fun available(): Boolean
    fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int): JSONObject
}

class WifiTransport(private val address: () -> Triple<String, Int, String>) : Transport {
    override val name = "Wi-Fi"
    override fun available() = address().first.isNotEmpty()

    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int): JSONObject {
        val (host, port, token) = address()
        val conn = URL("http://$host:$port$path").openConnection() as HttpURLConnection
        try {
            conn.requestMethod = method
            conn.connectTimeout = 2000
            conn.readTimeout = timeoutMs
            conn.setRequestProperty("X-GM-Token", token)
            if (body != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                conn.outputStream.use { it.write(body.toString().toByteArray()) }
            }
            val code = conn.responseCode
            val text = (if (code < 400) conn.inputStream else conn.errorStream)?.bufferedReader()?.use { it.readText() }.orEmpty()
            val reply = runCatching { JSONObject(text) }.getOrNull() ?: throw IOException("Unexpected reply ($code)")
            return if (code < 400) reply else reply.put("ok", false).put("http_status", code)
        } finally {
            conn.disconnect()
        }
    }
}

/** A pretend Gym Monster, so every screen can be tried without hardware. */
class DemoTransport : Transport {
    override val name = "Demo"
    override fun available() = true
    private var on = false
    private var weight = 25.0
    private var extra = 5.0
    private var level = 3
    private var mode = "free_lift"
    private var resistance = "standard"
    private var implement = "barbell"
    private var assistance = "zero"
    private val bands = ArrayList<String>()

    fun setMode(m: String) = synchronized(this) { mode = m }

    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int): JSONObject = synchronized(this) {
        if ("$method $path" != "POST /command") return if (path == "/state") state() else JSONObject().put("ok", true).put("demo", true)
        val p = body?.optJSONObject("params") ?: JSONObject()
        val list = p.optJSONArray("bands")?.let { a -> List(a.length()) { a.getString(it) } }.orEmpty()
        val delta = p.optDouble("delta", 5.0)
        fun lbs(v: Double) = if (p.optString("unit") == "kg") Math.round(v * 2.2046).toDouble() else v
        var action = body?.optString("action").orEmpty()
        if (body?.optString("type") == "tap") {
            action = "tap"
            val x = body.optDouble("nx")
            if (body.optDouble("ny") > 0.7) on = !on else if (x < 0.33) weight = (weight - 5).coerceAtLeast(5.0) else if (x > 0.67) weight = (weight + 5).coerceAtMost(220.0)
        }
        when (action) {
            "turn_on" -> on = true
            "turn_off" -> on = false
            "add_weight" -> weight = (weight + lbs(delta)).coerceAtMost(220.0)
            "remove_weight" -> weight = (weight - lbs(delta)).coerceAtLeast(5.0)
            "set_weight", "change_weight" -> weight = lbs(p.optDouble("to_weight", p.optDouble("weight", weight))).coerceIn(5.0, 220.0)
            "set_extra_weight" -> {
                if (resistance == "standard" || resistance == "constant_speed") return reply(action, false, "extra_weight_not_readable", "Switch to Chain or Eccentric first.")
                extra = lbs(p.optDouble("weight", extra))
            }
            "set_mode" -> resistance = p.optString("mode", resistance)
            "set_assistance" -> assistance = p.optString("level", assistance)
            "set_barbell" -> implement = "barbell"
            "set_dumbbell" -> implement = "dumbbell"
            "add_band" -> bands += list
            "remove_band" -> list.forEach { bands -= it }
            "set_bands" -> { bands.clear(); bands += list }
            "remove_all_bands" -> bands.clear()
            "add_levels" -> level = (level + p.optInt("delta", 1)).coerceAtMost(20)
            "remove_levels" -> level = (level - p.optInt("delta", 1)).coerceAtLeast(1)
        }
        reply(action, true, "done", "")
    }

    private fun reply(action: String, ok: Boolean, reason: String, detail: String) =
        JSONObject().put("ok", ok).put("action", action).put("reason", reason).put("detail", detail).put("confirmed", ok).put("state", state())

    private fun state(): JSONObject {
        val lifting = mode == "free_lift" || mode == "guided"
        val hasExtra = lifting && (resistance == "chain" || resistance == "eccentric")
        fun n(v: Any?) = v ?: JSONObject.NULL
        return JSONObject().put("mode", mode).put("weight_on", on).put("weight_value", n(if (lifting) weight else null))
            .put("extra_weight_value", n(if (hasExtra) extra else null)).put("unit", "lbs").put("implement", implement)
            .put("resistance_mode", resistance).put("assistance", assistance).put("rowing_level", n(if (mode == "rowing") level else null))
            .put("pilates_bands", JSONArray(bands)).put("exercise_name", if (lifting) "Barbell Bench Press" else JSONObject.NULL)
            .put("active_note", if (lifting) "Demo note: elbows in, slow on the way down" else "").put("controller_ready", true)
    }
}

/**
 * Sends each request over the first link that works. With a backup allowed, a dropped link costs one
 * short retry; the command id lets the helper ignore the copy if the first try did arrive.
 */
class LinkRouter(private val wifi: Transport, private val bluetooth: Transport, private val demo: Transport) {
    /** "wifi", "bluetooth" or "hybrid". Bluetooth mode still falls back to Wi-Fi when it is set up. */
    @Volatile var mode = "hybrid"
    @Volatile var demoMode = false
    /** Name of the link that answered last, or null when nothing does. */
    @Volatile var active: String? = null
        private set
    @Volatile private var preferred: Transport? = null

    private fun order(): List<Transport> {
        if (demoMode) return listOf(demo)
        val base = when (mode) {
            "wifi" -> listOf(wifi)
            "bluetooth" -> listOf(bluetooth, wifi)
            else -> listOf(wifi, bluetooth)
        }.filter { it.available() }
        // Hybrid stays on whichever link worked last, so one dead link does not slow down every command.
        val p = preferred
        return if (mode == "hybrid" && p != null && p in base) listOf(p) + (base - p) else base
    }

    fun request(method: String, path: String, body: JSONObject? = null, timeoutMs: Int = 6000): JSONObject {
        var last: IOException? = null
        val links = order()
        for (t in links) {
            try {
                return t.request(method, path, body, timeoutMs).also { active = t.name; preferred = t }
            } catch (e: IOException) {
                last = e
            }
        }
        active = null
        if (links.size > 1) throw IOException("The Gym Monster did not answer over ${links.joinToString(" or ") { it.name }}.")
        throw last ?: IOException("Not connected to a Gym Monster.")
    }

    fun command(action: String, params: Map<String, Any> = emptyMap()): JSONObject = request("POST", "/command",
        JSONObject().put("action", action).put("params", JSONObject(params.mapValues { (_, v) -> if (v is List<*>) JSONArray(v) else v }))
            .put("command_id", UUID.randomUUID().toString()), 45_000)

    fun tap(nx: Double, ny: Double): JSONObject = request("POST", "/command",
        JSONObject().put("type", "tap").put("nx", nx).put("ny", ny).put("command_id", UUID.randomUUID().toString()))

    fun state(): JSONObject = request("GET", "/state", null, 3000)
}

/** Turns a helper reply into one short line. */
fun describeReply(action: String, r: JSONObject): String {
    val name = action.replace('_', ' ').replaceFirstChar { it.uppercase() }
    val detail = r.optString("detail")
    if (r.optString("reason") == "opened" && detail.isNotEmpty()) return detail
    if (!r.optBoolean("ok")) return "$name failed: " + when {
        detail.isNotEmpty() -> detail
        r.optString("error") == "unauthorized" -> "wrong pairing code."
        else -> r.optString("reason", r.optString("error", "no answer"))
    }
    return when (r.optString("reason")) {
        "nearest" -> "$name: closest is $detail"
        "already" -> "$name: already set" + if (detail.isEmpty()) "" else " ($detail)"
        "counting_down" -> "$name: releasing…"
        else -> if (r.isNull("confirmed") && detail.isEmpty()) "$name sent" else name + if (detail.isEmpty()) " done" else ": $detail"
    }
}

/** One request to Open Manager. Never on the main thread. */
fun managerCall(method: String, url: String, body: JSONObject?, token: String): JSONObject {
    val conn = URL(url).openConnection() as HttpURLConnection
    try {
        conn.requestMethod = method
        conn.connectTimeout = 4000
        conn.readTimeout = 60_000
        if (token.isNotEmpty()) conn.setRequestProperty("Authorization", "Bearer $token")
        if (body != null) {
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
        }
        val ok = conn.responseCode in 200..299
        val text = (if (ok) conn.inputStream else conn.errorStream)?.bufferedReader()?.use { it.readText() }.orEmpty()
        val o = runCatching { JSONObject(text) }.getOrDefault(JSONObject())
        return if (ok || o.has("error")) o else o.put("error", "Open Manager answered ${conn.responseCode}.")
    } finally { conn.disconnect() }
}
