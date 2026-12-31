package com.opengm.helper

import android.content.Context
import android.os.Build
import android.provider.Settings
import org.json.JSONObject
import java.util.concurrent.FutureTask

/** The JSON endpoints, shared by the Wi-Fi server and the Bluetooth link. */
class HelperApi(private val context: Context) {
    class Reply(val status: Int, val body: JSONObject)

    private val installed = context.packageManager.getPackageInfo(context.packageName, 0)
    private val version: String = installed.versionName ?: "?"

    fun health(): JSONObject = JSONObject()
        .put("status", "ok").put("version", version)
        .put("build", @Suppress("DEPRECATION") installed.versionCode)  // apps compare this one: the version went back to 1.0.0, the build never does
        .put("android_sdk", Build.VERSION.SDK_INT)
        .put("capabilities", JSONObject()
            .put("accessibility", SpeedianceAccessibilityService.instance != null)
            .put("touch", SpeedianceAccessibilityService.instance?.canTouch() == true)
            .put("overlays", Settings.canDrawOverlays(context) || SpeedianceAccessibilityService.instance != null)
            .put("mirror", MediaBridge.mirrorActive)
            .put("audio", MediaBridge.audioActive)
            .put("bluetooth", BleLink.active)
            .put("sticks3_usb", HelperForegroundService.stick?.connected == true)
            .put("sticks3_mic", HelperForegroundService.stick?.micAvailable == true)
            .put("auto_extra_weight", true)
            .put("auto_skip_rest", true)
            .put("self_care", SelfCare.able)
            .put("remote_care", WirelessDebugging.available(context)))

    /** Reading the screen and touching it are separate parts, and only reading comes back by itself after a restart. */
    private fun state(): JSONObject = HelperState.toJson()
        .put("touch_ready", SpeedianceAccessibilityService.instance?.canTouch() == true)

    private fun restJson(): JSONObject = HelperState.toJson().getJSONObject("auto_skip_rest")

    private fun debugging() = JSONObject().put("available", WirelessDebugging.available(context)).put("on", WirelessDebugging.isOn(context))

    private fun error(status: Int, code: String, detail: String) =
        Reply(status, JSONObject().put("ok", false).put("error", code).put("reason", code).put("detail", detail))

    fun handle(method: String, path: String, raw: String, encrypted: Boolean = false): Reply {
        val body = if (raw.isBlank()) JSONObject() else runCatching { JSONObject(raw) }.getOrNull()
            ?: return error(400, "bad_json", "The request body is not a JSON object.")
        val screen = SpeedianceAccessibilityService.instance
        val off by lazy { error(503, "accessibility_off", "Turn on Open GM Helper in the Gym Monster's Accessibility settings.") }
        return when ("$method $path") {
            "GET /health" -> Reply(200, health())
            "GET /state" -> {
                if (screen == null) HelperState.clearObservation() else screen.refreshNow()
                val stick = HelperForegroundService.stick?.diagnostics() ?: JSONObject().put("connected", false).put("mic", false).put("standby", false)
                    .put("peak", JSONObject.NULL).put("registered", JSONObject.NULL).put("total", JSONObject.NULL)
                    .put("cycles", JSONObject.NULL).put("heard", JSONObject.NULL).put("age_ms", JSONObject.NULL).put("link", JSONObject.NULL).put("battery", JSONObject.NULL).put("software", JSONObject.NULL)
                stick.put("usb", HelperForegroundService.stick?.status ?: "helper stopped")
                Reply(200, state().put("sticks3", stick))
            }
            "POST /stick/audio" -> {
                if (!encrypted) return error(403, "secure_connection_required", "Use encrypted Wi-Fi for the Stick microphone.")
                val result = HelperForegroundService.stick?.poll(body)
                    ?: return error(409, "stick_unavailable", "The Stick microphone is unavailable or in use.")
                Reply(200, result)
            }
            "POST /command" -> {
                if (!StickAudio.marked(body)) return command(body, screen ?: return off)
                if (!encrypted) return error(403, "secure_connection_required", "Use encrypted Wi-Fi for Stick commands.")
                if (body.optString("type") == "tap" || body.optString("action") in setOf("cancel_command", "ring_long_press", "ring_double_press") ||
                    body.optString("command_id").isBlank())
                    return error(400, "stick_command", "Use a voice command with a unique ID.")
                val current = HelperForegroundService.stick?.guard(body)
                if (current == null || !current()) return error(409, "stick_expired", "The Stick voice session ended.")
                command(body, screen ?: return off, current)
            }
            "GET /debugging" -> Reply(200, debugging())
            "POST /debugging" -> when (body.opt("enabled")) {
                true -> if (WirelessDebugging.lend(context)) Reply(200, debugging().put("ok", true))
                    else if (WirelessDebugging.available(context)) error(409, "busy", "The Gym Monster is busy with its own setup. Try again in a minute.")
                    else error(409, "not_allowed", "Install the helper from Open GM once, so it may do this.")
                false -> { WirelessDebugging.giveBack(context); Reply(200, debugging().put("ok", true)) }
                else -> error(400, "bad_request", "Send enabled as true or false.")
            }
            "POST /touch/start" -> {
                val problem = when {
                    screen == null -> return off
                    TouchClient.ready() -> null
                    !SelfCare.enrolled -> "Connect Open GM on a computer or Android phone once, then the helper can do this by itself."
                    else -> SelfCare.attempt(CarePlan.Job.TOUCH)
                }
                if (problem == null) Reply(200, JSONObject().put("ok", true).put("state", state())) else error(409, "touch_not_started", problem)
            }
            "GET /debug/usb" -> Reply(200, JSONObject().put("port", org.json.JSONArray(TouchClient.ask("usb").orEmpty().split('|').filter { it.isNotBlank() })))
            "GET /debug/ui-tree" -> Reply(200, (screen ?: return off).dumpUiTree())
            "GET /scan" -> Reply(200, (screen ?: return off).scanJson())
            "POST /scan" -> if ((screen ?: return off).startScan(body.optBoolean("only_current"), body.optBoolean("only_missing"))) Reply(200, screen.scanJson().put("ok", true))
                else error(409, "scan_running", "A command or scan is already running.")
            "DELETE /scan" -> { (screen ?: return off).stopScan(); Reply(200, screen.scanJson().put("ok", true)) }
            "GET /scan/map" -> Reply(200, (screen ?: return off).map().json)
            "GET /selectors" -> Reply(200, (screen ?: return off).selectors())
            "PUT /selectors" -> Reply(200, (screen ?: return off).updateSelectors(body))
            "DELETE /selectors" -> Reply(200, (screen ?: return off).resetSelectors())
            "POST /selectors/teach" -> teach(body, screen ?: return off)
            "PUT /notes" -> Reply(200, JSONObject().put("ok", true)
                .put("notes_count", HelperState.saveNotes(body.optJSONObject("notes") ?: JSONObject(), body.optJSONObject("names"), body.optBoolean("replace"))))
            "PUT /exercise-context" -> Reply(200, JSONObject().put("ok", true)
                .put("count", HelperState.saveContexts(body.optJSONObject("exercises") ?: JSONObject())))
            "GET /overlays" -> Reply(200, HelperState.overlayConfig.toJson())
            "PUT /overlays" -> {
                HelperState.saveOverlays(body)
                Reply(200, JSONObject().put("ok", true).put("overlays", HelperState.overlayConfig.toJson())
                    .put("visible", Settings.canDrawOverlays(context) || screen != null))
            }
            "GET /auto-extra-weight" -> Reply(200, HelperState.autoExtraWeight.toJson())
            "PUT /auto-extra-weight" -> {
                val keys = listOf("target_pct", "barbell_min", "barbell_max", "non_barbell_min", "non_barbell_max")
                if ((body.has("enabled") && body.opt("enabled") !is Boolean) ||
                    keys.any { body.has(it) && body.opt(it) !is Number } ||
                    !AutoExtraWeightConfig.fromJson(body, HelperState.autoExtraWeight).valid())
                    return error(400, "invalid_config", "Use kg or lbs, 0–100 percent and ordered, non-negative weight limits.")
                HelperState.saveAutoExtraWeight(body)
                Reply(200, JSONObject().put("ok", true).put("config", HelperState.autoExtraWeight.toJson()))
            }
            "GET /auto-skip-rest" -> Reply(200, restJson())
            "PUT /auto-skip-rest" -> {
                val on = body.opt("enabled") as? Boolean ?: return error(400, "bad_request", "Send enabled as true or false.")
                HelperState.saveAutoSkipRest(on)
                screen?.autoSkipChanged()
                HelperState.notifyListeners()
                Reply(200, JSONObject().put("ok", true).put("config", restJson()))
            }
            else -> error(404, "not_found", "$method $path does not exist.")
        }
    }

    /** Phones retry over the other link when a reply is lost, so a repeated id returns the first result instead of pressing twice. */
    private data class Entry(val request: String, val task: FutureTask<Reply>)
    private val recent = LinkedHashMap<String, Entry>()

    /** A USB operation must still belong to the approved attachment at gesture time. */
    internal fun stickCommand(request: StickProtocol.Request, current: () -> Boolean): JSONObject? {
        val screen = SpeedianceAccessibilityService.instance ?: return null
        val raw = request.body ?: return null
        return command(JSONObject(raw), screen, current).body
    }

    private fun command(body: JSONObject, screen: SpeedianceAccessibilityService, current: (() -> Boolean)? = null): Reply {
        val id = body.optString("command_id")
        if (id.isEmpty()) return execute(body, screen, current)
        if (body.opt("command_id") !is String || id.length > 128) return error(400, "bad_id", "Use a short, unique command ID.")
        val identity = canonical(body)
        val task = FutureTask { execute(body, screen, current) }
        val first = synchronized(recent) {
            val hit = recent[id]
            if (hit != null && hit.request != identity)
                return error(409, "id_conflict", "This command ID was already used for another request.")
            if (hit == null) {
                if (recent.size >= 64) {
                    val done = recent.entries.firstOrNull { it.value.task.isDone }?.key
                        ?: return error(409, "busy", "Please check the machine and try again.")
                    recent.remove(done)
                }
                recent[id] = Entry(identity, task)
            }
            hit?.task ?: task
        }
        if (first === task) task.run()
        return first.get()
    }

    private fun canonical(o: JSONObject): String = o.keys().asSequence().sorted().joinToString(",", "{", "}") { key ->
        val value = o.get(key)
        JSONObject.quote(key) + ":" + when (value) {
            is JSONObject -> canonical(value)
            is String -> JSONObject.quote(value)
            else -> value.toString()
        }
    }

    private fun execute(body: JSONObject, screen: SpeedianceAccessibilityService, current: (() -> Boolean)?): Reply {
        if (screen.scanning) return error(409, "scan_running", "OpenGM is scanning Speediance's screens. Stop the scan first.")
        if (body.optString("type") == "tap") {
            val x = body.optDouble("nx")
            val y = body.optDouble("ny")
            if (body.opt("nx") !is Number || body.opt("ny") !is Number || x !in 0.0..1.0 || y !in 0.0..1.0)
                return error(400, "bad_tap", "nx and ny must be numbers from 0 to 1.")
            return Reply(200, screen.executor.tap(x, y).toJson())
        }
        if (body.has("params") && body.optJSONObject("params") == null)
            return error(400, "bad_params", "Command parameters must be an object.")
        val action = body.optString("action")
        if (action.isEmpty()) return error(400, "missing_action", "No action was given.")
        val result = if (action == "cancel_command") screen.executor.cancel() else screen.executor.run(action, body.optJSONObject("params") ?: JSONObject(), current)
        screen.refreshNow()
        return Reply(200, result.toJson().put("state", state()))
    }

    private fun teach(body: JSONObject, screen: SpeedianceAccessibilityService): Reply {
        val reader = body.optString("reader")
        val key = reader.ifEmpty { body.optString("action") }
        val x = body.optDouble("nx")
        val y = body.optDouble("ny")
        if (!key.matches(Regex("[a-z0-9_]{2,40}")) || body.opt("nx") !is Number || body.opt("ny") !is Number || x !in 0.0..1.0 || y !in 0.0..1.0) return error(400, "bad_teach", "Send action or reader, plus nx and ny.")
        val spec = screen.teach(key, reader.isNotEmpty(), x, y)
            ?: return error(409, "nothing_there", if (key == "end_rest") "Tap the button that ends the rest while the rest screen is showing." else if (reader.isEmpty()) "Open the Speediance app on the Gym Monster first." else "There is no text at that spot.")
        return Reply(200, JSONObject().put("ok", true).put("key", key).put("selector", spec))
    }
}
