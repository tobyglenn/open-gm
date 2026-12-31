package com.opengm.voice

import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.net.SocketTimeoutException
import javax.net.ssl.SSLException
import java.util.UUID

/** One way to reach the helper. [request] throws IOException when the machine did not answer. */
interface Transport {
    val name: String
    fun available(): Boolean
    fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean = { true }): JSONObject
    fun close() {}
}

internal fun checkCurrent(current: () -> Boolean) {
    if (!current()) throw IOException("The request was cancelled or expired.")
}

/** What the app sends the machine about the person's training, rather than to control it. */
internal val PERSONAL = setOf("/notes", "/exercise-context")

/** The server may have received this write. Never replay it on another link. */
class UncertainDelivery(cause: IOException) : IOException("The command was not confirmed. Check the machine.", cause)

class WifiTransport(target: Pairing) : Transport {
    override val name = "Wi-Fi"
    private val available = target.hasHelper && target.helperHost.isNotEmpty()
    private val controls = SecureTransport.Helper(target.helperHost, target.helperPort, target.helperToken, target.helperEncrypted)
    /** Notes and workout details are encrypted even when the person chose Original Wi-Fi for the controls. */
    private val personal = if (target.helperEncrypted) controls else SecureTransport.Helper(target.helperHost, target.helperPort, target.helperToken, true)
    override fun available() = available
    override fun close() { controls.close(); personal.close() }

    fun stream(path: String, current: () -> Boolean) = StreamEndpoint(controls, path, current)

    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean): JSONObject {
        val helper = if (path in PERSONAL) personal else controls
        val conn = helper.open(path, timeoutMs, current)
        var sent = false
        var consumed = false
        try {
            checkCurrent(current)
            conn.requestMethod = method
            if (body != null) {
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                val bytes = body.toString().toByteArray()
                conn.setFixedLengthStreamingMode(bytes.size)
                conn.connect()
                checkCurrent(current)
                conn.outputStream.use { checkCurrent(current); sent = true; it.write(bytes) }
            }
            val code = conn.responseCode
            if (code in 300..399) throw IOException("Unexpected redirect from the Gym Monster. Check its address.")
            val text = (if (code < 400) conn.inputStream else conn.errorStream)?.bufferedReader()?.use { it.readText() }.orEmpty()
            consumed = true
            val reply = runCatching { JSONObject(text) }.getOrNull() ?: throw IOException("Unexpected reply ($code)")
            return if (code < 400) reply else reply.put("ok", false).put("http_status", code)
        } catch (error: IOException) {
            if (error is SSLException) helper.invalidate()
            if (sent) throw UncertainDelivery(error)
            if (error is SSLException) throw IOException("Update Open GM Helper and verify the pairing code.", error)
            throw error
        } finally {
            helper.release(conn, consumed)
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

    /** "home" or "rest" while the pretend machine shows one of those instead of a mode. */
    private var screen: String? = null
    fun show(name: String) = synchronized(this) {
        if (name == "home" || name == "rest") { screen = name; on = false } else { screen = null; mode = name }
    }

    private val overlays = JSONObject()
    private var skipRest = false
    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean): JSONObject = synchronized(this) {
        checkCurrent(current)
        if (path == "/overlays") {
            if (method == "PUT" && body != null) for (k in body.keys()) overlays.put(k, body.get(k))
            return JSONObject(overlays.toString()).put("ok", true)
        }
        if ("$method $path" == "PUT /auto-skip-rest") { skipRest = body?.optBoolean("enabled") == true; return JSONObject().put("ok", true) }
        if ("$method $path" != "POST /command") return if (path == "/state") state() else JSONObject().put("ok", true).put("demo", true)
        val p = body?.optJSONObject("params") ?: JSONObject()
        val list = p.optJSONArray("bands")?.let { a -> List(a.length()) { a.getString(it) } }.orEmpty()
        val delta = p.optDouble("delta", 5.0)
        fun lbs(v: Double) = if (p.optString("unit") == "kg") Math.round(v * 2.2046).toDouble() else v
        var action = body?.optString("action").orEmpty()
        if (body?.optString("type") == "tap") {
            action = "tap"
            val x = body.optDouble("nx")
            val y = body.optDouble("ny")
            if (x in 0.31..0.69 && y in 0.74..0.93) on = !on
            else if (!on && y in 0.28..0.66) {
                val sign = if (x < 0.33) -1 else if (x > 0.67) 1 else 0
                if (mode == "rowing") level = (level + sign).coerceIn(1, 20)
                else if (mode != "pilates") weight = (weight + 5 * sign).coerceIn(5.0, 220.0)
            }
        }
        if (on && action in setOf("add_weight", "remove_weight", "set_weight", "change_weight", "set_extra_weight",
                "set_mode", "set_assistance", "set_barbell", "set_dumbbell", "add_band", "remove_band", "set_bands",
                "remove_all_bands", "add_levels", "remove_levels"))
            return reply(action, false, "weight_is_on", "Turn the weight off before changing this setting.")
        when (action) {
            "turn_on" -> { on = true; screen = null }
            "turn_off" -> on = false
            "end_rest" -> screen = null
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
        val workout = JSONObject()
        if (lifting) workout.put("exercise", "Barbell Bench Press").put("set", 1).put("sets", 3).put("reps", if (on) 7 else 0).put("reps_target", 12)
            .put("volume", 2400).put("calories", 86).put("seconds", 754).put("next_exercise", n(if (screen == "rest") "Barbell Row" else null))
        screen?.let { return JSONObject().put("page", it).put("mode", JSONObject.NULL).put("weight_on", JSONObject.NULL).put("controller_ready", true)
            .put("workout", if (it == "rest") workout else JSONObject()).put("auto_skip_rest", skipRestState()) }
        return JSONObject().put("workout", workout).put("page", if (mode == "guided") "workout" else "lift").put("mode", mode).put("weight_on", on).put("weight_value", n(if (lifting) weight else null))
            .put("extra_weight_value", n(if (hasExtra) extra else null)).put("unit", "lbs").put("implement", implement)
            .put("resistance_mode", resistance).put("assistance", assistance).put("rowing_level", n(if (mode == "rowing") level else null))
            .put("pilates_bands", JSONArray(bands)).put("exercise_name", if (lifting) "Barbell Bench Press" else JSONObject.NULL)
            .put("active_note", if (lifting) "Keep elbows in and lower slowly." else "").put("controller_ready", true)
            .put("auto_skip_rest", skipRestState())
    }
    private fun skipRestState() = JSONObject().put("enabled", skipRest).put("skipped", 0).put("stuck", false).put("unknown_buttons", JSONArray())
}

/**
 * Use an available backup only when a write could not have reached the machine.
 * An ambiguous write or timeout ends the request, even with a command id.
 */
class LinkRouter(private val wifi: Transport, private val bluetooth: Transport, private val demo: Transport) {
    /** "wifi", "bluetooth" or "hybrid". Bluetooth mode still falls back to Wi-Fi when it is set up. */
    @Volatile var mode = "hybrid"
    @Volatile var demoMode = false
    @Volatile private var closed = false

    fun close() {
        closed = true
        active = null
        preferred = null
        bluetooth.close()
        wifi.close()
    }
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

    fun request(method: String, path: String, body: JSONObject? = null, timeoutMs: Int = 6000, current: () -> Boolean = { true }): JSONObject {
        var last: IOException? = null
        var setupIssue: IOException? = null
        val wasDemo = demoMode
        val valid = { !closed && wasDemo == demoMode && current() }
        checkCurrent(valid)
        val links = order()
        for (t in links) {
            checkCurrent(valid)
            try {
                return t.request(method, path, body, timeoutMs, valid).also {
                    checkCurrent(valid)
                    active = t.name
                    preferred = t
                }
            } catch (e: IOException) {
                if (e is UncertainDelivery || e is SocketTimeoutException && method != "GET") throw e
                if (e.message?.startsWith("Update Open GM Helper") == true || e.message?.startsWith("Pair the Gym Monster") == true)
                    setupIssue = e
                last = e
            } catch (e: SecurityException) {
                last = IOException("Allow nearby devices or choose Wi-Fi.", e)
            }
        }
        active = null
        setupIssue?.let { throw it }
        if (links.size > 1) throw IOException("The Gym Monster did not answer over ${links.joinToString(" or ") { it.name }}.")
        throw last ?: IOException("Not connected to a Gym Monster.")
    }

    fun command(action: String, params: Map<String, Any> = emptyMap(), current: () -> Boolean = { true }): JSONObject = request("POST", "/command",
        JSONObject().put("action", action).put("params", JSONObject(params.mapValues { (_, v) -> if (v is List<*>) JSONArray(v) else v }))
            .put("command_id", UUID.randomUUID().toString()), 45_000, current)

    fun tap(nx: Double, ny: Double, current: () -> Boolean = { true }): JSONObject = request("POST", "/command",
        JSONObject().put("type", "tap").put("nx", nx).put("ny", ny).put("command_id", UUID.randomUUID().toString()), current = current)

    fun state(): JSONObject = request("GET", "/state", null, 3000)

    /** Notes and workout details, over Wi-Fi only. A failure here says nothing about the link that carries commands. */
    fun sendPersonal(path: String, body: JSONObject): JSONObject {
        require(path in PERSONAL)
        return wifi.request("PUT", path, body, 6000) { !closed && !demoMode }
    }

    fun stream(path: String): StreamEndpoint? {
        if (wifi !is WifiTransport || !wifi.available() || closed || demoMode) return null
        return wifi.stream(path) { !closed && !demoMode }
    }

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
        else -> if (!r.optBoolean("confirmed") && detail.isEmpty()) "$name sent. Check the machine." else name + if (detail.isEmpty()) " done" else ": $detail"
    }
}

/** One request to Open Manager, returning its status and text. Never on the main thread.
 * [revision] names the Speediance session a change was made for, so it can't land in another account. */
fun managerSend(method: String, url: String, body: JSONObject?, token: String, pin: String, revision: String = "", wait: Int = 0, current: () -> Boolean = { true }): Pair<Int, String> {
    if (!AddressPolicy.request(url)) throw IOException("Use the HTTPS address from Open Manager.")
    if (token.isNotEmpty() && !AddressPolicy.secret(token)) throw IOException("Check your Open Manager token.")
    checkCurrent(current)
    val conn = SecureTransport.https(url, pin)
    if (wait > 0) conn.readTimeout = wait
    var consumed = false
    try {
        checkCurrent(current)
        conn.requestMethod = method
        if (token.isNotEmpty()) conn.setRequestProperty("Authorization", "Bearer $token")
        if (revision.isNotEmpty()) conn.setRequestProperty("X-OpenGM-Session", revision)
        if (body != null) {
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            val bytes = body.toString().toByteArray()
            conn.setFixedLengthStreamingMode(bytes.size)
            conn.connect()
            checkCurrent(current)
            conn.outputStream.use { checkCurrent(current); it.write(bytes) }
        }
        val code = conn.responseCode
        if (code in 300..399) throw IOException("Open Manager redirected this request. Enter the final address in Connection.")
        val text = (if (code in 200..299) conn.inputStream else conn.errorStream)?.bufferedReader()?.use { it.readText() }.orEmpty()
        checkCurrent(current)
        consumed = true
        return code to text
    } catch (_: javax.net.ssl.SSLException) {
        throw IOException("Could not verify Open Manager. Check the HTTPS address or pair again to trust the new certificate.")
    } finally { if (!consumed) conn.disconnect() }
}

/** One request that reads or sends JSON, for the app's own tabs. Never on the main thread. */
fun managerCall(method: String, url: String, body: JSONObject?, token: String, pin: String, current: () -> Boolean = { true }): JSONObject {
    // The subscribed provider can take up to a minute to produce a draft.
    val (code, text) = managerSend(method, url, body, token, pin, wait = if (url.endsWith("/api/v1/workout-builder/draft")) 75_000 else 0, current = current)
    if (code == 401 || code == 403) throw IOException("Check the Open Manager token and its permissions in Access.")
    val o = runCatching { JSONObject(text) }.getOrNull() ?: throw IOException("Open Manager did not return data. Check the address.")
    return if (code in 200..299 || o.has("error")) o else o.put("error", "Open Manager answered $code.")
}
