package com.opengm.voice

import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import org.json.JSONObject

/** Installs or updates Open GM on an M5 StickS3 that is plugged into this phone, and tries its microphone. */
class StickSetupActivity : UiActivity() {
    private val stick by lazy { StickSetup.get(this) }
    private val remote by lazy { Remote.get(this) }
    private val main = Handler(Looper.getMainLooper())
    private lateinit var body: LinearLayout
    private var meter: ProgressBar? = null
    private var drawn = ""
    private var onMachine: JSONObject? = null
    private var turn = 0

    private val poll = object : Runnable {
        override fun run() {
            stick.look()
            if (turn++ % 6 == 0) askMachine()
            main.postDelayed(this, 800)
        }
    }

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        title = "M5 Stick"
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(12), dp(16), dp(24)) }
        val root = ScrollView(this).apply { setBackgroundColor(bg); isFillViewport = true; addView(body) }
        setContentView(root)
        keepClearOfBars(root)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        draw()
    }
    override fun onStart() { super.onStart(); turn = 0; stick.changed = { draw() }; main.post(poll) }
    override fun onStop() { main.removeCallbacks(poll); stick.changed = {}; stick.stopListening(); super.onStop() }

    /** What the Gym Monster says about a Stick plugged in there. It only reads. */
    private fun askMachine() {
        if (remote.demoMode || !remote.target.hasHelper) return
        Thread {
            val s = runCatching { remote.link.request("GET", "/state", null, 5000).optJSONObject("sticks3") }.getOrNull()?.takeIf { it.optBoolean("connected") }
            main.post { if (!isDestroyed) { onMachine = s; draw() } }
        }.start()
    }

    private fun LinearLayout.text(t: String, color: Int = textPrimary, size: Float = 15f) = addView(label(t, size, color).apply { setPadding(0, dp(4), 0, dp(6)) })
    private fun LinearLayout.steps(vararg t: String) = t.forEachIndexed { i, s -> text("${i + 1}.  $s") }
    private fun LinearLayout.button(t: String, primary: Boolean = false, press: () -> Unit) =
        addView(fullButton(t, if (primary) green else surfaceAlt, textPrimary, press).apply { (layoutParams as LinearLayout.LayoutParams).topMargin = dp(6) })
    private fun LinearLayout.row(name: String, value: String) = addView(LinearLayout(this@StickSetupActivity).apply {
        setPadding(0, dp(3), 0, dp(3))
        addView(label(name, 15f, textMuted), LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        addView(label(value, 15f, textPrimary, true))
    })

    private fun draw() {
        meter?.takeIf { stick.listening }?.progress = (stick.level * 160).toInt().coerceAtMost(100)
        val s = stick
        val now = listOf(s.place, s.busy, s.listening, s.installing, s.note, s.noteOk, s.percent, s.version, s.battery, s.charging, s.heard, s.back, s.restarting, s.result?.installed, s.newest,
            onMachine?.optString("software"), onMachine?.optJSONObject("battery")?.optInt("percent"), onMachine != null).joinToString("|")
        if (now == drawn) return
        drawn = now; meter = null
        body.removeAllViews()
        body.addView(label("M5 Stick", 24f, textPrimary, true))
        body.addView(label("Set up or update a StickS3 with this phone. The Gym Monster is not involved, and nothing here moves the weight.", 14f, textMuted).apply { setPadding(0, dp(4), 0, dp(12)) })
        if (s.note.isNotEmpty()) body.addView(card().apply {
            addView(label(s.note, 16f, if (s.noteOk) textPrimary else amber).apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE })
            if ((s.busy || s.restarting) && !s.listening) {
                addView(ProgressBar(this@StickSetupActivity, null, android.R.attr.progressBarStyleHorizontal).apply { max = 100; isIndeterminate = s.percent < 0; progress = s.percent.coerceAtLeast(0); setPadding(0, dp(10), 0, dp(2)) })
                if (s.installing) text("Keep the Stick connected and this page open.", textMuted, 14f)
            }
        })
        if (!s.installing && !(s.restarting && s.place != StickSetup.Place.ASK)) body.addView(card().apply { page(s) })
        if (!s.busy && !s.restarting) more(s)
        body.addView(fullButton("Close", surfaceAlt, textPrimary) { finish() })
    }

    private fun LinearLayout.page(s: StickSetup) {
        val done = s.result
        if (!s.hasUsb) { text("This phone can't use USB devices, so set the Stick up from the Mac.", amber); return }
        if (done != null) {
            row("Before", done.previous ?: "Unknown")
            row("Installed", done.installed ?: "Unknown")
            row("Running now", if (s.back) s.version ?: "Reading…" else "Waiting for the Stick…")
            if (!s.back) { if (s.place == StickSetup.Place.ASK) { text("Android asks once more, because the Stick has restarted."); button("Allow USB access", true) { s.allow() } }; return }
        }
        when (s.place) {
            StickSetup.Place.NONE -> if (done == null) {
                addView(label("Plug the Stick into this phone", 17f, textPrimary, true))
                text("Use a USB-C data cable. If it is in the Gym Monster now, unplug it there first. Tap OK when Android asks to use it.")
                text("Nothing happens? Press the side button beside S3 once to turn it on. A cable that only charges does not work.", textMuted, 14f)
            }
            StickSetup.Place.SEVERAL -> text("Unplug the other boards and leave just the StickS3.", amber)
            StickSetup.Place.OTHER -> text("This is not a StickS3 that Open GM knows. If the label says STICK S3, hold its side button until the green light blinks, then release.", amber)
            StickSetup.Place.ASK -> { text("Android needs your OK before Open GM can use the Stick."); button("Allow USB access", true) { s.allow() } }
            StickSetup.Place.FACTORY -> {
                addView(label("A new StickS3", 17f, textPrimary, true))
                steps("Hold the small side button beside the blue S3 label.", "Release it when the green light blinks. The screen may go dark.", "Tap OK if Android asks about USB.")
            }
            StickSetup.Place.DOWNLOAD -> if (done == null) {
                addView(label("Ready to install", 17f, textPrimary, true))
                text("Check that the label says STICK S3. Open GM ${s.newest.orEmpty()} replaces its software. What is on it now is saved on this phone first.")
                if (!s.busy) button("Install Open GM", true) { s.install() }
            }
            StickSetup.Place.OPEN_GM -> running(s)
        }
    }

    private fun LinearLayout.running(s: StickSetup) {
        if (s.result == null) {
            addView(label("Open GM is on this Stick", 17f, textPrimary, true))
            row("Software", s.version ?: if (s.busy) "Reading…" else "Unknown")
        }
        s.battery?.let { row("Battery", "$it%" + if (s.charging) ", charging" else "") }
        if (s.listening) {
            text("Speak from where you stand when you lift. The bar should move.", textPrimary)
            addView(ProgressBar(this@StickSetupActivity, null, android.R.attr.progressBarStyleHorizontal).apply { max = 100; minimumHeight = dp(24); contentDescription = "Microphone level" }.also { meter = it })
            button("Done") { s.stopListening() }
            return
        }
        if (s.busy) return
        val old = s.canUpdate || s.version == null
        if (s.result == null) text(if (old) "Version ${s.newest.orEmpty()} is ready to install." else "This is the newest version.", if (old) amber else green)
        if (old) button("Update the Stick", true) { s.update() }
        button("Try the microphone", !old && !s.heard) { s.listen() }
        if (!old && s.result == null) button("Check its software") { s.update() }
        text("When you are done, plug the Stick into the Gym Monster. Your Mac understands what you say to it, so keep Open GM open there.", textMuted, 14f)
    }

    private fun more(s: StickSetup) {
        val m = onMachine
        if (m != null) body.addView(card().apply {
            addView(label("In the Gym Monster now", 17f, textPrimary, true))
            val has = m.optString("software").takeIf { it.isNotEmpty() && it != "null" }
            row("Software", has ?: "Unknown")
            m.optJSONObject("battery")?.let { row("Battery", "${it.optInt("percent")}%" + if (it.optBoolean("charging")) ", charging" else "") }
            if (StickSoftware.older(has, s.newest)) text("Version ${s.newest} is ready. Move the Stick from the Gym Monster to this phone to install it.", amber)
            else if (has != null && s.newest != null) text("This is the newest version.", green)
        })
        val backup = s.lastBackup ?: return
        body.addView(card().apply {
            addView(label("Saved copy", 17f, textPrimary, true))
            text("The Stick's software from before the last installation is on this phone. It can contain a Wi-Fi password from another app, so keep a copy to yourself.", textMuted, 14f)
            button("Save a copy…") {
                runCatching { @Suppress("DEPRECATION") startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE, backup.name), 1) }
            }
        })
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        val to = data?.data ?: return
        val from = stick.lastBackup ?: return
        if (code != 1 || result != RESULT_OK) return
        Thread {
            val ok = runCatching { contentResolver.openOutputStream(to)!!.use { o -> from.inputStream().use { it.copyTo(o) } } }.isSuccess
            main.post { android.widget.Toast.makeText(applicationContext, if (ok) "Saved." else "The copy could not be saved.", android.widget.Toast.LENGTH_LONG).show() }
        }.start()
    }
}
