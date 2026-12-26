package com.opengm.voice

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Everything that has to outlive the screen: settings, the link to the machine, the microphone and the
 * command queue. The activity only shows it, so voice control carries on with the phone locked.
 */
class Remote private constructor(private val app: Context) {
    private val main = Handler(Looper.getMainLooper())
    private val prefs = app.getSharedPreferences("opengm_settings", Context.MODE_PRIVATE)
    private val pairing = PairingStore(app)
    private val voiceprints = PairingStore(app, "opengm_voiceprint_secure")
    private val contract = asset("voice-commands.json")
    val parser = CommandParser(contract)
    val guard = VoiceGuard(runCatching { VoiceprintModel(asset("voiceprint-model.json")) }.getOrNull())
    val debug = FieldDebugRecorder(File(app.filesDir, "field_debug"))
    val audio = AudioPassthroughPlayer(app)

    // Pairing
    var host = ""; var helperHost = ""; var helperPort = 8765; var helperToken = ""
    var managerUrl = ""; var managerPort = 5001; var managerToken = ""; var hostName = "Not paired"

    private val demo = DemoTransport()
    private val ble = BleTransport(app) { helperToken }
    private val wifi = WifiTransport { Triple(helperHost, helperPort, helperToken) }
    val link = LinkRouter(wifi, ble, demo)

    // Settings
    var mode by Setting("mode", "free_lift") { demo.setMode(it) }
    var followMachine by Flag("follow_machine", true)
    var wakeRequired by Flag("wake_required", false)
    var wakeWord by Setting("wake_word", "fred")
    var ringMode by Flag("ring_mode", false)
    var predefined by Flag("predefined", true)
    var guidedPilates by Flag("guided_pilates", true)
    var bandKeyword by Setting("band_keyword", "band")
    var beeps by Flag("beeps", true)
    var connection by Setting("connection", "hybrid") { link.mode = it }
    var demoMode by Flag("demo", false) { link.demoMode = it }
    var guardOn by Flag("voice_guard", false) { guard.enabled = it }
    var customPhrases: Map<String, String>
        get() = runCatching { JSONObject(prefs.getString("custom_phrases", "{}")!!) }.getOrDefault(JSONObject()).let { o -> o.keys().asSequence().associateWith { o.getString(it) } }
        set(v) { prefs.edit().putString("custom_phrases", JSONObject(v).toString()).apply(); updateHints() }

    // Live state
    @Volatile var state: JSONObject? = null; private set
    @Volatile var feedback = ""; private set
    @Volatile var lastHeard = ""; private set
    var onChange: (() -> Unit)? = null

    val engine = VoiceEngine(app, ::heard, { say(it, false) }, { changed() })
    private val worker = Executors.newSingleThreadExecutor()
    private val poller = Executors.newSingleThreadExecutor()
    private val generation = AtomicInteger()
    private val tone by lazy { runCatching { ToneGenerator(AudioManager.STREAM_MUSIC, 60) }.getOrNull() }

    init {
        if (wakeWord == "jarvis") wakeWord = "fred"  // the wake word before 26 December 2026, saved without anybody choosing it
        link.mode = connection
        link.demoMode = demoMode
        demo.setMode(mode)
        guard.enabled = guardOn
        runCatching { voiceprints.load() }.getOrNull()?.let { guard.importProfiles(it) }
        loadPairing()
        updateHints()
    }

    private fun asset(name: String) = JSONObject(app.assets.open(name).bufferedReader().use { it.readText() })

    private fun changed() { main.post { onChange?.invoke() } }
    @Volatile var feedbackOk = true; private set
    fun say(text: String, ok: Boolean = true) { feedback = text; feedbackOk = ok; changed() }

    private fun beep(ok: Boolean) { if (beeps) tone?.startTone(if (ok) ToneGenerator.TONE_PROP_ACK else ToneGenerator.TONE_PROP_NACK, 180) }

    private fun updateHints() {
        val commands = contract.getJSONObject("commands")
        engine.hints = (commands.keys().asSequence().flatMap { k -> commands.getJSONObject(k).optJSONArray("phrases")?.let { a -> List(a.length()) { a.getString(it) } }.orEmpty() }
            + listOf("stop", "turn the weights on", "turn the weights off", "heavier", "lighter", "spotter", "add five pounds", "remove ten pounds", "set weight to", "change", "pounds", "kilos", "extra weight", "chain mode", "eccentric mode", "yellow band", "levels", wakeWord)
            + customPhrases.keys).toList()
    }

    // Pairing

    private fun loadPairing() { read(runCatching { JSONObject(pairing.load() ?: return) }.getOrNull() ?: return) }

    /** Takes over a pairing made by OpenGM on a Mac. */
    fun adopt(o: JSONObject) {
        read(o)
        savePairing()
        say("Paired with $hostName.")
    }

    private fun read(o: JSONObject) {
        host = o.optString("host")
        helperHost = o.optString("helper_host", host)
        helperPort = o.optInt("helper_port", 8765)
        helperToken = o.optString("helper_token")
        managerPort = o.optInt("manager_port", 5001)
        managerToken = o.optString("manager_token")
        managerUrl = o.optString("manager_url")
        hostName = o.optString("host_name", host)
    }

    fun savePairing() {
        ble.close()
        runCatching {
            pairing.save(JSONObject().put("host", host).put("helper_host", helperHost).put("helper_port", helperPort).put("helper_token", helperToken)
                .put("manager_port", managerPort).put("manager_token", managerToken).put("manager_url", managerUrl).put("host_name", hostName).toString())
        }.onFailure { say("Could not save the pairing: ${it.message}") }
        poll()
    }

    val isSetUp: Boolean get() = demoMode || helperHost.isNotEmpty() || (helperToken.isNotEmpty() && BleTransport.permitted(app))
    fun managerBase(): String? = managerUrl.trimEnd('/').ifEmpty { if (host.isEmpty()) null else "http://$host:$managerPort" }
    /** Mirror and audio need the bandwidth of Wi-Fi. */
    fun streamUrl(path: String): String? =
        if (demoMode || helperHost.isEmpty()) null else "http://$helperHost:$helperPort$path?token=${java.net.URLEncoder.encode(helperToken, "UTF-8")}"

    // Machine

    private val polling = java.util.concurrent.atomic.AtomicBoolean(false)

    fun poll() {
        if (!isSetUp) { state = null; changed(); return }
        if (polling.getAndSet(true)) return
        poller.execute {
            val old = state?.let { signature(it) } + link.active
            val next = runCatching { link.state() }.getOrNull()?.takeIf { it.optString("error") != "unauthorized" || run { say("Wrong pairing code for the Gym Monster."); false } }
            state = next
            polling.set(false)
            val m = next?.takeUnless { it.isNull("mode") }?.optString("mode")
            if (followMachine && !demoMode && !opening && m in MODES && m != mode) mode = m!!
            if (old != next?.let { signature(it) } + link.active) changed()
            if (next != null) passOnNotes()
        }
    }

    @Volatile private var passedOn = ""
    @Volatile private var passedAt = 0L

    /**
     * Brings notes, setup and last sets from Open Manager to the machine. A hosted Open Manager cannot reach the machine itself, and
     * one at home may have changed while the machine was off. Wi-Fi only, because Bluetooth is slow and kept for commands.
     */
    private fun passOnNotes() {
        val base = managerBase() ?: return
        if (link.active != "Wi-Fi" || demoMode || managerToken.isEmpty()) return
        val now = android.os.SystemClock.elapsedRealtime()
        if (passedAt != 0L && now - passedAt < 120_000) return
        passedAt = now
        Thread {
            runCatching {
                val r = managerCall("GET", "$base/api/v1/helper/payload", null, managerToken)
                val exercises = r.optJSONObject("exercises") ?: return@runCatching
                val text = "$helperHost $r"
                if (text == passedOn) return@runCatching
                r.remove("exercises")
                if (link.request("PUT", "/notes", r).optBoolean("ok") && link.request("PUT", "/exercise-context", JSONObject().put("exercises", exercises)).optBoolean("ok")) passedOn = text
            }
        }.start()
    }

    private fun signature(o: JSONObject) = JSONObject(o.toString()).apply { remove("timestamp_ms"); remove("observed_at_ms") }.toString()

    fun heard(alternatives: List<String>, samples: FloatArray?) {
        val clip = samples?.let { debug.addClip(it) }
        if (alternatives.isEmpty()) { debug.logEvent("no_speech", JSONObject().put("clip", clip)); return }
        // Take the first alternative that is a command; "ad 5 pounds" is often followed by "add 5 pounds".
        val parsed = alternatives.map { parse(it) }
        // "On" and "off" sound alike. When the phone is not sure which was said, off is the safe one.
        val off = parsed.firstOrNull { p -> p.matched && p.actions.map { it.action } == listOf("turn_off") }
        val best = parsed.firstOrNull { it.matched }?.let { p -> if (off != null && p.actions.any { it.action == "turn_on" }) off else p } ?: parsed.first()
        handle(best, samples, clip)
    }

    private fun parse(text: String) = parser.parse(text, mode = mode, wakeWordEnabled = wakeRequired, wakeWord = wakeWord, bandKeyword = bandKeyword,
        customPhrases = customPhrases, ringMode = ringMode, predefinedGuided = predefined, guidedPilates = guidedPilates)

    /** A command the user typed; the phone's owner is present, so Voice Guard does not apply. */
    fun type(text: String) = handle(parse(text), null, null, typed = true)

    private fun handle(r: ParseResult, samples: FloatArray?, clip: String?, typed: Boolean = false) {
        lastHeard = r.raw
        debug.logEvent("parse_result", JSONObject().put("transcript", r.raw).put("matched", r.matched).put("reason", r.reason ?: JSONObject.NULL)
            .put("wake_word", r.wakeWordMatched).put("mode", mode).put("clip", clip ?: JSONObject.NULL).put("actions", r.actions.joinToString { it.action }))
        if (!r.matched) {
            // With a wake word on, talk that is not for the app is ignored quietly.
            if (r.reason == "wake_word_only") say("Yes? Say a command after \"${r.raw}\".", true)
            else if (r.reason != "missing_wake_word") say("Heard \"${r.raw}\", which is not a command here.", false)
            return
        }
        if (!typed) for (a in r.actions) {
            val v = guard.verify(a.action, engine.micProfile(), samples)
            debug.logEvent("voice_guard", JSONObject().put("score", v.score).put("snr_db", v.snrDb).put("reason", v.reason))
            if (!v.allowed) {
                say("Voice Guard: " + (GUARD_TEXT[v.reason] ?: v.reason), false)
                return beep(false)
            }
        }
        send(r.actions)
    }

    /** The Free Lift, Guided, Pilates and Rowing buttons. The machine has no page to open for a guided workout; that starts from its own list. */
    fun open(mode: String) {
        this.mode = mode
        val page = state?.optString("page")
        if (!isSetUp || demoMode || mode == "guided" || (page != "home" && page != "lift")) { changed(); return poll() }
        opening = true  // until the machine has switched, it would only switch the phone back
        changed()
        send("open_mode", mapOf("mode" to mode))
        worker.execute { opening = false; poll() }
    }
    @Volatile private var opening = false

    fun send(action: String, params: Map<String, Any> = emptyMap()) = send(listOf(ParsedAction(action, params)))

    /** Runs the actions in order and stops at the first one that fails, so a chain never half-applies silently. */
    private fun send(actions: List<ParsedAction>) {
        if (!isSetUp) return say("Connect to a Gym Monster first, or turn on Demo Mode.", false)
        val cancel = actions.any { it.action == "cancel_command" }
        if (cancel) {
            generation.incrementAndGet()  // drops everything still waiting
            Thread { runCatching { link.command("cancel_command") }; say("Cancelled"); beep(true) }.start()
            return
        }
        val mine = generation.get()
        worker.execute {
            val done = ArrayList<String>()
            for (a in actions) {
                if (generation.get() != mine) return@execute
                val began = System.currentTimeMillis()
                val reply = try { link.command(a.action, a.params) } catch (e: Exception) { JSONObject().put("ok", false).put("detail", e.message ?: "no answer") }
                debug.logEvent("helper_command", JSONObject().put("action", a.action).put("ok", reply.optBoolean("ok")).put("reason", reply.optString("reason"))
                    .put("detail", reply.optString("detail")).put("link", link.active ?: JSONObject.NULL).put("latency_ms", System.currentTimeMillis() - began))
                reply.optJSONObject("state")?.let { state = it }
                done += describeReply(a.action, reply)
                say(done.joinToString("\n"), reply.optBoolean("ok"))
                if (!reply.optBoolean("ok")) return@execute beep(false)
            }
            beep(true)
        }
    }

    // Microphone and background service

    fun startListening() {
        val problem = engine.unavailableReason()
        if (problem != null) return say(problem, false)
        app.startForegroundService(Intent(app, HotMicService::class.java))
    }

    fun stopListening() { app.stopService(Intent(app, HotMicService::class.java)) }

    fun saveVoiceprint() { runCatching { voiceprints.save(guard.exportProfiles()) } }

    fun exportDebug(): File? = debug.stopAndExportZip(JSONObject().put("model", Build.MODEL).put("android", Build.VERSION.RELEASE).put("microphone", engine.activeMicLabel())
        .put("locale", Locale.getDefault().toString()).put("wake_word_enabled", wakeRequired).put("voice_guard_enabled", guardOn).put("connection_mode", connection)
        .put("helper_reachable", state != null))

    private inner class Setting(val key: String, val default: String, val apply: (String) -> Unit = {}) {
        operator fun getValue(r: Any?, p: Any?): String = prefs.getString(key, default)!!
        operator fun setValue(r: Any?, p: Any?, v: String) { prefs.edit().putString(key, v).apply(); apply(v); changed() }
    }
    private inner class Flag(val key: String, val default: Boolean, val apply: (Boolean) -> Unit = {}) {
        operator fun getValue(r: Any?, p: Any?): Boolean = prefs.getBoolean(key, default)
        operator fun setValue(r: Any?, p: Any?, v: Boolean) { prefs.edit().putBoolean(key, v).apply(); apply(v); changed() }
    }

    companion object {
        val MODES = listOf("free_lift", "guided", "pilates", "rowing")
        private val GUARD_TEXT = mapOf(
            "speaker_mismatch" to "that did not sound like you.", "too_noisy" to "too noisy to be sure it was you.",
            "too_short" to "that was too short to check.", "no_voiceprint_for_mic" to "record your voice with this microphone first.",
            "audio_unavailable" to "checking your voice needs Android 13 or later.")
        @Volatile private var instance: Remote? = null
        fun get(c: Context): Remote = instance ?: synchronized(this) { instance ?: Remote(c.applicationContext).also { instance = it } }
    }
}
