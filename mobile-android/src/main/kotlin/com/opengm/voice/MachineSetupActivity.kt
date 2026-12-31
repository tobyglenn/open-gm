package com.opengm.voice

import android.app.AlertDialog
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import com.opengm.adb.DebugDoor
import org.json.JSONObject
import java.util.concurrent.Executors

/** Sets up a Gym Monster from this phone: opens its settings, pairs, installs the helper, and looks after it later. */
class MachineSetupActivity : UiActivity() {
    private val remote by lazy { Remote.get(this) }
    private val installer by lazy { MachineInstaller(applicationContext) }
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var body: LinearLayout
    private var screens: DebugDoor.Finder? = null      // machines that show a code now
    private var packed: MachineInstaller.Packed? = null
    private var ready = false

    private var step = 1
    private var logoRoute = false
    private var byHand = false
    private var busy = false
    private var note = ""
    private var noteOk = true
    private var machine: MachineInstaller.Machine? = null
    private var typedPort: Int? = null
    private var reading: HelperReading? = null
    private var scan: JSONObject? = null
    private val typed = HashMap<String, String>()

    private val poll = object : Runnable { override fun run() { screens?.again(); look(); main.postDelayed(this, 3000) } }

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        title = "Set up a Gym Monster"
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(12), dp(16), dp(24)) }
        val root = ScrollView(this).apply { setBackgroundColor(bg); isFillViewport = true; addView(body) }
        setContentView(root)
        keepClearOfBars(root)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or WindowManager.LayoutParams.FLAG_SECURE)
        if (remote.demoMode) { note = "Leave Demo Mode first."; noteOk = false }
        if (remote.target.hasHelper && remote.target.helperHost.isNotEmpty()) step = 5
        worker.execute { val v = installer.packedHelper(); main.post { packed = v; ready = true; draw() } }
        draw()
    }

    override fun onStart() {
        super.onStart()
        screens = runCatching { DebugDoor.Finder(this, DebugDoor.PAIR) { main.post { if (step == 2 && !busy) draw() } } }.getOrNull()
        main.post(poll)
    }
    override fun onStop() { screens?.close(); screens = null; main.removeCallbacks(poll); super.onStop() }
    override fun onDestroy() { worker.shutdown(); super.onDestroy() }

    private fun ask(method: String, path: String, data: JSONObject? = null, timeout: Int = 6000) = remote.link.request(method, path, data, timeout)

    /** Reads the helper. It never sends a command that could change resistance. */
    private fun look() {
        if (busy || remote.demoMode || step < 4 || !remote.target.hasHelper) return
        Thread {
            val r = runCatching {
                val health = ask("GET", "/health")
                if (health.optString("status") != "ok") null else HelperReading(health, ask("GET", "/state"))
            }.getOrNull()
            val s = if (r?.screenControl == true) runCatching { ask("GET", "/scan") }.getOrNull()?.takeIf { it.has("state") } else null
            main.post { if (!isDestroyed && !busy) { val before = print(); reading = r; scan = s; if (print() != before) draw() } }
        }.start()
    }
    private fun print() = reading?.let { listOf(it.version, it.screenControl, it.touch, it.bluetooth, it.safeToUpdate, it.selfCare) }.toString() + scan

    private fun say(text: String, ok: Boolean = true) { note = text; noteOk = ok; draw() }

    private fun work(start: String, job: () -> (() -> Unit)) {
        if (busy) return
        if (remote.demoMode) return say("Leave Demo Mode first.", false)
        busy = true
        say(start)
        worker.execute {
            val after: () -> Unit = try { job() } catch (e: Exception) { { say(e.message ?: "Something went wrong. Try again.", false) } }
            main.post { if (!isDestroyed) { busy = false; after(); draw() } }
        }
    }
    private fun progress(text: String) { main.post { if (!isDestroyed && busy) say(text) } }

    // The steps

    private fun pair() {
        val seen = screens?.found.orEmpty()
        val host = if (byHand) typed["host"].orEmpty().trim() else (seen.firstOrNull { it.host == typed["pick"] } ?: seen.firstOrNull())?.host.orEmpty()
        val port = if (byHand) typed["pairPort"].orEmpty().trim().toIntOrNull() else seen.firstOrNull { it.host == host }?.port
        val connect = if (byHand) typed["connectPort"].orEmpty().trim().takeIf { it.isNotEmpty() } else null
        val code = typed["code"].orEmpty().filter { it.isDigit() }
        if (code.length != 6) return say("The code has 6 digits.", false)
        if (host.isEmpty() || port !in 1..65535) return say("The Gym Monster is not showing a code yet. Open “Pair device with pairing code” and leave it open.", false)
        if (connect != null && connect.toIntOrNull() !in 1..65535) return say("Check the connection port.", false)
        typedPort = connect?.toInt()
        val hand = byHand
        work("Pairing…") {
            installer.pair(host, { if (hand) listOf(port!!) else screens?.run { again(); found.filter { it.host == host }.map { it.port } }.orEmpty() }, code)
            progress("Paired. Connecting…")
            val m = installer.find(host, typedPort);
            { machine = m; typed.remove("code"); step = 3; say("Connected to ${m.name}.") }
        }
    }

    private fun connectAgain(host: String) = work("Connecting…") {
        val m = installer.find(host, typedPort);
        { machine = m; step = 3; say("Connected to ${m.name}.") }
    }

    private fun install(m: MachineInstaller.Machine) {
        val old = remote.target
        // Keep the code when it is the same machine, so other phones and computers stay paired.
        val token = if (old.helperHost == m.host && AddressPolicy.secret(old.helperToken)) old.helperToken else MachineInstaller.newCode()
        work("Installing Open GM Helper…") {
            val screen = installer.install(m.host, typedPort ?: m.port, token, ::progress);
            {
                val next = Pairing(m.host, if (old.helperHost == m.host) old.helperPort else 8765, token, old.managerUrl, old.managerToken, m.name.take(80), old.managerPin, old.helperHost == m.host && old.helperEncrypted)
                if (remote.savePairing(next)) { step = 4; say(if (screen) "The helper is installed and this phone is paired." else "Installed. Now turn on screen control on the Gym Monster.", screen) }
                else say("Installed, but this phone could not save the pairing. ${remote.feedback}", false)
            }
        }
    }

    /** The helper opens Wireless debugging for a moment, this phone does one job, and it is closed again. */
    private fun visit(start: String, done: String, job: (String) -> Unit) {
        val host = remote.target.helperHost
        work(start) {
            val opened = ask("POST", "/debugging", JSONObject().put("enabled", true))
            if (!opened.optBoolean("ok")) throw java.io.IOException(opened.optString("detail").ifEmpty { "The Gym Monster did not open a connection." })
            try { job(host) } finally { runCatching { ask("POST", "/debugging", JSONObject().put("enabled", false)) } }
            { say(done) }
        }
    }

    private fun update() {
        if (reading?.safeToUpdate != true) return say("Turn the weight off or go to Speediance's home page first.", false)
        visit("Updating the helper…", "The helper is up to date.") { host ->
            val now = HelperReading(ask("GET", "/health"), ask("GET", "/state"))
            if (!now.safeToUpdate) throw java.io.IOException("Turn the weight off or go to Speediance's home page first.")
            installer.install(host, null, remote.target.helperToken, ::progress)
            for (i in 0 until 25) {
                Thread.sleep(1000)
                if (runCatching { ask("GET", "/health").optLong("build") }.getOrNull() == packed?.build) return@visit
            }
            throw java.io.IOException("The helper was updated but has not answered yet. Open Open GM Helper on the Gym Monster.")
        }
    }

    private fun touch() = work("Starting touch control…") {
        // A helper that is already set up for it does this by itself.
        if (reading?.selfCare == true && runCatching { ask("POST", "/touch/start", JSONObject(), 60_000).optBoolean("ok") }.getOrDefault(false)) { { say("Touch control is on.") } }
        else {
            val opened = ask("POST", "/debugging", JSONObject().put("enabled", true))
            if (!opened.optBoolean("ok")) throw java.io.IOException(opened.optString("detail").ifEmpty { "The Gym Monster did not open a connection." })
            try {
                installer.startTouch(remote.target.helperHost, null)
                if ((1..12).none { Thread.sleep(1000); runCatching { HelperReading(ask("GET", "/health"), JSONObject()).touch }.getOrDefault(false) }) throw java.io.IOException("Touch control did not start.")
            } finally { runCatching { ask("POST", "/debugging", JSONObject().put("enabled", false)) } }
            { say("Touch control is on.") }
        }
    }

    private fun scan(all: Boolean) = AlertDialog.Builder(this).setTitle("Scan Speediance's screens?")
        .setMessage("The Gym Monster opens its own pages for a few minutes and never turns the weight on. Keep your hands off the handles and stay near it. Check its language afterwards.")
        .setNegativeButton("Cancel", null).setPositiveButton("Scan") { _, _ ->
            work("Starting the scan…") {
                val r = ask("POST", "/scan", JSONObject().put("only_current", !all));
                { if (r.optBoolean("ok")) { scan = r; say("Scanning. You can watch it on the Gym Monster.") } else say(r.optString("detail").ifEmpty { "The scan did not start." }, false) }
            }
        }.show()

    // The page

    private fun field(name: String, hint: String, number: Boolean = true, done: () -> Unit = {}): EditText = makeInput(hint, typed[name].orEmpty()).apply {
        contentDescription = hint
        inputType = if (number) InputType.TYPE_CLASS_NUMBER else InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        addTextChangedListener(object : android.text.TextWatcher {
            override fun afterTextChanged(s: android.text.Editable) { typed[name] = s.toString() }
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
        })
        imeOptions = EditorInfo.IME_ACTION_DONE
        setOnEditorActionListener { _, action, _ -> if (action == EditorInfo.IME_ACTION_DONE) done(); false }
        isEnabled = !busy
    }

    private fun LinearLayout.lines(vararg texts: String) = texts.forEachIndexed { i, t ->
        addView(label("${i + 1}.  $t", 15f).apply { setPadding(0, dp(4), 0, dp(6)) })
    }
    private fun LinearLayout.button(text: String, primary: Boolean = false, on: Boolean = true, press: () -> Unit) =
        addView(fullButton(text, if (primary) green else surfaceAlt, textPrimary, press).apply {
            isEnabled = on && !busy; alpha = if (isEnabled) 1f else 0.45f; (layoutParams as LinearLayout.LayoutParams).topMargin = dp(6)
        })

    private fun draw() {
        // Typing must not be interrupted by a machine that appears on the network.
        val typing = currentFocus as? EditText
        val name = typing?.contentDescription
        val cursor = typing?.selectionStart ?: 0
        body.removeAllViews()
        body.addView(label("Set up a Gym Monster", 24f, textPrimary, true))
        body.addView(label("Do this once, standing at the machine. Keep the weight off and the handles free.", 14f, textMuted).apply { setPadding(0, dp(4), 0, dp(12)) })
        if (note.isNotEmpty()) body.addView(card().apply { addView(label((if (busy) "⏳ " else "") + note, 15f, if (noteOk) textPrimary else amber).apply { accessibilityLiveRegion = android.view.View.ACCESSIBILITY_LIVE_REGION_POLITE }) })
        for (n in 1..5) section(n)
        body.addView(card().apply {
            addView(label("M5 Stick", 17f, textPrimary, true))
            addView(label("A small microphone that plugs into the Gym Monster. Set it up or update it with this phone.", 14f, textMuted).apply { setPadding(0, dp(4), 0, dp(4)) })
            button("Set up or update an M5 Stick") { startActivity(android.content.Intent(this@MachineSetupActivity, StickSetupActivity::class.java)) }
        })
        body.addView(fullButton("Close", surfaceAlt, textPrimary) { finish() }.apply { isEnabled = !busy })
        if (name != null) find(body, name)?.apply { requestFocus(); setSelection(cursor.coerceAtMost(text.length)) }
    }
    private fun find(v: android.view.View, name: CharSequence): EditText? = when {
        v is EditText && v.contentDescription == name -> v
        v is android.view.ViewGroup -> (0 until v.childCount).firstNotNullOfOrNull { find(v.getChildAt(it), name) }
        else -> null
    }

    private fun section(n: Int) {
        val titles = listOf("Open the machine's settings", "Pair with its code", "Install the helper", "Finish on the machine", "Look after it")
        val open = n == step
        body.addView(card().apply {
            addView(label((if (n < step && n < 5) "✓  " else "$n.  ") + titles[n - 1], 17f, if (n < step && n < 5) green else if (open) textPrimary else textMuted, true).apply {
                minHeight = dp(40); gravity = android.view.Gravity.CENTER_VERTICAL
                if (!open && (n <= 2 || n == 3 && machine != null || n >= 4 && remote.target.hasHelper)) { isClickable = true; setOnClickListener { if (!busy) { step = n; note = ""; draw() } } }
            })
            if (open) when (n) { 1 -> settings(); 2 -> code(); 3 -> helper(); 4 -> finishing(); 5 -> care() }
        })
    }

    private fun LinearLayout.settings() {
        addView(toggle("Gym Monster 1 with Speediance older than 3.17", "Leave this off for a Gym Monster 2 or 2S.", logoRoute) { logoRoute = it; draw() })
        if (logoRoute) lines("Log out of Speediance, so the login screen shows. Have your password ready.", "Tap the Speediance logo 5 times.", "Tap APP Version 6 times.",
            "Tap Setting. Do not tap Factory Reset.", "Open About phone (or About tablet) and tap Build number 7 times.")
        else lines("Log out of Speediance, so the login screen shows. Have your password ready.", "Plug any USB keyboard into the Gym Monster. Press Windows + N, or Command + N on an Apple keyboard.",
            "Swipe down and tap the gear.", "Open About phone (or About tablet) and tap Build number 7 times.")
        button("Done, next step", true) { step = 2; note = ""; draw() }
    }

    private fun LinearLayout.code() {
        lines("In Settings, open System, then Developer options.", "Turn on USB debugging, if it is there.", "Turn on Wireless debugging. If it asks about your Wi-Fi, tick Always allow, then Allow.",
            "Tap the words “Wireless debugging”, then “Pair device with pairing code”. Leave that box open.")
        val seen = screens?.found.orEmpty().distinctBy { it.host }
        if (!byHand) {
            addView(label(if (seen.isEmpty()) "Looking for a Gym Monster that shows a code. This phone has to be on the same Wi-Fi." else "Found ${seen.joinToString(" and ") { it.host }}. Check that this is the address in the box.", 14f, if (seen.isEmpty()) amber else green)
                .apply { setPadding(0, dp(8), 0, dp(8)) })
            if (seen.size > 1) for (d in seen) button((if ((typed["pick"] ?: seen[0].host) == d.host) "✓ " else "") + d.host) { typed["pick"] = d.host; draw() }
        } else {
            addView(field("host", "Address, such as 192.168.1.20", false))
            addView(field("pairPort", "Port in the code box"))
            addView(field("connectPort", "Port on the page behind it"))
        }
        addView(field("code", "6-digit code") { pair() }.apply { textSize = 22f })
        button("Pair", true) { pair() }
        button(if (byHand) "Find it for me" else "Enter the address by hand") { byHand = !byHand; draw() }
        val known = remote.target.helperHost
        if (known.isNotEmpty()) button("Already paired? Connect") { connectAgain(known) }
    }

    private fun LinearLayout.helper() {
        val m = machine ?: return
        addView(label("${m.name}\n${m.host}", 15f, textPrimary, true).apply { setPadding(0, dp(4), 0, dp(8)) })
        if (ready && packed == null) {
            addView(label("This copy of Open GM came without the helper. Install the helper from Open GM on a Mac or Windows PC.", 14f, amber))
            return
        }
        addView(label((if (m.helper) "Open GM Helper is already there and will be updated. Its data stays. " else "This puts Open GM Helper ${packed?.version.orEmpty()} on the Gym Monster and turns on screen control. ") +
            "It also lets the helper open Wireless debugging for a moment by itself, to bring touch control back after a restart.", 14f, textMuted))
        button(if (m.helper) "Update the helper" else "Install the helper", true, ready) { install(m) }
    }

    private fun LinearLayout.finishing() {
        val r = reading
        fun state(text: String, on: Boolean) = addView(label((if (on) "✓  " else "○  ") + text, 15f, if (on) green else textPrimary).apply { setPadding(0, dp(4), 0, dp(4)) })
        state("The helper answers", r != null)
        state(if (r?.screenControl == true) "Screen control is on" else "In Open GM Helper on the machine, tap 1. Turn on screen control", r?.screenControl == true)
        state(if (r?.bluetooth == true) "Bluetooth is on" else "Tap 2. Allow Bluetooth and audio", r?.bluetooth == true)
        state(if (r?.touch == true) "Touch control is on" else "Touch control is starting", r?.touch == true)
        state(if (r?.selfCare == true) "It can bring touch control back after a restart" else "Preparing it for restarts. This takes up to a minute", r?.selfCare == true)
        addView(label("Then tap 4. Back to Speediance and sign in. The machine may go dark or restart, and can show the Speediance logo for several minutes. Leave it on.", 14f, textMuted).apply { setPadding(0, dp(8), 0, dp(4)) })
        button("I'm back in Speediance", true) { step = 5; note = ""; draw() }
    }

    private fun LinearLayout.care() {
        val r = reading
        if (r == null) {
            addView(label("The helper does not answer. Check that the Gym Monster is on and on this Wi-Fi.", 14f, amber))
            return
        }
        addView(label("Helper ${r.version}" + if (r.olderThan(packed?.build)) ". Version ${packed?.version} is ready to install." else "", 15f))
        if (r.olderThan(packed?.build) && r.canOpen) {
            if (!r.safeToUpdate) addView(label("Turn the weight off or go to Speediance's home page first.", 14f, amber))
            button("Update the helper", true, r.safeToUpdate) { update() }
        }
        else if (r.olderThan(packed?.build)) addView(label("This helper is too old to be updated from here. Start again at step 2.", 14f, amber))
        if (!r.screenControl) addView(label("Turn on screen control in Open GM Helper on the machine.", 14f, amber))
        else if (!r.touch) {
            addView(label("Touch control is off. " + if (r.selfCare) "The helper brings it back by itself within a few minutes." else "It stops when the machine restarts.", 14f, amber).apply { setPadding(0, dp(6), 0, 0) })
            button("Start touch control now", true, r.canOpen || r.selfCare) { touch() }
        } else addView(label(if (r.selfCare) "Touch control is on, and comes back by itself after a restart." else "Touch control is on.", 14f, green).apply { setPadding(0, dp(6), 0, 0) })
        val s = scan ?: return
        if (s.optString("state") == "running") {
            addView(label("Scanning: ${s.optString("step")} (${s.optInt("done")} of ${s.optInt("total")})", 15f).apply { setPadding(0, dp(12), 0, 0) })
            addView(fullButton("Stop the scan", red, Color.WHITE) { Thread { runCatching { ask("DELETE", "/scan") }; look() }.start() })
        } else {
            addView(label(if (s.optBoolean("needs_scan")) "Speediance has changed. Scan its screens, so the controls are found." else "If a control is not found after a Speediance update, scan its screens.", 14f, textMuted).apply { setPadding(0, dp(12), 0, 0) })
            button("Scan my language", s.optBoolean("needs_scan"), r.touch) { scan(false) }
            button("Scan every language", false, r.touch) { scan(true) }
        }
    }
}
