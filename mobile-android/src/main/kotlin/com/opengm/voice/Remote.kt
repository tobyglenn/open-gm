package com.opengm.voice

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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

    private val demo = DemoTransport()
    @Volatile var target = Pairing()
        private set
    @Volatile lateinit var link: LinkRouter
        private set

    // Settings
    var mode by Setting("mode", "free_lift") { demo.setMode(it) }
    var wakeRequired by Flag("wake_required", false)
    var wakeWord by Setting("wake_word", "fred") { updateHints() }
    var ringMode by Flag("ring_mode", false)
    var predefined by Flag("predefined", true)
    var guidedPilates by Flag("guided_pilates", true)
    var bandKeyword by Setting("band_keyword", "band")
    var beeps by Flag("beeps", true)
    var connection by Setting("connection", "hybrid") { changeTarget(target) }
    var demoMode by Flag("demo", false) { changeTarget(target) }
        private set
    var guardOn by Flag("voice_guard", false) { guard.enabled = it }
    var customPhrases: Map<String, String>
        get() = runCatching { JSONObject(prefs.getString("custom_phrases", "{}")!!) }.getOrDefault(JSONObject()).let { o -> o.keys().asSequence().associateWith { o.getString(it) } }
        set(v) { prefs.edit().putString("custom_phrases", JSONObject(v).toString()).apply(); updateHints() }

    // Live state
    @Volatile var state: JSONObject? = null; private set
    @Volatile var activating = false; private set
    @Volatile var checkResistance = false; private set
    @Volatile var feedback = ""; private set
    @Volatile var lastHeard = ""; private set
    var onChange: (() -> Unit)? = null

    val engine = VoiceEngine(app, ::heard, ::speechError, { changed() })

    private fun speechError(message: String) {
        main.post {
            stopListening()
            say(message, false)
        }
    }
    private val worker = Executors.newSingleThreadExecutor()
    private val poller = Executors.newSingleThreadExecutor()
    private val generation = AtomicInteger()
    private val tone by lazy { runCatching { ToneGenerator(AudioManager.STREAM_MUSIC, 60) }.getOrNull() }

    init {
        if (!prefs.getBoolean("wake_migrated", false)) {
            if (wakeWord == "jarvis") wakeWord = "fred"
            prefs.edit().putBoolean("wake_migrated", true).apply()
        }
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
            + listOf("stop", "turn the weights on", "turn the weights off", "heavier", "lighter", "spotter", "add", "remove", "set the weights to", "change", "pounds", "kilos", "extra weight", "chain mode", "eccentric mode", "yellow band", "levels", wakeWord)
            + customPhrases.keys).toList()
    }

    // Pairing

    private fun loadPairing() {
        val saved = runCatching { pairing.load()?.let { Pairing.from(JSONObject(it)) } }
        val value = saved.getOrNull()
        if (value != null && value.problem() == null) target = value
        else if (saved.isFailure || value != null) say(value?.problem() ?: "Check the saved pairing and enter the addresses and codes again.", false)
        link = router(target)
    }

    private fun router(p: Pairing) = LinkRouter(
        WifiTransport(p),
        BleTransport(app) { p.helperToken }, demo
    ).also { it.mode = connection; it.demoMode = demoMode }

    /** Commands, callbacks and streams belong to one immutable destination. Never reuse them with a new one. */
    private fun changeTarget(next: Pairing) {
        generation.incrementAndGet()
        stopListening()
        audio.stop()
        link.close()
        target = next
        state = null
        activating = false
        checkResistance = false
        lastHeard = ""
        feedback = ""
        passedOn = ""
        passedAt = 0L
        away = false
        link = router(next)
        changed()
        poll()
    }

    fun setDemo(on: Boolean) {
        if (on == demoMode) return
        demoMode = on
        if (!on) say(if (target.hasHelper) "Demo ended. Check the machine before training." else "")
    }

    /** Takes over a pairing made by OpenGM on a Mac. */
    fun adopt(o: JSONObject): Boolean {
        val next = runCatching { Pairing.from(o) }.getOrNull() ?: return false
        return savePairing(next.withEncryption(true))   // only a person using this phone can turn encryption off
    }

    fun savePairing(next: Pairing): Boolean {
        next.problem()?.let { say(it, false); return false }
        if (demoMode) {
            say("Leave Demo Mode before changing the pairing.", false)
            return false
        }
        try { pairing.save(next.json().toString()) }
        catch (_: Exception) {
            say("Could not save this pairing securely. Unlock the phone and try again.", false)
            return false
        }
        changeTarget(next)
        say(if (next.hasHelper) "Pairing saved. Checking the connection…" else "Open Manager saved.")
        return true
    }

    fun forget() {
        pairing.forget()
        changeTarget(Pairing())
        say("Pairing removed from this phone.")
    }

    val isSetUp: Boolean get() = demoMode || target.hasHelper
    fun managerBase(): String? = if (demoMode || away || !target.hasManager) null else target.managerUrl

    /** The paired computer can't be reached, so this phone's own Hub stands in until the app closes or the pairing changes. */
    @Volatile var away = false
        set(on) { field = on; changed() }
    /** True when the Hub inside this app answers, because there is no computer to ask. */
    val onPhone: Boolean get() = !demoMode && managerBase() == null && PhoneHub.available(app)
    val hasHub: Boolean get() = managerBase() != null || onPhone
    @Volatile private var hubMachine: Pairing? = null

    /** One request to the Hub inside this app. Never on the main thread. */
    fun askPhone(method: String, path: String, body: JSONObject? = null, revision: String = ""): Pair<Int, String> {
        val machine = target
        if (machine.hasHelper && hubMachine !== machine) {   // so its notes reach the Gym Monster this phone is paired with
            PhoneHub.send(app, "PUT", "/api/v1/helper/config", JSONObject().put("host", machine.helperHost).put("port", machine.helperPort)
                .put("token", machine.helperToken).put("encrypted", true), "")
            hubMachine = machine
        }
        return PhoneHub.send(app, method, path, body, revision)
    }

    /** One JSON request to the Hub in use: the paired computer's, or this phone's own. Never on the main thread. */
    fun askHub(method: String, path: String, body: JSONObject? = null, current: () -> Boolean = { true }): JSONObject {
        val base = managerBase(); val to = target
        if (base != null) return managerCall(method, base + path, body, to.managerToken, to.managerPin, current)
        if (!onPhone) throw java.io.IOException("Connect to Open GM on a Mac or PC first.")
        checkCurrent(current)
        val (code, text) = askPhone(method, path, body)
        checkCurrent(current)
        val answer = runCatching { JSONObject(text) }.getOrNull() ?: throw java.io.IOException("The Hub on this phone did not return data.")
        return if (code in 200..299 || answer.has("error")) answer else answer.put("error", "The Hub on this phone answered $code.")
    }

    @Volatile private var shared: LinkRouter? = null

    /**
     * Signing in on one is enough: whichever of the paired computer and this phone is signed in to Speediance signs in the other.
     * The session is passed over the pinned connection, never a password. True when the computer was signed in. Not on the main thread.
     */
    fun shareSignIn(): Boolean {
        val route = link; val base = managerBase() ?: return false
        if (shared === route || !target.hasManager || !PhoneHub.available(app)) return false
        val theirs = askHub("GET", "/api/v1/account/session") { route === link }
        if (!theirs.has("connected")) return false   // an older Open Manager
        val ours = JSONObject(askPhone("GET", "/api/v1/account/session").second)
        shared = route
        if (theirs.optBoolean("connected") == ours.optBoolean("connected") || base != managerBase()) return false
        if (theirs.optBoolean("connected")) { askPhone("POST", "/api/v1/account/session", theirs); return false }
        return askHub("POST", "/api/v1/account/session", ours) { route === link }.optBoolean("connected")
    }
    /** After someone signs in, the other device is told again. */
    fun signedIn() { shared = null }

    fun stream(path: String): StreamEndpoint? {
        val p = target
        if (demoMode || p.helperHost.isEmpty() || !p.hasHelper) return null
        return link.stream(path)
    }

    // Machine

    private val polling = java.util.concurrent.atomic.AtomicBoolean(false)
    private val stateVersion = AtomicInteger()
    private fun publish(next: JSONObject?) {
        stateVersion.incrementAndGet()
        state = next
    }

    fun poll() {
        if (!isSetUp) return
        if (demoMode) {
            val snapshot = link.state()
            if (snapshot.toString() != state?.toString()) { publish(snapshot); changed() }
            return
        }
        if (polling.getAndSet(true)) return
        val route = link
        val version = stateVersion.get()
        val old = state?.let { signature(it) } + route.active
        poller.execute {
            val response = runCatching { route.state() }
            val result = response.getOrNull()
            main.post {
                polling.set(false)
                if (route !== link) { poll(); return@post }
                if (version != stateVersion.get()) return@post
                val next = result?.takeUnless { it.has("error") || it.optInt("http_status") >= 400 }
                if (result?.optString("error") == "unauthorized" && feedback != "Wrong pairing code for the Gym Monster.")
                    say("Wrong pairing code for the Gym Monster.", false)
                val issue = response.exceptionOrNull()?.message.orEmpty()
                if (next == null && (issue.startsWith("Update Open GM Helper") || issue.startsWith("Pair the Gym Monster")) &&
                    feedback != issue && !activating && !checkResistance) say(issue, false)
                val previouslyUncertain = checkResistance
                if (!activating && canActivate(next)) checkResistance = false
                publish(next)
                if (previouslyUncertain != checkResistance) changed()
                val m = next?.takeUnless { it.isNull("mode") }?.optString("mode")
                if (!demoMode && !opening && m in MODES && m != mode) mode = m!!
                if (old != next?.let { signature(it) } + route.active) changed()
                if (next != null) passOnNotes()
            }
        }
    }

    @Volatile private var passedOn = ""
    @Volatile private var passedAt = 0L

    /**
     * Brings notes, setup and last sets from Open Manager to the machine. A hosted Open Manager cannot reach the machine itself, and
     * one at home may have changed while the machine was off. Wi-Fi only, because Bluetooth is slow and kept for commands.
     */
    private fun passOnNotes() {
        val route = link
        val p = target
        if (route.active != "Wi-Fi" || demoMode || !hasHub) return
        val now = android.os.SystemClock.elapsedRealtime()
        if (passedAt != 0L && now - passedAt < 120_000) return
        passedAt = now
        Thread {
            runCatching {
                val r = askHub("GET", "/api/v1/helper/payload") { route === link && !demoMode }
                val exercises = r.optJSONObject("exercises") ?: return@runCatching
                val text = "${p.helperHost} $r"
                if (text == passedOn) return@runCatching
                r.remove("exercises")
                if (route.sendPersonal("/notes", r).optBoolean("ok") && route.sendPersonal("/exercise-context", JSONObject().put("exercises", exercises)).optBoolean("ok") && route === link) passedOn = text
            }
        }.start()
    }

    private fun signature(o: JSONObject) = JSONObject(o.toString()).apply { remove("timestamp_ms"); remove("observed_at_ms") }.toString()

    fun heard(alternatives: List<String>, samples: FloatArray?, completedAt: Long) {
        val clip = samples?.let { debug.addClip(it) }
        if (alternatives.isEmpty()) { debug.logEvent("no_speech", JSONObject().put("clip", clip)); return }
        // Take the first alternative that is a command; "ad 5 pounds" is often followed by "add 5 pounds".
        val parsed = alternatives.map { parse(it) }
        // "On" and "off" sound alike. When the phone is not sure which was said, off is the safe one.
        val off = parsed.firstOrNull { p -> p.matched && p.actions.map { it.action } == listOf("turn_off") }
        val best = parsed.firstOrNull { it.matched }?.let { p -> if (off != null && p.actions.any { it.action == "turn_on" }) off else p } ?: parsed.first()
        handle(best, samples, clip, completedAt = completedAt)
    }

    fun parse(text: String, spoken: Boolean = true) = parser.parse(text, mode = mode, wakeWordEnabled = spoken && wakeRequired, wakeWord = wakeWord, bandKeyword = bandKeyword,
        customPhrases = customPhrases, ringMode = ringMode, predefinedGuided = predefined, guidedPilates = guidedPilates)

    /** A command the user typed; the phone's owner is present, so Voice Guard does not apply. */
    fun type(text: String) = handle(parse(text, spoken = false), null, null, typed = true)

    private fun handle(r: ParseResult, samples: FloatArray?, clip: String?, typed: Boolean = false, completedAt: Long = SystemClock.elapsedRealtime()) {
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
        send(r.actions, fromMic = !typed, queued = completedAt)
    }

    /** Practice has no machine to follow, so its pretend one is switched here. */
    fun showDemo(screen: String) {
        if (!demoMode) return
        if (screen in MODES) mode = screen
        demo.show(screen)
        say("")
        poll()
    }

    /** Opens Free Lift, Pilates or Rowing on the machine. A guided workout starts from its own list there. */
    fun open(mode: String) {
        if (demoMode) return showDemo(mode)
        this.mode = mode
        val page = state?.optString("page")
        if (!isSetUp || mode == "guided" || (page != "home" && page != "lift")) { changed(); return poll() }
        opening = true  // until the machine has switched, it would only switch the phone back
        changed()
        send("open_mode", mapOf("mode" to mode))
        worker.execute { opening = false; poll() }
    }
    @Volatile private var opening = false

    fun send(action: String, params: Map<String, Any> = emptyMap()) = send(listOf(ParsedAction(action, params)))

    /** Capture exactly the reviewed actions. Do not parse mutable phrases again after confirmation. */
    fun perform(actions: List<ParsedAction>) = send(actions)

    private fun send(actions: List<ParsedAction>, fromMic: Boolean = false, queued: Long = SystemClock.elapsedRealtime()) {
        if (!isSetUp) return say("Connect to a Gym Monster first, or turn on Demo Mode.", false)
        if (actions.isEmpty()) return
        val route = link
        val stop = actions.singleOrNull()?.action in setOf("turn_off", "cancel_command")
        val turnsOn = actions.any { it.action == "turn_on" }
        if (stop) {
            generation.incrementAndGet()
            activating = false
        } else if (turnsOn) {
            if (activating || checkResistance) return say("Check the resistance on your machine first.", false)
            activating = true
            changed()
        }
        val mine = generation.get()
        val source = listeningRequest
        fun valid() = mine == generation.get() && link === route && (!fromMic || stop || source == listeningRequest)
        fun report(text: String, ok: Boolean) {
            main.post {
                if (valid()) { say(text, ok); beep(ok) }
            }
        }
        val task = Runnable {
            val done = ArrayList<String>()
            var preceding: JSONObject? = null
            for ((index, a) in actions.withIndex()) {
                if (!valid()) return@Runnable
                val began = SystemClock.elapsedRealtime()
                if (!stop && began - queued > 5000)
                    return@Runnable report("The command expired. Check the machine and try again.", false)
                if (a.action == "turn_on") {
                    // Get a fresh, independent reading even when the screen is off and the UI isn't polling.
                    val current = runCatching { route.state() }.getOrNull()
                    if (!valid()) return@Runnable
                    activationProblem(current, preceding, SystemClock.elapsedRealtime() - queued)?.let {
                        return@Runnable report(it, false)
                    }
                }
                val reply = try {
                    route.command(a.action, a.params) {
                        valid() && (stop || SystemClock.elapsedRealtime() - queued <= 5000)
                    }
                } catch (e: Exception) {
                    JSONObject().put("ok", false).put("detail", (e.message ?: "No answer.") + " Check the machine.")
                }
                if (!valid()) return@Runnable
                if (a.action == "turn_on" || a.action == "turn_off") {
                    val confirmed = reply.optBoolean("ok") && reply.optBoolean("confirmed")
                    main.post {
                        if (valid()) {
                            checkResistance = !confirmed
                            if (!confirmed) publish(null)
                        }
                    }
                }
                debug.logEvent("helper_command", JSONObject().put("action", a.action).put("ok", reply.optBoolean("ok")).put("reason", reply.optString("reason"))
                    .put("detail", reply.optString("detail")).put("link", route.active ?: JSONObject.NULL).put("latency_ms", SystemClock.elapsedRealtime() - began))
                reply.optJSONObject("state")?.let { next ->
                    main.post { if (valid() && (!checkResistance || next.opt("weight_on") == true)) publish(next) }
                }
                done += describeReply(a.action, reply)
                if (!reply.optBoolean("ok")) return@Runnable report(done.joinToString("\n"), false)
                if (index < actions.lastIndex && !canContinueChain(reply))
                    return@Runnable report(done.joinToString("\n") + "\nCheck the machine before the next command.", false)
                preceding = reply
            }
            report(done.joinToString("\n"), true)
        }
        // Weight off must never sit behind a queued adjustment or voice chain.
        if (stop) Thread(task, "opengm-stop").start()
        else worker.execute {
            try { task.run() } finally {
                if (turnsOn) main.post {
                    if (mine == generation.get() && link === route) { activating = false; changed() }
                }
            }
        }
    }

    // Microphone and background service

    @Volatile private var listeningRequest = 0
    fun startListening() {
        if (!isSetUp) return say("Connect or try Demo Mode before starting the microphone.", false)
        if (engine.isListening) return
        val problem = engine.unavailableReason()
        if (problem != null) return say(problem, false)
        // Warm the authenticated Wi-Fi connection while speech recognition starts.
        if (!demoMode && target.helperHost.isNotEmpty() && link.active != "Bluetooth") poll()
        val request = ++listeningRequest
        try {
            app.startForegroundService(Intent(app, HotMicService::class.java).putExtra("request", request))
        } catch (_: RuntimeException) {
            say("Open the app and allow microphone access before starting.", false)
        }
    }

    fun currentRequest(request: Int) = request > 0 && request == listeningRequest && isSetUp

    fun stopListening() {
        listeningRequest++
        val wasListening = engine.isListening
        engine.stopHotMic()
        if (wasListening) say("Microphone off")
        app.stopService(Intent(app, HotMicService::class.java))
    }

    fun saveVoiceprint(): Boolean = runCatching { voiceprints.save(guard.exportProfiles()) }.isSuccess

    fun clearVoiceprints() {
        voiceprints.forget()
        guard.importProfiles("{}")
        guardOn = false
    }

    fun exportDebug(): File? = debug.stopAndExportZip(JSONObject().put("app_version", app.packageManager.getPackageInfo(app.packageName, 0).versionName).put("model", Build.MODEL).put("android", Build.VERSION.RELEASE).put("microphone", engine.activeMicLabel())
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
