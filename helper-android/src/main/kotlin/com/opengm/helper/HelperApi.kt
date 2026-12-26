package com.opengm.helper

import android.content.Context
import android.os.Build
import android.provider.Settings
import org.json.JSONObject
import java.util.concurrent.FutureTask

/** The JSON endpoints, shared by the Wi-Fi server and the Bluetooth link. */
class HelperApi(private val context: Context) {
    private val NO_TOUCH = "Touch control is off. It stops when the Gym Monster restarts; open OpenGM on the Mac to start it again."
    class Reply(val status: Int, val body: JSONObject)

    private val version: String = context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "?"

    fun health(): JSONObject = JSONObject()
        .put("status", "ok").put("version", version).put("android_sdk", Build.VERSION.SDK_INT)
        .put("capabilities", JSONObject()
            .put("accessibility", SpeedianceAccessibilityService.instance != null)
            .put("touch", SpeedianceAccessibilityService.instance?.canTouch() == true)
            .put("overlays", Settings.canDrawOverlays(context) || SpeedianceAccessibilityService.instance != null)
            .put("mirror", MediaBridge.mirrorActive)
            .put("audio", MediaBridge.audioActive)
            .put("bluetooth", BleLink.active)
            .put("auto_extra_weight", true))

    private fun error(status: Int, code: String, detail: String) =
        Reply(status, JSONObject().put("ok", false).put("error", code).put("reason", code).put("detail", detail))

    fun handle(method: String, path: String, raw: String): Reply {
        val body = if (raw.isBlank()) JSONObject() else runCatching { JSONObject(raw) }.getOrNull()
            ?: return error(400, "bad_json", "The request body is not a JSON object.")
        val screen = SpeedianceAccessibilityService.instance
        val off by lazy { error(503, "accessibility_off", "Turn on Open GM Helper in the Gym Monster's Accessibility settings.") }
        return when ("$method $path") {
            "GET /health" -> Reply(200, health())
            "GET /state" -> Reply(200, HelperState.toJson())
            "POST /command" -> command(body, screen ?: return off)
            "GET /debug/ui-tree" -> Reply(200, (screen ?: return off).dumpUiTree())
            "GET /scan" -> Reply(200, (screen ?: return off).scanJson())
            "POST /scan" -> if ((screen ?: return off).startScan(body.optBoolean("only_current"), body.optBoolean("only_missing"))) Reply(200, screen.scanJson().put("ok", true))
                else error(409, "scan_running", "A scan is already running.")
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
                HelperState.saveAutoExtraWeight(body)
                Reply(200, JSONObject().put("ok", true).put("config", HelperState.autoExtraWeight.toJson()))
            }
            else -> error(404, "not_found", "$method $path does not exist.")
        }
    }

    /** Phones retry over the other link when a reply is lost, so a repeated id returns the first result instead of pressing twice. */
    private val recent = object : LinkedHashMap<String, FutureTask<Reply>>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, FutureTask<Reply>>?) = size > 64
    }

    private fun command(body: JSONObject, screen: SpeedianceAccessibilityService): Reply {
        val id = body.optString("command_id")
        if (id.isEmpty()) return execute(body, screen)
        val task = FutureTask { execute(body, screen) }
        val first = synchronized(recent) { recent[id] ?: task.also { recent[id] = it } }
        if (first === task) task.run()
        return first.get()
    }

    private fun execute(body: JSONObject, screen: SpeedianceAccessibilityService): Reply {
        if (screen.scanning) return error(409, "scan_running", "OpenGM is scanning Speediance's screens. Stop the scan first.")
        if (body.optString("type") == "tap") {
            val x = body.optDouble("nx")
            val y = body.optDouble("ny")
            if (x.isNaN() || y.isNaN()) return error(400, "bad_tap", "nx and ny must be numbers from 0 to 1.")
            val ok = screen.tap(x, y)
            return Reply(200, JSONObject().put("ok", ok).put("action", "tap").put("reason", if (ok) "pressed" else "tap_failed")
                .put("detail", if (ok) "" else NO_TOUCH))
        }
        val action = body.optString("action")
        if (action.isEmpty()) return error(400, "missing_action", "No action was given.")
        val result = if (action == "cancel_command") screen.executor.cancel() else screen.executor.run(action, body.optJSONObject("params") ?: JSONObject())
        screen.nodes()?.let { HelperState.update(screen.observe(it)) }
        return Reply(200, result.toJson().put("state", HelperState.toJson()))
    }

    private fun teach(body: JSONObject, screen: SpeedianceAccessibilityService): Reply {
        val reader = body.optString("reader")
        val key = reader.ifEmpty { body.optString("action") }
        val x = body.optDouble("nx")
        val y = body.optDouble("ny")
        if (!key.matches(Regex("[a-z0-9_]{2,40}")) || x.isNaN() || y.isNaN()) return error(400, "bad_teach", "Send action or reader, plus nx and ny.")
        val spec = screen.teach(key, reader.isNotEmpty(), x, y)
            ?: return error(409, "nothing_there", if (reader.isEmpty()) "Open the Speediance app on the Gym Monster first." else "There is no text at that spot.")
        return Reply(200, JSONObject().put("ok", true).put("key", key).put("selector", spec))
    }
}
