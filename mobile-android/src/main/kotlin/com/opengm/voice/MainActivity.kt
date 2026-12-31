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
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONObject
import java.security.SecureRandom

class MainActivity : UiActivity() {
    private lateinit var remote: Remote
    private lateinit var discovery: HostDiscovery
    private val handler = Handler(Looper.getMainLooper())

    private var activeTab = "remote"
    private var discoveredHosts: List<DiscoveredHost> = emptyList()
    private lateinit var training: TrainingPages
    private lateinit var scroll: ScrollView
    private lateinit var route: LinkRouter
    private var listenWhenAllowed: LinkRouter? = null
    private var micAction: (() -> Unit)? = null
    private var shortcutDialog: AlertDialog? = null
    private var guardDialog: AlertDialog? = null
    @Volatile private var pairingRequest = 0
    private var discoveryList: LinearLayout? = null
    private var pairingPending = false
    private var approval: AlertDialog? = null
    private var debugExporting = false
    private var enrollmentCheck = false

    private lateinit var connPill: TextView
    private lateinit var recBanner: LinearLayout
    private lateinit var pageContainer: LinearLayout
    private lateinit var bottomBar: LinearLayout
    private var pairDialog: AlertDialog? = null

    private val poll = object : Runnable { override fun run() { remote.poll(); handler.postDelayed(this, 1500) } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        remote = Remote.get(this)
        route = remote.link
        activeTab = savedInstanceState?.getString("tab") ?: "remote"
        discovery = HostDiscovery(this, handler) { hosts ->
            discoveredHosts = hosts
            updateDevices()
            training.computersChanged()
        }
        buildShell()
        if (savedInstanceState == null) handleLink(intent)
    }

    override fun onSaveInstanceState(state: Bundle) {
        state.putString("tab", activeTab)
        super.onSaveInstanceState(state)
    }

    override fun onStart() {
        super.onStart()
        remote.onChange = {
            val changed = route !== remote.link
            if (changed) {
                route = remote.link
                micAction = null
                training.reset()
                cancelPairing()
                listenWhenAllowed = null
                shortcutDialog?.dismiss()
                guardDialog?.dismiss()
                lookForComputers()
            }
            updateConnPill()
            recBanner.visibility = if (remote.debug.isRecording) View.VISIBLE else View.GONE
            if (changed || activeTab == "remote") renderCurrentTab()
        }
        lookForComputers()
        remote.engine.registerDeviceCallback()
        handler.post(poll)
        remote.onChange?.invoke()
    }

    override fun onStop() {
        handler.removeCallbacks(poll)
        training.stopBuilderSpeech()
        discovery.stop()
        if (pairingPending) {
            cancelPairing()
            remote.say("Pairing cancelled.")
        }
        shortcutDialog?.dismiss()
        guardDialog?.dismiss()
        if (!remote.engine.isListening) remote.engine.unregisterDeviceCallback()
        remote.onChange = null
        super.onStop()
    }

    override fun onDestroy() {
        training.closeBuilder()
        cancelPairing()
        if (isFinishing && !remote.engine.isListening) remote.audio.stop()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        if (intent?.action == Intent.ACTION_VIEW) training.closeBuilder()
        handleLink(intent)
    }

    /** Never treat an exported intent, even one that looks like a shortcut, as a trusted button press. */
    private fun handleLink(intent: Intent?) {
        if (intent?.action == Intent.ACTION_VIEW_PERMISSION_USAGE) return openPrivacy()
        if (intent?.action != Intent.ACTION_VIEW) return
        val request = runCatching {
            Shortcut.parse(intent.dataString, intent.getStringExtra("command"), intent.getStringExtra("feature"))
        }.getOrNull() ?: return
        shortcutDialog?.dismiss()
        val destination = remote.link
        val actions = when (request) {
            is Shortcut.Actions -> request.list
            is Shortcut.Speech -> remote.parse(request.text, spoken = false).actions
            Shortcut.Listen -> emptyList()
        }
        val listening = request is Shortcut.Listen
        val paired = remote.isSetUp
        val valid = paired && (listening || actions.isNotEmpty())
        val info = when {
            !paired -> "Connect to a Gym Monster or try Demo Mode first."
            !valid -> "This command is unavailable in the selected mode."
            listening -> "Listen for commands with the screen off? Stop at any time in the app or from the notification."
            else -> actions.joinToString("\nThen ") { it.summary() }
        }
        val detail = when {
            !valid -> ""
            remote.demoMode -> "\n\nDemo Mode is active. The machine will stay unchanged."
            else -> "\n\nThis controls real resistance. Keep the machine’s own off control within reach."
        }
        val expires = android.os.SystemClock.elapsedRealtime() + 30_000
        val builder = AlertDialog.Builder(this).setTitle("Review shortcut").setMessage(info + detail)
            .setNegativeButton(if (valid) "Cancel" else "Close", null)
        if (valid) builder.setPositiveButton(if (listening) "Start listening" else "Run command") { _, _ ->
            if (destination !== remote.link || android.os.SystemClock.elapsedRealtime() > expires) {
                remote.say("Shortcut expired. Try again.", false)
            } else if (listening) toggleListening(true) else remote.perform(actions)
        }
        shortcutDialog = builder.show().apply { getButton(AlertDialog.BUTTON_POSITIVE)?.filterTouchesWhenObscured = true }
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
            text = "Open GM Voice"
            textSize = 22f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(textPrimary)
        })
        titleWrap.addView(TextView(this).apply {
            text = "Gym Monster remote"
            textSize = 12f
            setTextColor(textMuted)
        })
        connPill = TextView(this).apply {
            textSize = 12f
            setTypeface(typeface, Typeface.BOLD)
            setPadding(dp(12), dp(7), dp(12), dp(7))
            minHeight = dp(48)
            gravity = Gravity.CENTER
            setOnClickListener { if (remote.demoMode) leaveDemo() else openConnectionSheet() }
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
            addView(chip("Stop", Color.argb(70, 0, 0, 0), Color.WHITE) { toggleFieldDebug() })
        }
        outer.addView(recBanner)

        // Scrollable main content
        pageContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(4), dp(16), dp(16))
        }
        scroll = ScrollView(this).apply {
            isFillViewport = true
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f)
            addView(pageContainer)
        }
        outer.addView(scroll)
        training = TrainingPages(this, remote, pageContainer, scroll, ::openConnectionSheet, { computers().map { c -> c.name to { requestNearbyPair(c) } } }, ::openPrivacy, ::withMic)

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
        val (label, color) = when {
            remote.demoMode -> "Demo · Exit" to amber
            s != null -> "● ${connectionLabel()}" to green
            remote.isSetUp -> "○ Reconnecting" to textMuted
            remote.target.hasManager -> "Manager" to green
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
                minimumHeight = dp(48)
                setPadding(dp(4), dp(6), dp(4), dp(6))
                if (active) background = rounded(Color.argb(32, 34, 197, 94), Color.TRANSPARENT, 12)
                setOnClickListener {
                    activeTab = id
                    renderBottomBar()
                    renderCurrentTab()
                    scroll.scrollTo(0, 0)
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
        training.show(activeTab)
        if (activeTab == "remote") renderRemote()
    }

    // Remote

    private fun JSONObject?.str(k: String) = if (this == null || isNull(k)) null else optString(k).ifEmpty { null }
    private fun JSONObject?.num(k: String): String? = if (this == null || isNull(k)) null else optDouble(k).let { if (it == Math.rint(it)) it.toLong().toString() else "%.1f".format(it) }
    private fun pretty(v: String) = v.replace('_', ' ').replaceFirstChar { it.uppercase() }
    private fun send(action: String, vararg params: Pair<String, Any>) { if (remote.isSetUp) remote.send(action, params.toMap()) else openConnectionSheet() }

    private fun showDemo() {
        cancelPairing()
        pairDialog?.dismiss()
        remote.setDemo(true)
        activeTab = "remote"
        renderBottomBar()
        renderCurrentTab()
        scroll.scrollTo(0, 0)
    }

    private fun leaveDemo() {
        if (!remote.demoMode) return
        fun leave() {
            remote.setDemo(false)
            activeTab = "remote"
            renderBottomBar()
            renderCurrentTab()
            scroll.scrollTo(0, 0)
        }
        if (!remote.target.hasHelper && !remote.target.hasManager) return leave()
        AlertDialog.Builder(this).setTitle("Leave Demo Mode?")
            .setMessage("Listening will stop. Your saved connections will become active again. Keep the machine’s own off control within reach.")
            .setNegativeButton("Stay in demo", null)
            .setPositiveButton("Leave demo") { _, _ -> leave() }.show()
    }

    private fun welcome() {
        pageContainer.addView(card().apply {
            addView(label("Try the remote", 24f, textPrimary, true))
            addView(label("Explore the controls, type a command and review sample workouts. No equipment, account or permissions needed.", 15f, textMuted)
                .apply { setPadding(0, dp(6), 0, dp(16)) })
            addView(fullButton("Try Demo Mode", green, bg) { showDemo() })
        })
        pageContainer.addView(card().apply {
            addView(label("Pair your Gym Monster", 18f, textPrimary, true))
            addView(label("New machine? This phone can set it up. If a computer already did, connect to it here.", 15f, textMuted)
                .apply { setPadding(0, dp(6), 0, dp(14)) })
            if (pairingPending) {
                addView(label(remote.feedback, 14f, amber))
                addView(fullButton("Cancel pairing", surfaceAlt, textPrimary) { cancelPairing(); remote.say("Pairing cancelled.") })
            } else {
                if (remote.feedback.isNotBlank()) addView(label(remote.feedback, 14f, if (remote.feedbackOk) green else amber))
                addView(fullButton("Set up a Gym Monster", blue, Color.WHITE) { openMachineSetup() })
                addView(fullButton("Find my Mac", surfaceAlt, textPrimary) { openConnectionSheet() })
                addView(fullButton("Enter pairing details", surfaceAlt, textPrimary) { openManualEntryDialog() })
                addView(chipRow(chip("Setup guide", surfaceAlt, textPrimary) { setupGuide() },
                    chip("Privacy", surfaceAlt, textPrimary) { openPrivacy() }))
            }
        })
        pageContainer.addView(label("Real commands change resistance. Keep the machine’s off control within reach.", 14f, amber))
        pageContainer.addView(label("Independent app. Unaffiliated with Speediance.", 13f, textMuted).apply { setPadding(0, dp(10), 0, dp(4)) })
    }

    private fun openMachineSetup() { if (remote.demoMode) leaveDemo() else startActivity(Intent(this, MachineSetupActivity::class.java)) }

    private fun setupGuide() {
        runCatching { startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse("https://github.com/tobyglenn/open-gm/blob/main/docs/SETUP_WIFI_PAIRING.md"))) }
            .onFailure { remote.say("Open the setup guide in the Open GM GitHub repository.", false) }
    }

    private fun renderRemote() {
        val s = remote.state
        val on = if (s == null || s.isNull("weight_on")) null else s.optBoolean("weight_on")
        val scene = MachineScene.of(s)
        val progress = WorkoutProgress(s)
        val mode = remote.mode
        // Speediance's own Free Lift page, also when it is set to Pilates or rowing, has no pause, skip or next.
        val liftPage = s.str("page") == "lift"
        val adjustable = s.num("weight_value") != null && s.str("unit") != null
        if (!remote.isSetUp) return welcome()
        if (remote.demoMode) pageContainer.addView(label("Demo Mode · No commands reach your machine.", 13f, amber, true).apply { setPadding(0, dp(4), 0, dp(10)) })
        else if (remote.target.helperHost.isBlank() && !BleTransport.permitted(this)) {
            pageContainer.addView(fullButton("Allow Bluetooth to connect", blue, Color.WHITE) { requestPermissions(BleTransport.PERMISSIONS, 2002) })
        }
        if (!remote.demoMode && remote.connection != "wifi" && BleTransport.permitted(this) && s == null &&
            (remote.target.helperHost.isBlank() || remote.feedback == BleTransport.PAIR)) {
            pageContainer.addView(fullButton("Pair in Android Bluetooth settings", surfaceAlt, textPrimary) { openBluetoothSettings() })
        }
        if (remote.demoMode) pageContainer.addView(fullButton("Practice screen: ${look(scene).first}", surface, blue) {
            val screens = listOf("home" to "Home page", "free_lift" to "Free Lift", "rest" to "Rest", "pilates" to "Pilates", "rowing" to "Rowing", "guided" to "Guided workout")
            AlertDialog.Builder(this).setTitle("Show a practice screen").setItems(screens.map { it.second }.toTypedArray()) { _, i -> remote.showDemo(screens[i].first) }.show()
        })
        val (title, tint) = look(scene)
        pageContainer.addView(card().apply {
            background = rounded(surface, tint, 16)
            addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.CENTER_VERTICAL
                addView(label(title, 17f, tint, true).apply { layoutParams = LinearLayout.LayoutParams(0, -2, 1f); if (Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true })
                if (scene != MachineScene.HOME && scene != MachineScene.OFFLINE) {
                    val (badge, color) = when (on) { true -> "Weight on" to green; false -> "Weight off" to amber; else -> "Weight state not readable" to textMuted }
                    addView(label(badge, 12f, color, true).apply { setPadding(dp(10), dp(4), dp(10), dp(4)); background = pillBox(Color.argb(36, Color.red(color), Color.green(color), Color.blue(color)), color) })
                }
            })
            val canStart = !remote.activating && !remote.checkResistance && canActivate(s)
            fun power() {
                if (canStart && (remote.activating || remote.checkResistance || !canActivate(remote.state))) remote.say("Check the weight on the machine first.", false)
                else send(if (canStart) "turn_on" else "turn_off")
            }
            fun big(value: String, unit: String, extra: String? = null) = addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.BOTTOM
                setPadding(0, dp(8), 0, dp(2))
                addView(label(value, 54f, textPrimary, true))
                addView(label(" $unit", 20f, textMuted).apply { setPadding(0, 0, 0, dp(10)) })
                extra?.let { addView(label("   +$it extra", 14f, blue).apply { setPadding(0, 0, 0, dp(12)) }) }
            })
            fun weight() = big(s.num("weight_value") ?: "--", s.str("unit").orEmpty(), s.num("extra_weight_value")?.takeIf { it != "0" })
            fun exercise() {
                val name = progress.exercise ?: return
                addView(label(name, 18f, textPrimary, true).apply { setPadding(0, dp(8), 0, 0) })
                if (progress.set != null && progress.sets != null) addView(label("Set ${progress.set} of ${progress.sets}", 13f, textMuted))
            }
            fun note() { s.str("active_note")?.let { addView(label("Note: $it", 13f, Color.rgb(253, 224, 71)).apply {
                setPadding(dp(10), dp(8), dp(10), dp(8)); background = rounded(Color.argb(40, 245, 158, 11), Color.argb(90, 245, 158, 11), 10) }) } }
            // In every layout, also when the machine can't be read.
            fun turnOff() = addView(fullButton("Turn off", red, Color.WHITE) { send("turn_off") })
            fun powerRow(less: Pair<String, () -> Unit>?, more: Pair<String, () -> Unit>?) {
                if (less == null || more == null) { addView(fullButton(if (canStart) "Turn on" else "Turn off", if (canStart) green else red, Color.WHITE) { power() }); return }
                addView(LinearLayout(this@MainActivity).apply {
                    setPadding(0, dp(12), 0, 0)
                    addView(bigButton(less.first, surfaceAlt, textPrimary, 1f, less.second).apply { (layoutParams as LinearLayout.LayoutParams).marginEnd = dp(8) })
                    addView(bigButton(if (canStart) "Turn on" else "Turn off", if (canStart) green else red, Color.WHITE, 2f) { power() }.apply { (layoutParams as LinearLayout.LayoutParams).marginEnd = dp(8) })
                    addView(bigButton(more.first, surfaceAlt, textPrimary, 1f, more.second))
                })
            }
            val lighter: Pair<String, () -> Unit> = "−5" to { send("remove_weight", "delta" to 5) }
            val heavier: Pair<String, () -> Unit> = "+5" to { send("add_weight", "delta" to 5) }
            when (scene) {
                MachineScene.OFFLINE -> {
                    addView(label(if (s == null) "This fills in as soon as your Gym Monster answers." else "Turn on screen control in Open GM Helper on the Gym Monster.", 14f, if (s == null) textMuted else amber))
                    turnOff()
                }
                MachineScene.HOME -> {
                    addView(label("What are you doing today?", 21f, textPrimary, true).apply { setPadding(0, dp(8), 0, 0) })
                    addView(label("Pick one here, or start a workout on the Gym Monster. This page follows along.", 14f, textMuted))
                    if (!remote.activating && !remote.checkResistance) PLACES.forEach { (id, name) -> addView(fullButton(name, surfaceAlt, textPrimary) { remote.open(id) }) }
                    addView(fullButton("Turn off weight", if (remote.activating || remote.checkResistance) red else surface, Color.WHITE) { send("turn_off") })
                }
                MachineScene.LIFT -> {
                    exercise(); weight()
                    listOfNotNull(s.str("implement"), s.str("resistance_mode")).takeIf { it.isNotEmpty() }?.let { addView(label(it.joinToString(" · ") { v -> pretty(v) }, 13f, textMuted)) }
                    note(); powerRow(lighter, heavier)
                }
                MachineScene.SET -> {
                    exercise()
                    progress.reps?.let { reps ->
                        big("$reps", progress.target?.let { "of $it reps" } ?: "reps")
                        progress.target?.let { t -> addView(ProgressBar(this@MainActivity, null, android.R.attr.progressBarStyleHorizontal).apply { max = t; this.progress = reps.coerceAtMost(t); progressTintList = android.content.res.ColorStateList.valueOf(green) }) }
                    }
                    if (progress.reps == null) weight() else if (adjustable) addView(label("${s.num("weight_value")} ${s.str("unit")}", 20f, textPrimary, true))
                    note(); turnOff()
                }
                MachineScene.REST -> {
                    if (progress.next != null) addView(label("Up next", 13f, textMuted, true).apply { setPadding(0, dp(8), 0, 0) })
                    addView(label(progress.next ?: "Catch your breath", 21f, textPrimary, true))
                    if (s?.optJSONObject("auto_skip_rest")?.optBoolean("enabled") == true) addView(label("Auto Skip Rest is ending this rest. Be ready for your next set.", 14f, textMuted))
                    addView(fullButton("End rest now", blue, Color.WHITE) { send("end_rest") })
                    turnOff()
                }
                MachineScene.PILATES -> {
                    val bands = s?.optJSONArray("pilates_bands")
                    if (bands == null) addView(label("Check band colors and count on the machine.", 14f, textMuted))
                    else {
                        big("${bands.length()}", if (bands.length() == 1) "band" else "bands")
                        if (bands.length() > 0) addView(label(List(bands.length()) { pretty(bands.getString(it)) }.joinToString(" · "), 14f, tint, true))
                    }
                    powerRow(null, null)
                }
                MachineScene.ROWING -> {
                    big(s.num("rowing_level") ?: "--", "level")
                    powerRow("−1" to { send("remove_levels", "delta" to 1) }, "+1" to { send("add_levels", "delta" to 1) })
                }
                MachineScene.WORKOUT -> {
                    exercise(); if (adjustable) weight(); note()
                    powerRow(lighter.takeIf { adjustable }, heavier.takeIf { adjustable })
                }
                MachineScene.OTHER -> {
                    addView(label("The Gym Monster is asleep or on a screen OpenGM doesn’t know. The right controls appear when you open Speediance’s home page or a workout.", 14f, textMuted))
                    turnOff()
                    addView(fullButton("See the machine’s screen", surfaceAlt, textPrimary) { startActivity(Intent(this@MainActivity, MirrorActivity::class.java)) })
                }
            }
            if (liftPage && on == false && !remote.demoMode) addView(fullButton("Switch the machine to…", surface, blue) {
                val other = PLACES.filter { it.first != mode }
                AlertDialog.Builder(this@MainActivity).setTitle("Switch the machine to").setItems(other.map { it.second }.toTypedArray()) { _, i -> remote.open(other[i].first) }.show()
            })
            if (scene != MachineScene.OFFLINE && s != null && !s.optBoolean("touch_ready", true)) {
                addView(label("Touch control is off. It stops when the Gym Monster restarts and usually comes back by itself within a few minutes. Until then, only turning the weight on or off can work.", 13f, amber))
                if (!remote.demoMode) addView(fullButton("Start touch control", surfaceAlt, textPrimary) { openMachineSetup() })
            }
            if (remote.checkResistance) addView(label("Resistance unconfirmed. Check the machine and use its own off control.", 14f, amber, true))
            if (!remote.demoMode && scene != MachineScene.HOME) addView(label("Keep the machine’s off control within reach.", 13f, amber).apply { setPadding(0, dp(6), 0, dp(4)) })
        })
        details(s, scene, progress, liftPage, adjustable)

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

        pageContainer.addView(chipRow(
            chip("Mirror", surface, textPrimary) { startActivity(Intent(this, MirrorActivity::class.java)) },
            chip(if (remote.audio.isActive) "Audio on" else "Audio to headphones", if (remote.audio.isActive) greenDark else surface, if (remote.audio.isActive) green else textPrimary) { toggleAudio() },
            chip("Overlays", surface, textPrimary) { openOverlays() }))
        pageContainer.addView(chipRow(
            chip("Field Debug", if (remote.debug.isRecording) red else surface, textPrimary) { toggleFieldDebug() },
            chip("Connection", surface, textPrimary) { openConnectionSettings() },
            chip(if (remote.demoMode) "Leave demo" else "Demo Mode", if (remote.demoMode) greenDark else surface, textPrimary) { if (remote.demoMode) leaveDemo() else showDemo() }))
    }

    private val PLACES = listOf("free_lift" to "Free Lift", "pilates" to "Pilates", "rowing" to "Rowing")

    private fun look(scene: MachineScene) = when (scene) {
        MachineScene.OFFLINE -> "Not connected" to textMuted
        MachineScene.HOME -> "Home page" to blue
        MachineScene.LIFT -> "Free Lift" to green
        MachineScene.SET -> "Your set" to amber
        MachineScene.REST -> "Rest" to blue
        MachineScene.PILATES -> "Pilates" to Color.rgb(244, 140, 199)
        MachineScene.ROWING -> "Rowing" to blue
        MachineScene.WORKOUT -> "Guided workout" to green
        MachineScene.OTHER -> "No workout screen" to textMuted
    }

    /** Cards that belong to what the machine is showing, most useful first. */
    private fun details(s: JSONObject?, scene: MachineScene, progress: WorkoutProgress, liftPage: Boolean, adjustable: Boolean) {
        fun b(text: String, action: String, vararg p: Pair<String, Any>, color: Int = surfaceAlt) = Triple(text, color, { send(action, *p) })
        fun pick(text: String, key: String, value: String, action: String, vararg p: Pair<String, Any>) = b(text, action, *p, color = if (s.str(key) == value) greenDark else surfaceAlt)
        fun resistance() = pageContainer.addView(card().apply {
            addView(label("Resistance", 16f, textPrimary, true))
            addView(sectionRow(pick("Barbell", "implement", "barbell", "set_barbell"), pick("Dumbbell", "implement", "dumbbell", "set_dumbbell")))
            addView(sectionRow(*listOf("standard" to "Standard", "chain" to "Chain", "eccentric" to "Eccentric", "constant_speed" to "Constant").map { (v, n) -> pick(n, "resistance_mode", v, "set_mode", "mode" to v) }.toTypedArray()))
            addView(sectionRow(*listOf("zero", "low", "high").map { pick(pretty(it) + " assist", "assistance", it, "set_assistance", "level" to it) }.toTypedArray()))
            if (liftPage) addView(fullButton("Flip the Gym Monster's screen", surfaceAlt, textPrimary) { send("flip_screen") })
        })
        fun totals() {
            val all = listOfNotNull(progress.volume?.let { "Volume" to "%,.0f %s".format(it, s.str("unit").orEmpty()).trim() }, progress.calories?.let { "Calories" to "%,.0f".format(it) }, progress.clock?.let { "Time" to it })
            if (all.isEmpty()) return
            pageContainer.addView(card().apply {
                addView(label("This workout", 16f, textPrimary, true))
                addView(LinearLayout(this@MainActivity).apply {
                    setPadding(0, dp(8), 0, 0)
                    all.forEach { (name, value) -> addView(LinearLayout(this@MainActivity).apply {
                        orientation = LinearLayout.VERTICAL
                        layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
                        addView(label(value, 18f, textPrimary, true)); addView(label(name, 12f, textMuted))
                    }) }
                })
            })
        }
        fun workout() = pageContainer.addView(card().apply {
            addView(label("Workout", 16f, textPrimary, true))
            addView(sectionRow(b("Pause", "pause"), b("Resume", "resume"), b("Skip", "skip_step")))
            addView(sectionRow(b("Previous", "previous_screen"), b("Next", "next_screen"), b("Flip", "flip_screen")))
            if (scene != MachineScene.ROWING) addView(sectionRow(*listOfNotNull(b("+15 s", "more_time_15s"), if (scene == MachineScene.WORKOUT) b("Continue training", "continue_training") else null).toTypedArray()))
        })
        fun skipRest() { s?.optJSONObject("auto_skip_rest")?.let { pageContainer.addView(skipRestCard(it)) } }
        when (scene) {
            MachineScene.OFFLINE, MachineScene.OTHER -> {}
            MachineScene.HOME -> skipRest()
            MachineScene.LIFT -> { resistance(); totals(); skipRest() }
            MachineScene.SET, MachineScene.REST -> { totals(); skipRest() }
            MachineScene.PILATES -> {
                pageContainer.addView(card().apply {
                    addView(label("Add a band", 16f, textPrimary, true))
                    val c = listOf("yellow" to Color.rgb(161, 98, 7), "pink" to Color.rgb(190, 24, 93), "blue" to Color.rgb(29, 78, 216), "orange" to Color.rgb(194, 65, 12), "green" to Color.rgb(21, 128, 61), "purple" to Color.rgb(107, 33, 168))
                    for (half in c.chunked(3)) addView(sectionRow(*half.map { (n, col) -> b("+ " + pretty(n), "add_band", "bands" to listOf(n), color = col) }.toTypedArray()))
                    addView(fullButton("Remove all bands", surfaceAlt, textPrimary) { send("remove_all_bands") })
                })
                if (!liftPage) workout()
            }
            MachineScene.ROWING -> { totals(); if (!liftPage) workout() }
            MachineScene.WORKOUT -> { workout(); totals(); if (adjustable) resistance(); skipRest() }
        }
    }

    /** The Gym Monster does the skipping itself, so this app can be closed afterwards. */
    private fun skipRestCard(rest: JSONObject): LinearLayout = card().apply {
        val on = rest.optBoolean("enabled")
        val current = remote.link
        addView(toggle("Auto Skip Rest", if (on) "Each rest ends about a second after it starts. Be ready for your next set." else "When the rest screen comes up, OpenGM presses End rest and your workout moves on.", on) { want ->
            Thread {
                val r = runCatching { current.request("PUT", "/auto-skip-rest", JSONObject().put("enabled", want)) }.getOrNull()
                runOnUiThread {
                    if (current !== remote.link || isDestroyed) return@runOnUiThread
                    val ok = r?.optBoolean("ok") == true
                    remote.say(if (ok) "Auto Skip Rest is ${if (want) "on" else "off"}." else "Auto Skip Rest could not be changed. Check the connection.", ok)
                    remote.poll()
                    if (!ok) renderCurrentTab()
                }
            }.start()
        })
        val unknown = (rest.optJSONArray("unknown_buttons")?.length() ?: 0) > 0
        if (unknown || rest.optBoolean("stuck")) addView(label(if (unknown) "OpenGM doesn’t know the button on this rest screen. During a rest, open Mirror, choose Teach a control, then End rest, and tap it."
            else "OpenGM pressed End rest twice, but the rest didn’t end. Press it on the Gym Monster.", 13f, amber))
    }

    private fun toggleListening(on: Boolean) {
        if (!on) return remote.stopListening()
        if (!remote.isSetUp) return
        if (Build.VERSION.SDK_INT < 31) return remote.say("On-device voice control needs Android 12 or later. Type commands or use the buttons.", false)
        val need = mutableListOf(Manifest.permission.RECORD_AUDIO).apply {
            if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
        }.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (need.isEmpty()) return startWithPermissions()
        val current = remote.link
        AlertDialog.Builder(this).setTitle("Hands-free listening")
            .setMessage("The microphone stays active while the screen is off. Speech is recognized on this phone. Allow the notification for a visible Stop button. You can also stop listening inside the app.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Continue") { _, _ ->
                if (current === remote.link) {
                    listenWhenAllowed = current
                    requestPermissions(need.toTypedArray(), 2001)
                }
            }.show()
    }

    private fun startWithPermissions() {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            showPermissionHelp("Allow microphone access for hands-free commands.")
            return
        }
        val notifications = getSystemService(android.app.NotificationManager::class.java)
        if (!notifications.areNotificationsEnabled() ||
            notifications.getNotificationChannel("hot_mic")?.importance == android.app.NotificationManager.IMPORTANCE_NONE) {
            showPermissionHelp("Enable voice control notifications so you can stop the microphone while the app is in the background.")
            return
        }
        remote.startListening()
    }

    private fun showPermissionHelp(text: String) {
        AlertDialog.Builder(this).setTitle("Permission needed").setMessage(text)
            .setNegativeButton("Close", null)
            .setPositiveButton("App settings") { _, _ ->
                runCatching { startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.parse("package:$packageName"))) }
            }.show()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        when (code) {
            2001 -> {
                val requested = listenWhenAllowed
                listenWhenAllowed = null
                if (requested === remote.link) startWithPermissions()
            }
            2002 -> {
                if (!BleTransport.permitted(this)) remote.say("Bluetooth is unavailable. Allow nearby devices or use Wi-Fi.", false)
                remote.poll()
            }
            2003 -> training.onHealthPermission()
            2004 -> {
                val action = micAction
                micAction = null
                if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) action?.invoke()
                else showPermissionHelp("Allow microphone access to record or test this microphone.")
            }
        }
    }

    private fun withMic(action: () -> Unit) {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) return action()
        micAction = action
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 2004)
    }

    private fun toggleAudio() {
        if (remote.audio.isActive) { remote.audio.stop(); remote.say("Audio off") }
        else {
            val endpoint = remote.stream("/audio.pcm")
                ?: return remote.say(if (remote.demoMode) "Audio streaming needs a paired Gym Monster." else "Audio streaming needs Wi-Fi.", false)
            val current = remote.link
            remote.audio.start(endpoint) { if (current === remote.link) remote.say(it) }
        }
        renderCurrentTab()
    }

    private fun toggleFieldDebug() {
        if (debugExporting) return
        if (!remote.debug.isRecording) {
            AlertDialog.Builder(this).setTitle("Record a diagnostic session?")
                .setMessage("Field Debug saves commands, transcripts and up to 200 speech clips on this phone. Start listening separately to capture speech. Only record with everyone’s consent. You can discard the session or choose an app to share it with.")
                .setNegativeButton("Cancel", null)
                .setPositiveButton("Start recording") { _, _ ->
                    remote.stopListening()
                    remote.debug.start()
                    remote.say("Recording commands. Start hands-free listening to capture audio.")
                }.show()
        } else {
            AlertDialog.Builder(this).setTitle("Stop recording?")
                .setMessage("Stop listening and choose whether to discard the session or share a ZIP. Exports can be removed under Privacy.")
                .setNegativeButton("Keep recording", null)
                .setNeutralButton("Discard") { _, _ ->
                    remote.stopListening()
                    remote.debug.discard()
                    remote.say("Recording discarded.")
                }
                .setPositiveButton("Stop and share") { _, _ ->
                    remote.stopListening()
                    debugExporting = true
                    remote.say("Preparing recording…")
                    Thread {
                        val zip = runCatching { remote.exportDebug() }.getOrNull()
                        runOnUiThread {
                            debugExporting = false
                            if (zip == null) remote.say("Export failed. Try again or discard the session.", false)
                            else {
                                remote.say("Recording stopped.")
                                if (!isFinishing && !isDestroyed) runCatching { ShareProvider.share(this, zip) }
                                    .onFailure { remote.say("Could not open the share sheet.", false) }
                            }
                        }
                    }.start()
                }.show()
        }
    }

    // Dialogs

    private fun dialog(title: String, opened: (AlertDialog) -> Unit = {}, onClose: () -> Unit = {}, build: LinearLayout.(close: () -> Unit) -> Unit) {
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(12), dp(20), dp(8)) }
        val d = AlertDialog.Builder(this, android.R.style.Theme_Material_Dialog_Alert).setTitle(title).setView(ScrollView(this).apply { addView(body) }).setPositiveButton("Done", null).create()
        body.build { d.dismiss() }
        d.setOnDismissListener { onClose(); remote.onChange?.invoke() }
        opened(d)
        d.show()
    }

    private fun openVoiceSettings(): Unit = dialog("Voice settings") { close ->
        addView(toggle("Wake word", "Only listen to sentences that start with \"${remote.wakeWord}\".", remote.wakeRequired) { remote.wakeRequired = it })
        val wake = makeInput("Wake word", remote.wakeWord)
        addView(wake)
        addView(chipRow(chip("Privacy", surfaceAlt, textPrimary) { openPrivacy() }))
        addView(toggle("Sounds", "A short tone after each command.", remote.beeps) { remote.beeps = it })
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
            if (Remote.MODES.any { m -> remote.parser.parse(a, mode = m).actions.any { it.action in VoiceGuard.ALWAYS_ALLOWED } }) {
                problem.text = "Stop, pause and cancel phrases are reserved for safety."
                return@fullButton
            }
            if (a.isEmpty() || !works) problem.text = if (a.isEmpty()) "Enter the words you want to say." else "\"$b\" is not a command. Write it the way you would say it."
            else { save(); remote.customPhrases = remote.customPhrases + (a to b); close(); openVoiceSettings() }
        })
        addView(fullButton("Save", greenDark, Color.WHITE) { save(); close() })
    }

    private fun openVoiceGuard(): Unit = dialog("Voice Guard", opened = { guardDialog = it }, onClose = {
        if (remote.engine.enrollment != null) remote.stopListening()
        guardDialog = null
    }) { close ->
        val mic = remote.engine.micProfile()
        val enrolled = remote.guard.hasProfile(mic)
        addView(label("Checks your voice before spoken commands. Stop, pause and cancel work for everyone. A recording or similar voice can pass. Keep the machine’s own off control within reach.", 13f, textMuted))
        if (!remote.engine.canCheckSpeaker) { addView(label("Needs Android 13 or later.", 14f, amber)); return@dialog }
        if (enrolled) addView(toggle("Only my voice", "", remote.guardOn) { remote.guardOn = it })
        addView(label(if (enrolled) "Your voice is saved for this microphone." else "Record three sentences with the microphone you train with (${remote.engine.activeMicLabel()}).", 14f).apply { setPadding(0, dp(10), 0, dp(10)) })
        val prompt = label("", 18f, textPrimary, true)
        addView(prompt)
        addView(fullButton(if (enrolled) "Record again" else "Record my voice", blue, Color.WHITE) {
            withMic {
                if (prompt.isAttachedToWindow && !enrollmentCheck && remote.engine.enrollment == null)
                    enroll(prompt, mic) { ok -> if (ok) { remote.guardOn = true; close(); openVoiceGuard() } }
            }
        })
        if (remote.guard.exportProfiles() != "{}") addView(fullButton("Delete voiceprints", surfaceAlt, textPrimary) {
            AlertDialog.Builder(this@MainActivity).setTitle("Delete all saved voiceprints?")
                .setMessage("This turns off Voice Guard for all microphones on this phone.")
                .setNegativeButton("Cancel", null).setPositiveButton("Delete") { _, _ ->
                    remote.clearVoiceprints()
                    close()
                }.show()
        })
    }

    private fun enroll(prompt: TextView, mic: String, done: (Boolean) -> Unit) {
        val engine = remote.engine
        val clips = ArrayList<FloatArray>()
        remote.stopListening()
        val destination = remote.link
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
                    enrollmentCheck = true
                    val previous = remote.guard.exportProfiles()
                    Thread {
                        val candidate = remote.guard.analyze(clips, floor)
                        runOnUiThread {
                            enrollmentCheck = false
                            if (!prompt.isAttachedToWindow || destination !== remote.link || isDestroyed) return@runOnUiThread
                            val matched = candidate != null
                            if (candidate != null) remote.guard.store(mic, candidate)
                            val saved = matched && remote.saveVoiceprint()
                            if (!saved) remote.guard.importProfiles(previous)
                            prompt.text = when {
                                saved -> "Saved."
                                !matched -> "The recordings did not match. Try again somewhere quieter."
                                else -> "Could not save securely. Unlock the phone and try again."
                            }
                            done(saved)
                        }
                    }.start()
                }
            }
        }
        engine.startHotMic()
    }

    private fun openOverlays(): Unit = dialog("Gym Monster overlays") {
        addView(label("Cards shown over Speediance on the Gym Monster itself.", 13f, textMuted))
        val request = remote.link
        val status = label("Loading…", 13f, textMuted)
        addView(status)
        Thread {
            val cfg = runCatching { request.request("GET", "/overlays") }.getOrNull()
            runOnUiThread {
                if (cfg == null) { status.text = "Not connected to the Gym Monster."; return@runOnUiThread }
                status.text = ""
                fun put(o: JSONObject) = Thread { val r = runCatching { request.request("PUT", "/overlays", o) }.getOrNull(); runOnUiThread { status.text = if (r?.optBoolean("ok") == true) "Saved" else "Could not save" } }.start()
                for ((k, t) in listOf("stats_bar" to "Stats bar", "exercise_card" to "Current exercise", "progress_panel" to "Progress trends", "custom_note_banner" to "My exercise notes"))
                    addView(toggle(t, "", cfg.optBoolean(k, true)) { put(JSONObject().put(k, it)) })
                addView(toggle("Exercise card at the bottom", "If it covers something you need.", cfg.optString("exercise_corner").startsWith("bottom")) { put(JSONObject().put("exercise_corner", if (it) "bottom_left" else "top_left")) })
                addView(toggle("Progress at the bottom", "", cfg.optString("progress_corner").startsWith("bottom")) { put(JSONObject().put("progress_corner", if (it) "bottom_right" else "top_right")) })
            }
        }.start()
    }

    private fun openBluetoothSettings() {
        runCatching { startActivity(Intent(android.provider.Settings.ACTION_BLUETOOTH_SETTINGS)) }
            .onFailure { remote.say(BleTransport.PAIR, false) }
    }

    private fun connectionLabel() = when (remote.link.active) {
        "Wi-Fi" -> if (remote.target.helperEncrypted) "Encrypted Wi-Fi" else "Original Wi-Fi"
        else -> remote.link.active ?: "Connecting"
    }

    private fun wifiSelector(encrypted: Boolean, select: (Boolean) -> Unit): LinearLayout {
        val status = label("", 14f, textPrimary, true)
        fun update(on: Boolean) {
            status.text = if (on) "Encrypted Wi-Fi" else "Original Wi-Fi · not encrypted"
            status.setTextColor(if (on) green else amber)
        }
        update(encrypted)
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(status)
            addView(toggle("Encrypted Wi-Fi", "", encrypted) { on -> update(on); select(on) })
            addView(label("Leave this on. If you turn it off, your commands, the pairing code and what the machine sends back, including its screen and sound, travel unencrypted, so use only a Wi-Fi network you trust. Notes and workout details you send stay encrypted. Encryption needs an up-to-date Open GM Helper.", 13f, textMuted)
                .apply { setPadding(0, 0, 0, dp(12)) })
        }
    }

    private fun openConnectionSettings(): Unit = dialog("Connection") { close ->
        if (remote.demoMode) {
            addView(label("Demo Mode is isolated from your Gym Monster and Open Manager. Leave the demo before connecting.", 15f))
            addView(fullButton("Leave demo", surfaceAlt, textPrimary) { close(); leaveDemo() })
            return@dialog
        }
        val old = remote.target
        addView(wifiSelector(old.helperEncrypted) { on ->
            if (remote.target === old && !remote.demoMode) remote.savePairing(old.withEncryption(on))
            close()
        })
        for ((id, title, detail) in listOf(
            Triple("hybrid", "Wi-Fi with Bluetooth backup", "Stays on the working connection if one drops."),
            Triple("bluetooth", "Bluetooth with Wi-Fi backup", "Mirror and audio still need Wi-Fi."),
            Triple("wifi", "Wi-Fi only", ""))) {
            val chosen = remote.connection == id
            addView(fullButton(title, if (chosen) greenDark else surfaceAlt, if (chosen) green else textPrimary) {
                if (id != remote.connection) remote.connection = id
                if (id != "wifi" && !BleTransport.permitted(this@MainActivity)) requestPermissions(BleTransport.PERMISSIONS, 2002)
                close()
            })
            if (detail.isNotEmpty()) addView(label(detail, 13f, textMuted).apply { setPadding(0, 0, 0, dp(8)) })
        }
        addView(label("Now · " + connectionLabel(), 14f).apply { setPadding(0, dp(8), 0, dp(8)) })
        addView(label("For Bluetooth, pair the Gym Monster in Android settings and confirm pairing on the machine. Return here when paired.", 14f, textMuted)
            .apply { setPadding(0, dp(4), 0, dp(8)) })
        addView(fullButton("Open Bluetooth settings", surfaceAlt, textPrimary) { close(); openBluetoothSettings() })
        addView(fullButton("Machine setup and care", surfaceAlt, textPrimary) { close(); openMachineSetup() })
        addView(fullButton("M5 Stick", surfaceAlt, textPrimary) { close(); startActivity(Intent(this@MainActivity, StickSetupActivity::class.java)) })
        addView(fullButton("Find devices", surfaceAlt, textPrimary) { close(); openConnectionSheet() })
        addView(fullButton("Edit pairing", surfaceAlt, textPrimary) { close(); openManualEntryDialog() })
        addView(fullButton("Forget pairing", surfaceAlt, textPrimary) { close(); forgetPairing() })
    }

    private fun forgetPairing() {
        if (remote.demoMode) return
        AlertDialog.Builder(this).setTitle("Forget pairing on this phone?")
            .setMessage("This stops listening and audio, then removes the saved machine and manager addresses, codes and tokens. You can also revoke this phone’s token in Open Manager under Access.")
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Forget pairing") { _, _ ->
                cancelPairing()
                remote.forget()
                scroll.scrollTo(0, 0)
            }.show()
    }

    private fun openConnectionSheet() {
        if (remote.demoMode) return leaveDemo()
        if (pairDialog?.isShowing == true) return
        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(8))
            addView(label("Open the latest Open GM on your Mac or PC on this Wi-Fi. Choose the computer here, then enter this phone’s code there.", 14f, textMuted))
        }
        discoveryList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        body.addView(discoveryList)
        if (remote.target.hasHelper || remote.target.hasManager) {
            body.addView(fullButton("Connection settings", surfaceAlt, textPrimary) { pairDialog?.dismiss(); openConnectionSettings() })
        }
        body.addView(fullButton("Enter pairing details", surfaceAlt, textPrimary) { pairDialog?.dismiss(); openManualEntryDialog() })
        body.addView(fullButton("Setup guide", surfaceAlt, textPrimary) { setupGuide() })
        pairDialog = AlertDialog.Builder(this).setTitle("Connect")
            .setView(ScrollView(this).apply { addView(body) }).setNegativeButton("Close", null).create().apply {
                setOnDismissListener {
                    discoveryList = null
                    pairDialog = null
                    if (!isDestroyed) lookForComputers()
                }
                show()
            }
        updateDevices()
        discovery.start()
    }

    private fun computers() = discoveredHosts.filter { it.kind == "opengm_mac" && AddressPolicy.local(it.address) }

    /** Looks for a Mac or PC while the app is open and has none, or while the Connect list is showing. */
    private fun lookForComputers() {
        if (!remote.demoMode && (pairDialog?.isShowing == true || remote.managerBase() == null)) discovery.start()
        else { discovery.stop(); discoveredHosts = emptyList() }
    }

    private fun updateDevices() {
        val list = discoveryList ?: return
        list.removeAllViews()
        val macs = computers()
        list.addView(label(if (macs.isEmpty()) "Looking for a Mac or PC…" else "On this Wi-Fi", 14f, green, true)
            .apply { setPadding(0, dp(12), 0, dp(12)) })
        for (d in macs) list.addView(fullButton("${d.name} · ${d.address}", green, bg) {
            pairDialog?.dismiss()
            requestNearbyPair(d)
        })
    }

    private fun cancelPairing() {
        pairingRequest++
        pairingPending = false
        approval?.dismiss()
        approval = null
    }

    private fun requestNearbyPair(target: DiscoveredHost) {
        if (remote.demoMode || !trustedAdvertisement("2", target.address, target.managerPort, target.managerPin)) return
        val raw = Base64.encodeToString(ByteArray(32).also { SecureRandom().nextBytes(it) }, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        val hash = SecureTransport.digest(raw.toByteArray(Charsets.US_ASCII))
        val base = "https://${target.address}:${target.managerPort}"
        val nonce = ++pairingRequest
        val current = remote.link
        fun active() = nonce == pairingRequest && current === remote.link && !remote.demoMode && !isDestroyed
        pairingPending = true
        remote.say("Connecting to ${target.name}…")
        val prompt = AlertDialog.Builder(this).setTitle("Connect to ${target.name}")
            .setMessage("Verifying ${target.name}…")
            .setNegativeButton("Cancel") { _, _ -> cancelPairing(); remote.say("Pairing cancelled.") }
            .setOnCancelListener { cancelPairing(); remote.say("Pairing cancelled.") }
            .create()
        approval = prompt
        prompt.window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        prompt.show()
        Thread {
            var result = "The pairing request timed out. Try again."
            var pairing: Pairing? = null
            try {
                val first = managerCall("POST", "$base/api/v1/nearby-pairing", JSONObject().put("action", "begin")
                    .put("name", "Android phone").put("proof", hash), "", target.managerPin, ::active)
                val id = (first.opt("id") as? String).orEmpty()
                if (id.isEmpty() || first.optString("state") != "pending") {
                    result = if (first.optString("state") == "busy") "There are too many pairing requests. Try again shortly."
                        else "Update Open GM on that computer and try again."
                } else {
                    val verify = SecureTransport.approvalCode(target.managerPin, id, hash)
                    runOnUiThread {
                        if (active()) prompt.setMessage("Enter this code in Open GM on ${target.name}.\n\n$verify\n\nOnly enter it on the computer you chose. Do not share it with anyone else.")
                    }
                    for (i in 0 until 60) {
                        Thread.sleep(1500)
                        if (!active()) return@Thread
                        val r = managerCall("POST", "$base/api/v1/nearby-pairing", JSONObject().put("action", "check").put("id", id)
                            .put("proof", raw).put("claim", true), "", target.managerPin, ::active)
                        when (r.optString("state")) {
                            "paired" -> {
                                pairing = Pairing.nearby(r, target.address, target.managerPort, target.managerPin, target.name)
                                break
                            }
                            "denied" -> { result = "${target.name} declined the request."; break }
                            "expired" -> { result = "The request expired. Try again."; break }
                        }
                    }
                }
            } catch (_: Exception) { result = "Could not verify that computer. Check that the latest Open GM is running on it, on this Wi-Fi." }
            runOnUiThread {
                if (!active()) return@runOnUiThread
                pairingPending = false
                approval = null
                prompt.dismiss()
                val next = pairing
                if (next == null) {
                    remote.say(result, false)
                    AlertDialog.Builder(this).setTitle("Pairing stopped").setMessage(result).setPositiveButton("OK", null).show()
                } else if (remote.savePairing(next)) {
                    remote.say("Paired with ${target.name}.")
                    if (next.hasHelper && remote.connection != "wifi" && !BleTransport.permitted(this))
                        requestPermissions(BleTransport.PERMISSIONS, 2002)
                }
            }
        }.start()
    }

    private fun openManualEntryDialog() {
        if (remote.demoMode) return
        cancelPairing()
        val old = remote.target
        val body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(12), dp(20), dp(8)) }
        val sheet = AlertDialog.Builder(this).setTitle("Pairing details").setView(ScrollView(this).apply { addView(body) })
            .setNegativeButton("Cancel", null).create()
        fun field(hint: String, value: String = "", secret: Boolean = false) = makeInput(hint, value).apply {
            if (secret) {
                inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_VARIATION_PASSWORD
                importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            }
            body.addView(this)
        }
        body.addView(label("Gym Monster", 16f, textPrimary, true))
        body.addView(label("Use the address and code from Open GM Helper. Leave the address blank for Bluetooth only.", 13f, textMuted).apply { setPadding(0, dp(4), 0, dp(8)) })
        val ip = field("Local address", old.helperHost)
        val port = field("Port", old.helperPort.toString()).apply { inputType = android.text.InputType.TYPE_CLASS_NUMBER }
        val code = field(if (old.hasHelper) "Pairing code saved" else "Pairing code", secret = true)
        var encrypted = old.helperEncrypted
        body.addView(wifiSelector(encrypted) { encrypted = it })
        body.addView(label("Open Manager", 16f, textPrimary, true))
        body.addView(label("Optional for Dashboard, Coach and Health. Use the HTTPS address and pairing token from Access.", 13f, textMuted)
            .apply { setPadding(0, dp(4), 0, dp(8)) })
        val url = field("https://example.com/opengm", old.managerUrl).apply {
            inputType = android.text.InputType.TYPE_CLASS_TEXT or android.text.InputType.TYPE_TEXT_VARIATION_URI
        }
        val token = field(if (old.hasManager) "API token saved" else "API token from Access", secret = true)
        if (old.hasHelper || old.hasManager) body.addView(label("If an address or port changes, enter its code or token again.", 13f, amber))
        body.addView(label("For Bluetooth, pair the Gym Monster in Android settings first.", 13f, textMuted)
            .apply { setPadding(0, dp(6), 0, dp(8)) })
        val problem = label("", 14f, amber)
        body.addView(problem)
        body.addView(fullButton("Save pairing", green, bg) {
            if (old !== remote.target || remote.demoMode) { sheet.dismiss(); return@fullButton }
            val host = ip.text.toString().trim()
            val hp = port.text.toString().trim().toIntOrNull() ?: 0
            val p = Pairing.manual(old, host, hp, code.text.toString().trim(), url.text.toString().trim(), token.text.toString().trim())
                .withEncryption(encrypted)
            p.problem()?.let { problem.text = it; return@fullButton }
            if (!remote.savePairing(p)) { problem.text = remote.feedback; return@fullButton }
            sheet.dismiss()
            if (p.hasHelper && (remote.connection != "wifi" || p.helperHost.isEmpty())) {
                if (p.helperHost.isEmpty() && remote.connection == "wifi") remote.connection = "bluetooth"
                if (!BleTransport.permitted(this)) requestPermissions(BleTransport.PERMISSIONS, 2002)
            }
        })
        sheet.show()
        sheet.window?.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
    }

    private fun openPrivacy(): Unit = dialog("Privacy") { close ->
        addView(label("Hands-free speech is recognized on this phone. Your assistant may process its own requests under its own policy.", 15f))
        addView(label("Voice Guard stores a voiceprint on this phone. Field Debug saves transcripts and speech clips only if you turn recording on. You choose whether to share the ZIP.", 15f)
            .apply { setPadding(0, dp(10), 0, dp(10)) })
        addView(label(TrainingPages.HEALTH_USE, 15f))
        addView(label("Wi-Fi to the Gym Monster is encrypted unless you turn that off in Connection. With it off, commands, the pairing code and what the machine sends back, including its screen and sound, travel unencrypted. Notes and workout details you send stay encrypted. Manager and health data always use HTTPS. Bluetooth requires pairing. Coach asks before sharing a message and its context with Anthropic. Build by voice asks before sharing your edited request with your chosen provider.", 15f)
            .apply { setPadding(0, dp(10), 0, dp(10)) })
        if (remote.debug.hasExports()) addView(fullButton("Delete diagnostic exports", surfaceAlt, textPrimary) {
            remote.debug.deleteExports(); close(); remote.say("Diagnostic exports deleted.")
        })
        if (!remote.demoMode && (remote.target.hasHelper || remote.target.hasManager)) addView(fullButton("Forget pairing", surfaceAlt, textPrimary) { close(); forgetPairing() })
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

        val testBtn = fullButton("Test microphone for 1.4 seconds", blue, Color.WHITE) {
            withMic {
                if (!dlg.isShowing) return@withMic
                remote.stopListening()
                statusTv.text = "Listening for 1.4 seconds… say a word into your mic."
                remote.engine.measureMicPeak(1400L) { routed, peak ->
                    if (peak < 0f) {
                        statusTv.text = "Microphone test unavailable. Check microphone access."
                    } else {
                        val pct = (peak * 100f).toInt().coerceAtMost(100)
                        val verdict = if (peak > 0.02f) "Audio detected." else "Very quiet. Is the mic connected and unmuted?"
                        statusTv.text = "Input · $routed\nPeak · $pct% — $verdict"
                    }
                }
            }
        }
        body.addView(testBtn)
        dlg.show()
    }

}
