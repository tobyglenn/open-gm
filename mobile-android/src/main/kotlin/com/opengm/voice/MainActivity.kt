package com.opengm.voice

import android.Manifest
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom

class MainActivity : UiActivity() {
    private lateinit var remote: Remote
    private lateinit var discovery: HostDiscovery
    private val handler = Handler(Looper.getMainLooper())

    private var activeTab = "remote"
    private var discoveredHosts: List<DiscoveredHost> = emptyList()
    private var dashboardData: JSONObject? = null
    private var healthData: JSONObject? = null
    private var managerError = ""
    private val coachMessages = mutableListOf<Pair<String, String>>()
    private var pairPolling = false
    private var listenWhenAllowed = false

    private lateinit var connPill: TextView
    private lateinit var recBanner: LinearLayout
    private lateinit var pageContainer: LinearLayout
    private lateinit var bottomBar: LinearLayout
    private var pairDialog: AlertDialog? = null

    private val poll = object : Runnable { override fun run() { remote.poll(); handler.postDelayed(this, 1500) } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        remote = Remote.get(this)
        discovery = HostDiscovery(this, handler) { hosts -> discoveredHosts = hosts; updateConnPill(); if (activeTab == "remote" && !remote.isSetUp) renderCurrentTab() }
        buildShell()
        if (savedInstanceState == null) handleLink(intent)
    }

    override fun onStart() {
        super.onStart()
        remote.onChange = { updateConnPill(); recBanner.visibility = if (remote.debug.isRecording) View.VISIBLE else View.GONE; if (activeTab == "remote") renderCurrentTab() }
        discovery.start()
        remote.engine.registerDeviceCallback()
        handler.post(poll)
        remote.onChange?.invoke()
    }

    override fun onStop() {
        handler.removeCallbacks(poll)
        discovery.stop()
        remote.onChange = null
        super.onStop()  // the microphone, link and audio carry on in Remote
    }

    override fun onDestroy() {
        pairPolling = false
        if (isFinishing && !remote.engine.isListening) remote.audio.stop()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent?) { super.onNewIntent(intent); handleLink(intent) }

    /** opengm://action/<name> from home-screen shortcuts, opengm://say?command=... from Google Assistant. */
    private fun handleLink(intent: Intent?) {
        if (intent?.action == Intent.ACTION_VIEW_PERMISSION_USAGE) return openPrivacy()  // Health Connect asks why the app wants health data
        val uri = intent?.data ?: return
        val spoken = uri.getQueryParameter("command") ?: intent.getStringExtra("command")
        when {
            uri.host == "say" && !spoken.isNullOrBlank() -> remote.type(spoken)
            uri.host == "action" -> when (uri.lastPathSegment) {
                "barbell_on", "turn_on" -> remote.send("turn_on")
                "turn_off" -> remote.send("turn_off")
                "add_5" -> remote.send("add_weight", mapOf("delta" to 5))
                "remove_5" -> remote.send("remove_weight", mapOf("delta" to 5))
                "listen" -> toggleListening(true)
            }
        }
        intent.data = null
    }

    private fun buildShell() {
        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bg)
        }

        // Clean single top bar (no double header!)
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(18), dp(14), dp(16), dp(10))
        }
        val titleWrap = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        titleWrap.addView(TextView(this).apply {
            text = "Open GM"
            textSize = 22f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(textPrimary)
        })
        titleWrap.addView(TextView(this).apply {
            text = "Hands-free Speediance remote"
            textSize = 12f
            setTextColor(textMuted)
        })
        connPill = TextView(this).apply {
            textSize = 12f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(12), dp(7), dp(12), dp(7))
            setOnClickListener { openConnectionSheet() }
        }
        topBar.addView(titleWrap)
        topBar.addView(connPill)
        outer.addView(topBar)

        // Optional Field Debug REC pill banner
        recBanner = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
            setPadding(dp(16), dp(8), dp(16), dp(8))
            setBackgroundColor(red)
            addView(TextView(this@MainActivity).apply {
                text = "Recording"
                textSize = 12f
                setTypeface(typeface, Typeface.BOLD)
                setTextColor(Color.WHITE)
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            })
            addView(chip("It missed me", Color.argb(70, 0, 0, 0), Color.WHITE) {
                remote.debug.addMarker()
                remote.say("Marked. Keep going, or stop to send the recording.")
            }.apply { (layoutParams as LinearLayout.LayoutParams).marginEnd = dp(8) })
            addView(chip("Stop and send", Color.argb(70, 0, 0, 0), Color.WHITE) { toggleFieldDebug() })
        }
        outer.addView(recBanner)

        // Scrollable main content
        pageContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(4), dp(16), dp(16))
        }
        val scroll = ScrollView(this).apply {
            isFillViewport = true
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f)
            addView(pageContainer)
        }
        outer.addView(scroll)

        // Fixed bottom navigation bar
        bottomBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setBackgroundColor(Color.rgb(17, 24, 34))
            setPadding(dp(8), dp(8), dp(8), dp(14))
        }
        outer.addView(bottomBar)

        setContentView(outer)
        keepClearOfBars(outer)
        updateConnPill()
        renderBottomBar()
        renderCurrentTab()
    }

    private fun updateConnPill() {
        val s = remote.state
        val found = discoveredHosts.size
        val (label, color) = when {
            remote.demoMode -> "● Demo" to amber
            s != null -> "● ${remote.link.active ?: remote.hostName}" to green
            remote.isSetUp -> "○ Reconnecting" to textMuted
            found > 0 -> "● $found found" to amber
            else -> "○ Connect" to textMuted
        }
        connPill.text = label
        connPill.setTextColor(color)
        connPill.background = pillBox(Color.argb(36, Color.red(color), Color.green(color), Color.blue(color)), color)
    }

    private fun renderBottomBar() {
        bottomBar.removeAllViews()
        val tabs = listOf(
            "remote" to "Remote",
            "dashboard" to "Dashboard",
            "coach" to "Coach",
            "health" to "Health"
        )
        for ((id, label) in tabs) {
            val active = id == activeTab
            val item = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
                setPadding(dp(4), dp(6), dp(4), dp(6))
                if (active) background = rounded(Color.argb(32, 34, 197, 94), Color.TRANSPARENT, 12)
                setOnClickListener {
                    activeTab = id
                    renderBottomBar()
                    renderCurrentTab()
                    if (id == "dashboard") refreshDashboard()
                    if (id == "health") refreshHealth()
                }
            }
            item.addView(TextView(this).apply {
                text = label
                textSize = 13f
                gravity = Gravity.CENTER
                setTypeface(typeface, if (active) Typeface.BOLD else Typeface.NORMAL)
                setTextColor(if (active) green else textMuted)
            })
            val dot = View(this).apply {
                layoutParams = LinearLayout.LayoutParams(dp(18), dp(3)).apply { topMargin = dp(4) }
                setBackgroundColor(if (active) green else Color.TRANSPARENT)
            }
            item.addView(dot)
            bottomBar.addView(item)
        }
    }

    private fun renderCurrentTab() {
        pageContainer.removeAllViews()
        when (activeTab) {
            "remote" -> renderRemote()
            "dashboard" -> renderDashboard()
            "coach" -> renderCoach()
            "health" -> renderHealth()
        }
    }

    // Remote

    private fun JSONObject?.str(k: String) = if (this == null || isNull(k)) null else optString(k).ifEmpty { null }
    private fun JSONObject?.num(k: String): String? = if (this == null || isNull(k)) null else optDouble(k).let { if (it == Math.rint(it)) it.toLong().toString() else "%.1f".format(it) }
    private fun pretty(v: String) = v.replace('_', ' ').replaceFirstChar { it.uppercase() }
    private fun send(action: String, vararg params: Pair<String, Any>) { if (remote.isSetUp) remote.send(action, params.toMap()) else openConnectionSheet() }

    /** Shown until the phone is paired, for people who got the app from Google Play. */
    private fun pairingSteps(): LinearLayout = card().apply {
        val macs = discoveredHosts.filter { it.kind == "opengm_mac" }
        fun step(n: Int, text: String) = addView(label("$n.  $text", 15f).apply { setPadding(0, dp(6), 0, dp(6)) })
        addView(label("Pair this phone", 18f, textPrimary, true))
        step(1, "On your Mac, open OpenGM. Keep the Mac and this phone on the same Wi-Fi.")
        step(2, if (macs.isEmpty()) "Your Mac's name will appear here. Tap it. (Looking…)" else "Tap your Mac:")
        for (m in macs) addView(fullButton(m.name, green, Color.WHITE) { requestNearbyPair(m) })
        step(3, "On the Mac, press Allow next to this phone's name.")
        if (remote.feedback.isNotEmpty()) addView(label(remote.feedback, 13f, if (remote.feedbackOk) green else amber))
        addView(fullButton("No Mac? Enter the details by hand", surfaceAlt, textPrimary) { openManualEntryDialog() })
    }

    private fun renderRemote() {
        val s = remote.state
        val on = if (s == null || s.isNull("weight_on")) null else s.optBoolean("weight_on")
        val home = s.str("page") == "home"
        val mode = remote.mode
        val lifting = mode == "free_lift" || mode == "guided"
        if (!remote.isSetUp) pageContainer.addView(pairingSteps())
        pageContainer.addView(card().apply {
            val (badge, color) = when { s == null -> "Offline" to textMuted; on == true -> "Weight on" to green; on == false -> "Weight off" to amber; home -> "On the home page" to textMuted; else -> "Weight state not readable" to textMuted }
            addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.CENTER_VERTICAL
                addView(label(badge, 12f, color, true).apply { setPadding(dp(10), dp(4), dp(10), dp(4)); background = pillBox(Color.argb(36, Color.red(color), Color.green(color), Color.blue(color)), color) })
                addView(label("  " + listOfNotNull(s.str("implement"), s.str("resistance_mode")).takeIf { mode != "pilates" }.orEmpty().joinToString(" · ") { pretty(it) }, 13f, textMuted))
            })
            if (mode != "pilates" || s?.optJSONArray("pilates_bands") != null) addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.BOTTOM
                setPadding(0, dp(10), 0, dp(2))
                addView(label((when (mode) { "rowing" -> s.num("rowing_level"); "pilates" -> s?.optJSONArray("pilates_bands")?.length()?.toString(); else -> s.num("weight_value") }) ?: "--", 54f, textPrimary, true))
                addView(label(if (mode == "rowing") " level" else if (mode == "pilates") " bands" else " ${s.str("unit") ?: ""}", 20f, textMuted).apply { setPadding(0, 0, 0, dp(10)) })
                s.num("extra_weight_value")?.takeIf { it != "0" }?.let { addView(label("   +$it extra", 14f, blue).apply { setPadding(0, 0, 0, dp(12)) }) }
            })
            s.str("exercise_name")?.let { addView(label(it, 15f, textPrimary, true)) }
            s?.optJSONArray("pilates_bands")?.takeIf { it.length() > 0 }?.let { a -> addView(label("Bands: " + List(a.length()) { a.getString(it) }.joinToString(" · "), 13f, Color.rgb(253, 224, 71))) }
            s.str("active_note")?.let { addView(label("Note: $it", 13f, Color.rgb(253, 224, 71)).apply {
                setPadding(dp(10), dp(8), dp(10), dp(8)); background = rounded(Color.argb(40, 245, 158, 11), Color.argb(90, 245, 158, 11), 10) }) }
            if (s != null && !s.optBoolean("controller_ready", true)) addView(label("Turn on screen control in Open GM Helper on the Gym Monster.", 13f, amber))
            if (home) addView(fullButton("Open " + when (mode) { "pilates" -> "Pilates"; "rowing" -> "Rowing"; else -> "Free Lift" }, green, Color.WHITE) { remote.open(if (mode == "guided") "free_lift" else mode) })
            else if (lifting) addView(LinearLayout(this@MainActivity).apply {
                setPadding(0, dp(12), 0, 0)
                addView(bigButton("−5", surfaceAlt, textPrimary, 1f) { send("remove_weight", "delta" to 5) }.apply { (layoutParams as LinearLayout.LayoutParams).marginEnd = dp(8) })
                addView(bigButton(if (on == true) "Turn off" else "Turn on", if (on == true) red else green, Color.WHITE, 2f) { send(if (on == true) "turn_off" else "turn_on") }.apply { (layoutParams as LinearLayout.LayoutParams).marginEnd = dp(8) })
                addView(bigButton("+5", surfaceAlt, textPrimary, 1f) { send("add_weight", "delta" to 5) })
            }) else addView(fullButton(if (on == true) "Turn off" else "Turn on", if (on == true) red else green, Color.WHITE) { send(if (on == true) "turn_off" else "turn_on") })
        })

        val listening = remote.engine.isListening
        pageContainer.addView(card().apply {
            addView(fullButton(if (listening) "Listening. Tap to stop" else "Start hands-free listening", if (listening) red else blue, Color.WHITE) { toggleListening(!listening) })
            if (remote.lastHeard.isNotEmpty()) addView(label("Heard: ${remote.lastHeard}", 12f, textMuted))
            if (remote.feedback.isNotEmpty()) addView(label(remote.feedback, 13f, if (remote.feedbackOk) green else amber).apply { setPadding(0, dp(4), 0, 0) })
            addView(chipRow(
                chip("Voice settings", surfaceAlt, textPrimary) { openVoiceSettings() },
                chip(if (remote.guardOn) "Voice Guard on" else "Voice Guard", if (remote.guardOn) greenDark else surfaceAlt, if (remote.guardOn) green else textMuted) { openVoiceGuard() },
                chip("Type", surfaceAlt, textPrimary) { openTypeCommandDialog() }))
            addView(chipRow(chip("What can I say?", surfaceAlt, textPrimary) { openHelp() }, chip("Mic: ${remote.engine.activeMicLabel()}", surfaceAlt, textMuted) { openMicPickerDialog() }))
        })

        pageContainer.addView(card().apply {
            val modes = listOf("free_lift" to "Free Lift", "guided" to "Guided", "pilates" to "Pilates", "rowing" to "Rowing")
            addView(LinearLayout(this@MainActivity).apply {
                setPadding(0, 0, 0, dp(12))
                modes.forEachIndexed { i, (id, name) ->
                    val active = mode == id
                    addView(label(name, 12f, if (active) Color.WHITE else textMuted, active).apply {
                        gravity = Gravity.CENTER
                        setPadding(dp(6), dp(14), dp(6), dp(14))
                        background = rounded(if (active) greenDark else surfaceAlt, if (active) green else Color.TRANSPARENT, 10)
                        layoutParams = LinearLayout.LayoutParams(0, -2, 1f).apply { if (i < modes.lastIndex) marginEnd = dp(6) }
                        setOnClickListener { remote.open(id) }
                    })
                }
            })
            fun b(text: String, action: String, vararg p: Pair<String, Any>, color: Int = surfaceAlt) = Triple(text, color, { send(action, *p) })
            fun pick(text: String, key: String, value: String, action: String, vararg p: Pair<String, Any>) = b(text, action, *p, color = if (s.str(key) == value) greenDark else surfaceAlt)
            when (mode) {
                "pilates" -> {
                    val c = listOf("yellow" to Color.rgb(161, 98, 7), "pink" to Color.rgb(190, 24, 93), "blue" to Color.rgb(29, 78, 216), "orange" to Color.rgb(194, 65, 12), "green" to Color.rgb(21, 128, 61), "purple" to Color.rgb(107, 33, 168))
                    for (half in c.chunked(3)) addView(sectionRow(*half.map { (n, col) -> b("+ " + pretty(n), "add_band", "bands" to listOf(n), color = col) }.toTypedArray()))
                    addView(fullButton("Remove all bands", surfaceAlt, textPrimary) { send("remove_all_bands") })
                }
                "rowing" -> addView(sectionRow(b("Level −1", "remove_levels", "delta" to 1), b("Level +1", "add_levels", "delta" to 1)))
                else -> {
                    addView(sectionRow(pick("Barbell", "implement", "barbell", "set_barbell"), pick("Dumbbell", "implement", "dumbbell", "set_dumbbell")))
                    addView(sectionRow(*listOf("standard" to "Standard", "chain" to "Chain", "eccentric" to "Eccentric", "constant_speed" to "Constant").map { (v, n) -> pick(n, "resistance_mode", v, "set_mode", "mode" to v) }.toTypedArray()))
                    addView(sectionRow(*listOf("zero", "low", "high").map { pick(pretty(it) + " assist", "assistance", it, "set_assistance", "level" to it) }.toTypedArray()))
                }
            }
            // Speediance's Free Lift and home pages have no pause, skip or next, so those buttons only show for workouts.
            if (mode != "guided" && s.str("page") in setOf("lift", "home")) { addView(fullButton("Flip the Gym Monster's screen", surfaceAlt, textPrimary) { send("flip_screen") }); return@apply }
            addView(sectionRow(b("Pause", "pause"), b("Resume", "resume"), b("Skip", "skip_step")))
            addView(sectionRow(b("Previous", "previous_screen"), b("Next", "next_screen"), b("Flip", "flip_screen")))
            if (mode == "guided" || mode == "pilates") addView(sectionRow(*listOfNotNull(b("+15 s", "more_time_15s"), if (mode == "guided") b("Continue training", "continue_training") else null).toTypedArray()))
        })

        pageContainer.addView(chipRow(
            chip("Mirror", surface, textPrimary) { startActivity(Intent(this, MirrorActivity::class.java)) },
            chip(if (remote.audio.isActive) "Audio on" else "Audio to headphones", if (remote.audio.isActive) greenDark else surface, if (remote.audio.isActive) green else textPrimary) { toggleAudio() },
            chip("Overlays", surface, textPrimary) { openOverlays() }))
        pageContainer.addView(chipRow(
            chip("Field Debug", if (remote.debug.isRecording) red else surface, textPrimary) { toggleFieldDebug() },
            chip("Connection", surface, textPrimary) { openConnectionSettings() },
            chip(if (remote.demoMode) "Leave demo" else "Demo Mode", if (remote.demoMode) greenDark else surface, textPrimary) { remote.demoMode = !remote.demoMode; remote.poll() }))
    }

    private fun toggleListening(on: Boolean) {
        if (!on) return remote.stopListening()
        val need = mutableListOf(Manifest.permission.RECORD_AUDIO).apply { if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS) }
            .filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (Manifest.permission.RECORD_AUDIO in need) { listenWhenAllowed = true; requestPermissions(need.toTypedArray(), 2001) } else remote.startListening()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (code == 2001 && listenWhenAllowed) { listenWhenAllowed = false; remote.startListening() }
        if (code == 2002) remote.savePairing()
        if (code == 2003) syncHealth()
    }

    private fun toggleAudio() {
        if (remote.audio.isActive) { remote.audio.stop(); remote.say("Audio off") }
        else remote.audio.start({ remote.streamUrl("/audio.pcm") }) { remote.say(it) }
        renderCurrentTab()
    }

    private fun toggleFieldDebug() {
        if (!remote.debug.isRecording) { remote.debug.start(); remote.say("Recording. Say your commands, and tap \"It missed me\" after one that fails.") }
        else {
            val zip = remote.exportDebug()
            remote.say("Recording stopped")
            zip?.let { ShareProvider.share(this, it) }
        }
    }

    // Dialogs

    private fun dialog(title: String, build: LinearLayout.(close: () -> Unit) -> Unit) {
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(12), dp(20), dp(8)) }
        val d = AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert).setTitle(title).setView(ScrollView(this).apply { addView(body) }).setPositiveButton("Done", null).create()
        body.build { d.dismiss() }
        d.setOnDismissListener { remote.onChange?.invoke() }
        d.show()
    }

    private fun openVoiceSettings(): Unit = dialog("Voice settings") { close ->
        addView(toggle("Wake word", "Only listen to sentences that start with \"${remote.wakeWord}\".", remote.wakeRequired) { remote.wakeRequired = it })
        val wake = makeInput("Wake word", remote.wakeWord)
        addView(wake)
        addView(chipRow(chip("Privacy", surfaceAlt, textPrimary) { openPrivacy() }))
        addView(toggle("Sounds", "A short tone after each command.", remote.beeps) { remote.beeps = it })
        addView(toggle("Follow the machine", "Switch between Free Lift, Guided, Pilates and Rowing with the Gym Monster.", remote.followMachine) { remote.followMachine = it })
        addView(toggle("Ring Mode", "Allows \"turn left\" and \"turn right\".", remote.ringMode) { remote.ringMode = it })
        addView(toggle("Predefined workout", "Allows \"continue training\" in Guided.", remote.predefined) { remote.predefined = it })
        addView(toggle("Guided Pilates", "Allows \"15 more seconds\" in Pilates.", remote.guidedPilates) { remote.guidedPilates = it })
        val band = makeInput("Word for a Pilates band", remote.bandKeyword)
        addView(label("Word you use for a Pilates band", 12f, textMuted)); addView(band)
        addView(label("Your own phrases", 15f, textPrimary, true).apply { setPadding(0, dp(12), 0, dp(4)) })
        for ((phrase, target) in remote.customPhrases) addView(LinearLayout(this@MainActivity).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(label("\"$phrase\" → $target", 13f).apply { layoutParams = LinearLayout.LayoutParams(0, -2, 1f) })
            addView(chip("Remove", surfaceAlt, textPrimary) { remote.customPhrases = remote.customPhrases - phrase; close(); openVoiceSettings() })
        })
        val say = makeInput("When I say…  (heavy day)", "")
        val does = makeInput("do…  (set weight to 100 pounds)", "")
        addView(say); addView(does)
        val save = {
            remote.wakeWord = wake.text.toString().trim().lowercase().ifEmpty { "fred" }
            remote.bandKeyword = band.text.toString().trim().lowercase().ifEmpty { "band" }
        }
        val problem = label("", 12f, amber)
        addView(problem)
        addView(fullButton("Add phrase", blue, Color.WHITE) {
            val a = say.text.toString().trim().lowercase()
            val b = does.text.toString().trim().lowercase()
            val works = Remote.MODES.any { m -> remote.parser.parse(b, mode = m, ringMode = true).matched }
            if (a.isEmpty() || !works) problem.text = if (a.isEmpty()) "Enter the words you want to say." else "\"$b\" is not a command. Write it the way you would say it."
            else { save(); remote.customPhrases = remote.customPhrases + (a to b); close(); openVoiceSettings() }
        })
        addView(fullButton("Save", greenDark, Color.WHITE) { save(); close() })
    }

    private fun openVoiceGuard(): Unit = dialog("Voice Guard") { close ->
        val mic = remote.engine.micProfile()
        val enrolled = remote.guard.hasProfile(mic)
        addView(label("Checks that it is you before any command runs, except stop, pause and cancel, which work for everyone. It keeps other people nearby from changing your weight. It is not a lock: a recording or a similar voice can get through.", 13f, textMuted))
        if (!remote.engine.canCheckSpeaker) { addView(label("Needs Android 13 or later.", 14f, amber)); return@dialog }
        if (enrolled) addView(toggle("Only my voice", "", remote.guardOn) { remote.guardOn = it })
        addView(label(if (enrolled) "Your voice is saved for this microphone." else "Record three sentences with the microphone you train with (${remote.engine.activeMicLabel()}).", 14f).apply { setPadding(0, dp(10), 0, dp(10)) })
        val prompt = label("", 18f, textPrimary, true)
        addView(prompt)
        addView(fullButton(if (enrolled) "Record again" else "Record my voice", blue, Color.WHITE) {
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) { requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 0); return@fullButton }
            enroll(prompt, mic) { ok -> if (ok) { remote.guardOn = true; close(); openVoiceGuard() } }
        })
        if (enrolled) addView(fullButton("Delete my voiceprint", surfaceAlt, textPrimary) { remote.guard.removeProfile(mic); remote.saveVoiceprint(); remote.guardOn = false; close() })
    }

    private fun enroll(prompt: TextView, mic: String, done: (Boolean) -> Unit) {
        val engine = remote.engine
        val clips = ArrayList<FloatArray>()
        val wasOn = engine.isListening
        if (wasOn) engine.stopHotMic()
        fun ask() { prompt.text = "Say (${clips.size + 1} of ${VoiceGuard.PHRASES.size}):\n${VoiceGuard.PHRASES[clips.size]}" }
        ask()
        engine.enrollment = { u ->
            if (u.size < 16000 * 2) prompt.text = "That was too short. Read the whole sentence:\n${VoiceGuard.PHRASES[clips.size]}"
            else {
                clips += u
                if (clips.size < VoiceGuard.PHRASES.size) ask() else {
                    val floor = engine.noiseFloor
                    engine.enrollment = null
                    engine.stopHotMic()
                    prompt.text = "Checking…"
                    Thread {
                        val ok = remote.guard.enroll(mic, clips, floor)
                        if (ok) remote.saveVoiceprint()
                        runOnUiThread { prompt.text = if (ok) "Saved." else "The recordings did not match each other. Try again somewhere quieter."; done(ok); if (wasOn) remote.startListening() }
                    }.start()
                }
            }
        }
        engine.startHotMic()
    }

    private fun openOverlays(): Unit = dialog("Gym Monster overlays") {
        addView(label("Cards shown over Speediance on the Gym Monster itself.", 13f, textMuted))
        val status = label("Loading…", 13f, textMuted)
        addView(status)
        Thread {
            val cfg = runCatching { remote.link.request("GET", "/overlays") }.getOrNull()
            runOnUiThread {
                if (cfg == null) { status.text = "Not connected to the Gym Monster."; return@runOnUiThread }
                status.text = ""
                fun put(o: JSONObject) = Thread { val r = runCatching { remote.link.request("PUT", "/overlays", o) }.getOrNull(); runOnUiThread { status.text = if (r?.optBoolean("ok") == true) "Saved" else "Could not save" } }.start()
                for ((k, t) in listOf("stats_bar" to "Stats bar", "exercise_card" to "Current exercise", "progress_panel" to "Progress trends", "custom_note_banner" to "My exercise notes"))
                    addView(toggle(t, "", cfg.optBoolean(k, true)) { put(JSONObject().put(k, it)) })
                addView(toggle("Exercise card at the bottom", "If it covers something you need.", cfg.optString("exercise_corner").startsWith("bottom")) { put(JSONObject().put("exercise_corner", if (it) "bottom_left" else "top_left")) })
                addView(toggle("Progress at the bottom", "", cfg.optString("progress_corner").startsWith("bottom")) { put(JSONObject().put("progress_corner", if (it) "bottom_right" else "top_right")) })
            }
        }.start()
    }

    private fun openConnectionSettings(): Unit = dialog("Connection") { close ->
        for ((id, title, detail) in listOf(
            Triple("hybrid", "Wi-Fi with Bluetooth backup", "Uses whichever answers, and switches if one drops."),
            Triple("bluetooth", "Bluetooth with Wi-Fi backup", "For a gym with no shared Wi-Fi. Mirror and audio still need Wi-Fi."),
            Triple("wifi", "Wi-Fi only", ""))) {
            val chosen = remote.connection == id
            addView(fullButton(title, if (chosen) greenDark else surfaceAlt, if (chosen) green else textPrimary) {
                remote.connection = id
                if (id != "wifi" && !BleTransport.permitted(this@MainActivity)) requestPermissions(BleTransport.PERMISSIONS, 2002)
                close(); openConnectionSettings()
            })
            if (detail.isNotEmpty()) addView(label(detail, 12f, textMuted).apply { setPadding(0, 0, 0, dp(8)) })
        }
        addView(label("Now: " + (remote.link.active ?: "not connected"), 14f).apply { setPadding(0, dp(8), 0, dp(8)) })
        addView(fullButton("Find devices", surfaceAlt, textPrimary) { close(); openConnectionSheet() })
        addView(fullButton("Enter by hand", surfaceAlt, textPrimary) { close(); openManualEntryDialog() })
    }

    private fun openConnectionSheet() {
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(14), dp(20), dp(10))
        }
        body.addView(TextView(this).apply {
            text = "Discovered on Wi-Fi"
            textSize = 13f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(textMuted)
            setPadding(0, 0, 0, dp(8))
        })

        if (discoveredHosts.isEmpty()) {
            body.addView(TextView(this).apply {
                text = "Nothing found yet. Open OpenGM on your Mac on the same Wi-Fi, or enter the address and pairing code shown by Open GM Helper on the Gym Monster."
                textSize = 13f; setTextColor(textMuted); setPadding(0, 0, 0, dp(10))
            })
        } else {
            for (d in discoveredHosts) {
                val badge = when (d.kind) {
                    "opengm_mac" -> "Mac Host · Auto-Pair"
                    "gm_adb_connect" -> "Gym Monster (ADB)"
                    else -> "Gym Monster (Pairing)"
                }
                body.addView(LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(dp(12), dp(10), dp(12), dp(10))
                    background = rounded(surfaceAlt, green, 12)
                    layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                        bottomMargin = dp(8)
                    }
                    setOnClickListener {
                        pairDialog?.dismiss()
                        if (d.kind == "opengm_mac") {
                            requestNearbyPair(d)
                        } else {
                            remote.helperHost = d.address
                            remote.helperPort = 8765
                            remote.hostName = d.name
                            openManualEntryDialog()
                        }
                    }
                    addView(TextView(this@MainActivity).apply { text = d.name; textSize = 15f; setTypeface(typeface, Typeface.BOLD); setTextColor(textPrimary) })
                    addView(TextView(this@MainActivity).apply { text = "$badge · ${d.address}"; textSize = 12f; setTextColor(green) })
                })
            }
        }

        body.addView(TextView(this).apply {
            text = "GM1 v3.16 (31600): Logo 5× → APP Version 6× → Setting → USB debugging ON → Wireless debugging ON.\nGM1 v3.17+ and GM2/2S: USB keyboard WIN+N → Settings → Build number 7× → Wireless debugging ON."
            textSize = 11f; setTextColor(textMuted); setPadding(0, dp(8), 0, dp(4))
        })

        val dialog = AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert)
            .setTitle("Connect")
            .setView(body)
            .setNeutralButton("Enter by hand") { _, _ -> openManualEntryDialog() }
            .setNegativeButton("Close", null)
            .create()
        pairDialog = dialog
        dialog.show()
    }

    private fun requestNearbyPair(target: DiscoveredHost) {
        val raw = Base64.encodeToString(ByteArray(32).also { SecureRandom().nextBytes(it) }, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        val hash = MessageDigest.getInstance("SHA-256").digest(raw.toByteArray(Charsets.US_ASCII)).joinToString("") { "%02x".format(it) }
        val base = "http://${target.address}:${target.managerPort}"
        remote.say("Press Allow on ${target.name}…")
        pairPolling = true
        Thread {
            val end: String = try {
                val id = managerCall("POST", "$base/api/v1/nearby-pairing", JSONObject().put("action", "begin").put("name", "${Build.MANUFACTURER} ${Build.MODEL}".trim()).put("proof", hash), "").optString("id")
                if (id.isEmpty()) "Open Manager is not running on ${target.name}."
                else {
                    var result = "Nobody pressed Allow in time."
                    for (i in 0 until 60) {
                        if (!pairPolling) return@Thread
                        Thread.sleep(1500)
                        val r = managerCall("POST", "$base/api/v1/nearby-pairing", JSONObject().put("action", "check").put("id", id).put("proof", raw).put("claim", true), "")
                        when (r.optString("state")) {
                            "paired" -> {
                                remote.host = target.address
                                remote.managerPort = target.managerPort
                                remote.managerUrl = ""
                                remote.managerToken = r.optString("manager_token")
                                remote.helperHost = r.optString("helper_host").ifEmpty { target.address }
                                remote.helperPort = r.optInt("helper_port", 8765)
                                remote.helperToken = r.optString("helper_token")
                                remote.hostName = target.name
                                remote.savePairing()
                                result = "Paired with ${target.name}."
                                break
                            }
                            "denied" -> { result = "${target.name} said no."; break }
                            "expired" -> { result = "The request ran out. Try again."; break }
                        }
                    }
                    result
                }
            } catch (e: Exception) { "Could not pair: ${e.message}" }
            pairPolling = false
            remote.say(end)
        }.start()
    }

    private fun openManualEntryDialog(): Unit = dialog("Enter by hand") { close ->
        addView(label("Gym Monster (shown in Open GM Helper on the machine)", 12f, textMuted))
        val ip = makeInput("Address, or empty for Bluetooth only", remote.helperHost); addView(ip)
        val port = makeInput("Port", remote.helperPort.toString()); addView(port)
        val code = makeInput("Pairing code", remote.helperToken); addView(code)
        addView(label("Open Manager (optional: dashboard, coach, health)", 12f, textMuted))
        val url = makeInput("https://example.com/opengm or http://192.168.1.10:5001", remote.managerBase().orEmpty()); addView(url)
        val token = makeInput("API token", remote.managerToken); addView(token)
        addView(fullButton("Save", green, Color.WHITE) {
            remote.helperHost = ip.text.toString().trim()
            remote.helperPort = port.text.toString().trim().toIntOrNull() ?: 8765
            remote.helperToken = code.text.toString().trim()
            remote.managerUrl = url.text.toString().trim().trimEnd('/')
            remote.managerToken = token.text.toString().trim()
            remote.hostName = remote.helperHost.ifEmpty { "Gym Monster" }
            remote.savePairing()
            if (remote.connection != "wifi" && !BleTransport.permitted(this@MainActivity)) requestPermissions(BleTransport.PERMISSIONS, 2002)
            close()
        })
    }

    private val healthUse = "Reads workouts, sleep, steps, distance, active calories, heart and body measurements from the last 30 days, and sends them to your Open Manager. Nothing goes to the makers of this app."

    private fun openPrivacy(): Unit = dialog("Privacy") {
        addView(label("Speech is recognized on this phone. Your voice is not sent anywhere.", 15f))
        addView(label("Health Connect: $healthUse", 15f).apply { setPadding(0, dp(10), 0, dp(10)) })
        addView(fullButton("Read the privacy policy", surfaceAlt, textPrimary) {
            runCatching { startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://github.com/tobyglenn/open-gm/blob/main/docs/PRIVACY.md"))) }
        })
    }

    private fun openHelp(): Unit = dialog("What can I say?") {
        addView(label((if (remote.wakeRequired) "Start with \"${remote.wakeWord.replaceFirstChar { it.uppercase() }}\". " else "") + "These are examples for ${pretty(remote.mode)}. Other everyday ways of saying the same thing work too.", 13f, textMuted))
        for ((title, say) in remote.parser.help(remote.mode)) {
            addView(label(title, 14f, textPrimary, true).apply { setPadding(0, dp(12), 0, dp(2)) })
            addView(label(say.joinToString("\n") { "\u201C$it\u201D" }, 14f, textPrimary))
        }
    }

    private fun openTypeCommandDialog(): Unit = dialog("Type a command") { close ->
        val input = makeInput("change 5 to 10 pounds and then turn on", "")
        addView(input)
        addView(fullButton("Run", green, Color.WHITE) { remote.type(input.text.toString()); close() })
    }

    private fun openMicPickerDialog() {
        val options = remote.engine.listInputOptions()
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(12), dp(18), dp(8))
        }
        val statusTv = TextView(this).apply {
            text = "Supports Hollyland Lark M2/M2S, DJI Mic Mini/Mic 2, BOYA mini, AirPods & built-in mics.\nActive: ${remote.engine.activeMicLabel()}"
            textSize = 12f
            setTextColor(textMuted)
            setPadding(0, 0, 0, dp(10))
        }
        body.addView(statusTv)

        val dlg = AlertDialog.Builder(this)
            .setTitle("Microphone Input")
            .setView(ScrollView(this).apply { addView(body) })
            .setNegativeButton("Close", null)
            .create()

        for (opt in options) {
            val selected = remote.engine.preferredMicId == opt.id
            body.addView(fullButton(
                if (selected) "✓ ${opt.label}" else opt.label,
                if (selected) greenDark else surfaceAlt,
                if (selected) green else textPrimary
            ) {
                remote.engine.selectPreferredMic(opt.id)
                dlg.dismiss()
                if (activeTab == "remote") renderCurrentTab()
            })
        }

        val testBtn = fullButton("Test Mic (Speak for 1.4s)", blue, Color.WHITE) {
            val wasHot = remote.engine.isListening
            if (wasHot) remote.stopListening()
            statusTv.text = "Listening for 1.4s… say a word into your mic."
            remote.engine.measureMicPeak(1400L) { routed, peak ->
                if (peak < 0f) {
                    statusTv.text = "Mic test unavailable (check Microphone permission)."
                } else {
                    val pct = (peak * 100f).toInt().coerceAtMost(100)
                    val verdict = if (peak > 0.02f) "Audio detected!" else "Very quiet — check RX plug / TX mute."
                    statusTv.text = "Routed: $routed\nPeak level: $pct% — $verdict"
                }
                if (wasHot) remote.startListening()
            }
        }
        body.addView(testBtn)
        dlg.show()
    }

    // Dashboard

    private fun renderDashboard() {
        val d = dashboardData
        if (d == null) {
            pageContainer.addView(card().apply {
                addView(label(managerError.ifEmpty { if (remote.managerBase() == null) "Pair with Open Manager to see your training." else "Loading…" }, 14f, textMuted).apply { setPadding(0, 0, 0, dp(10)) })
                addView(fullButton(if (remote.managerBase() == null) "Connect" else "Refresh", green, Color.WHITE) { if (remote.managerBase() == null) openConnectionSheet() else refreshDashboard() })
            })
            return
        }
        val today = d.optJSONObject("today") ?: JSONObject()
        val stats = d.optJSONObject("stats") ?: JSONObject()
        pageContainer.addView(statPair("Today's volume", "${today.optDouble("volume", 0.0).toInt()}", "Today's sessions", "${today.optInt("sessions", 0)}"))
        pageContainer.addView(statPair("Streak", "${stats.optInt("streak_days", 0)} d", "Volume this week", "${stats.optDouble("volume_this_week", 0.0).toInt()}"))
        pageContainer.addView(fullButton("Refresh", surfaceAlt, textPrimary) { refreshDashboard() })
    }

    private fun statPair(l1: String, v1: String, l2: String, v2: String): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        listOf(l1 to v1, l2 to v2).forEachIndexed { i, (label, value) ->
            addView(card().apply {
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                    bottomMargin = dp(10)
                    if (i == 0) marginEnd = dp(8)
                }
                addView(TextView(this@MainActivity).apply { text = label; textSize = 12f; setTextColor(textMuted) })
                addView(TextView(this@MainActivity).apply { text = value; textSize = 28f; setTypeface(typeface, Typeface.BOLD); setTextColor(textPrimary) })
            })
        }
    }

    // Coach

    private fun renderCoach() {
        val logCard = card().apply {
            if (coachMessages.isEmpty()) {
                addView(TextView(this@MainActivity).apply {
                    text = "Tell Coach about your week: days you can train, what hurts, how you slept, or a session you skipped."
                    textSize = 14f; setTextColor(textMuted)
                })
            } else {
                for ((role, text) in coachMessages) {
                    val isUser = role == "user"
                    addView(TextView(this@MainActivity).apply {
                        this.text = text
                        textSize = 14f
                        setTextColor(Color.WHITE)
                        setPadding(dp(12), dp(10), dp(12), dp(10))
                        background = rounded(if (isUser) greenDark else surfaceAlt, Color.TRANSPARENT, 14)
                        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                            bottomMargin = dp(8)
                            if (isUser) marginStart = dp(40) else marginEnd = dp(40)
                        }
                    })
                }
            }
        }
        pageContainer.addView(logCard)

        val composer = card().apply {
            val input = makeInput("Ask Coach…", "")
            addView(input)
            addView(fullButton("Send Message", green, Color.WHITE) {
                val msg = input.text.toString().trim()
                if (msg.isEmpty()) return@fullButton
                coachMessages.add("user" to msg)
                renderCurrentTab()
                fetchManager("POST", "/api/v1/coach/chat", JSONObject().put("message", msg)) { raw ->
                    val reply = raw.optJSONObject("reply")?.optString("reply") ?: raw.optString("error", "Coach did not answer.")
                    coachMessages.add("coach" to reply)
                    if (activeTab == "coach") renderCurrentTab()
                }
            })
        }
        pageContainer.addView(composer)
    }

    // Health

    private fun renderHealth() {
        val ready = healthData?.optJSONObject("readiness")
        pageContainer.addView(card().apply {
            addView(label("Readiness", 12f, textMuted))
            addView(label(ready?.takeUnless { it.isNull("score") }?.let { "${it.optInt("score")} · ${it.optString("label")}" } ?: "Not enough data yet", 26f, textPrimary, true))
            ready?.optJSONArray("reasons")?.let { a -> for (i in 0 until a.length()) addView(label(a.getString(i), 13f, textMuted)) }
        })
        val metrics = healthData?.optJSONObject("metrics") ?: JSONObject()
        for (k in metrics.keys()) {
            val item = metrics.optJSONObject(k) ?: continue
            pageContainer.addView(card().apply {
                orientation = LinearLayout.HORIZONTAL
                addView(label(mapOf("hrv" to "Heart rate variability", "resting_hr" to "Resting heart rate", "sleep_hours" to "Sleep")[k] ?: pretty(k), 15f).apply { layoutParams = LinearLayout.LayoutParams(0, -2, 1f) })
                addView(label("${item.num("value")} ${item.optString("unit")}".trim(), 16f, green, true))
            })
        }
        if (managerError.isNotEmpty()) pageContainer.addView(label(managerError, 13f, amber))
        pageContainer.addView(label(healthUse, 13f, textMuted))
        pageContainer.addView(chipRow(chip("Privacy", surfaceAlt, textPrimary) { openPrivacy() }))
        pageContainer.addView(fullButton("Sync from Health Connect", blue, Color.WHITE) {
            val no = HealthSync.unavailableReason()
            if (no != null) { managerError = no; renderCurrentTab() } else if (HealthSync.anyGranted(this)) syncHealth() else requestPermissions(HealthSync.PERMISSIONS, 2003)
        })
    }

    private fun syncHealth() {
        if (!HealthSync.anyGranted(this)) { managerError = "Allow at least one kind of health data to sync."; return renderCurrentTab() }
        managerError = "Reading Health Connect…"
        renderCurrentTab()
        Thread {
            val data = runCatching { HealthSync.collect(this) }
            runOnUiThread {
                data.onFailure { managerError = "Health Connect: ${it.message}"; renderCurrentTab() }
                data.onSuccess { d ->
                    fetchManager("POST", "/api/v1/health/import", d) { r ->
                        managerError = if (r.has("imported_metrics")) "Synced ${r.optInt("imported_metrics")} measurements and ${r.optInt("imported_activities")} activities." else r.optString("error", "Sync failed.")
                        refreshHealth()
                    }
                }
            }
        }.start()
    }

    // Open Manager

    private fun refreshDashboard() = fetchManager("GET", "/api/v1/dashboard", null) { r ->
        if (r.has("error")) managerError = r.optString("error") else { dashboardData = r; managerError = "" }
        if (activeTab == "dashboard") renderCurrentTab()
    }

    private fun refreshHealth() = fetchManager("GET", "/api/v1/health/summary", null) { r ->
        if (r.has("error")) managerError = r.optString("error") else healthData = r
        if (activeTab == "health") renderCurrentTab()
    }

    private fun fetchManager(method: String, path: String, body: JSONObject?, done: (JSONObject) -> Unit) {
        val base = remote.managerBase() ?: return done(JSONObject().put("error", "Pair with Open Manager first."))
        Thread {
            val r = try { managerCall(method, base + path, body, remote.managerToken) } catch (e: Exception) { JSONObject().put("error", "Open Manager did not answer: ${e.message}") }
            runOnUiThread { if (!isDestroyed) done(r) }
        }.start()
    }
}
