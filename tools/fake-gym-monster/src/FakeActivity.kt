package com.speediance.fake

import android.app.Activity
import android.content.pm.ActivityInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Bundle
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.PI
import kotlin.math.sin

/** A stand-in for the Speediance screen, used to test Open GM Helper on an emulator. It moves no weight. */
class FakeActivity : Activity() {
    private var weight = 25
    private var extra = 5
    private var level = 3
    private var on = false
    private var mode = "Standard"
    private var implement = "Barbell"
    private var assist = "Zero"
    private var status = "Ready"
    private val bands = ArrayList<String>()
    private var screen = "free_lift"
    private var pressed = 0
    private var left = 60
    private val clock = android.os.Handler(android.os.Looper.getMainLooper())
    private val second = object : Runnable { override fun run() { if (screen.startsWith("rest")) { left--; draw() }; clock.postDelayed(this, 1000) } }

    override fun onCreate(b: Bundle?) { super.onCreate(b); screen = intent.getStringExtra("screen") ?: screen; draw(); tone(); clock.postDelayed(second, 1000) }
    override fun onDestroy() { clock.removeCallbacks(second); super.onDestroy() }
    override fun onNewIntent(i: android.content.Intent) { super.onNewIntent(i); screen = i.getStringExtra("screen") ?: screen; pressed = 0; left = 60; draw() }

    private fun row(vararg v: android.view.View) = LinearLayout(this).apply { gravity = Gravity.CENTER; v.forEach { addView(it) } }
    private fun text(t: String, size: Float = 20f) = TextView(this).apply { text = t; textSize = size; setPadding(24, 8, 24, 8) }
    private fun key(t: String, desc: String? = null, selected: Boolean = false, act: () -> Unit) = Button(this).apply {
        text = t; isAllCaps = false; contentDescription = desc; isSelected = selected; setOnClickListener { act(); draw() }
    }

    private fun draw() {
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER; setBackgroundColor(0xff202830.toInt()) }
        when (screen) {
            // "rest" goes on to the next set; "rest_stuck" ignores its button; "rest_other" has a name nobody knows yet.
            "rest", "rest_stuck", "rest_other" -> {
                col.addView(text("Rest", 28f))
                col.addView(text("0:%02d".format(left), 56f))
                col.addView(row(key("+15s") { left += 15 }, key(if (screen == "rest_other") "Fertig" else "End Rest") { pressed++; if (screen != "rest_stuck") { status = "Set started"; screen = "guided" } }))
                col.addView(text("Presses $pressed"))
            }
            "rowing" -> {
                col.addView(text("Rowing", 28f))
                col.addView(row(key("-") { if (level > 1) level-- }, text("$level", 48f), key("+") { if (level < 20) level++ }))
            }
            "pilates" -> {
                col.addView(text("Pilates", 28f))
                col.addView(text(if (bands.isEmpty()) "No bands" else bands.joinToString(" + ")))
                val colours = listOf("yellow", "pink", "blue", "orange", "green", "purple")
                col.addView(row(*colours.map { c -> key("+", "Add $c") { bands += c } }.toTypedArray()))
                col.addView(row(*colours.map { c -> key("-", "Remove $c") { bands -= c } }.toTypedArray()))
                col.addView(key("Remove all") { bands.clear() })
            }
            else -> {
                col.addView(text(if (screen == "guided") "Up next: Row" else "Free Lift"))
                col.addView(text("Barbell Bench Press", 28f))
                col.addView(row(key("-") { if (weight > 5) weight -= 5 }, text("$weight", 56f), text("lbs"), key("+") { if (weight < 220) weight += 5 }))
                if (mode != "Standard") col.addView(row(key("-", "Decrease extra weight") { extra-- }, text("$extra", 30f), key("+", "Increase extra weight") { extra++ }))
                col.addView(row(*listOf("Standard", "Chain", "Eccentric", "Constant Speed").map { m -> key(m, null, m == mode) { mode = m } }.toTypedArray()))
                col.addView(row(*listOf("Barbell", "Dumbbell").map { m -> key(m, null, m == implement) { implement = m } }.toTypedArray(),
                    *listOf("Zero", "Low", "High").map { m -> key(m, null, m == assist) { assist = m } }.toTypedArray()))
                col.addView(row(key("Pause") { status = "Paused" }, key("Resume") { status = "Running" }, key("Skip") { status = "Skipped" },
                    key("+15s") { status = "Rest extended" }, key("Continue Training") { status = "Continued" }))
            }
        }
        col.addView(row(key(if (on) "Turn Off" else "Turn On") { on = !on }, key("Flip Screen") {
            requestedOrientation = if (requestedOrientation == ActivityInfo.SCREEN_ORIENTATION_PORTRAIT) ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }, key("Next") { status = "Next screen" }, key("Previous") { status = "Previous screen" }))
        col.addView(text(status))
        setContentView(col)
    }

    /** A quiet 440 Hz tone, so audio passthrough has something to carry. */
    private fun tone() = Thread {
        val rate = 44100
        val fmt = AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build()
        val track = AudioTrack.Builder().setAudioFormat(fmt).setBufferSizeInBytes(rate)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build()).build()
        track.play()
        val buf = ShortArray(rate / 10) { (4000 * sin(2 * PI * 440 * it / rate)).toInt().toShort() }
        while (!isDestroyed) track.write(buf, 0, buf.size)
        track.release()
    }.start()
}
