package com.opengm.voice

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.IOException
import java.io.InputStream
import java.net.URL

/** Shows the Gym Monster screen; a tap here is a tap there. Teach mode uses a tap to learn where a control is. */
class MirrorActivity : Activity() {
    private lateinit var remote: Remote
    private lateinit var picture: Picture
    private lateinit var status: TextView
    @Volatile private var generation = 0
    private lateinit var route: LinkRouter
    private val running get() = !isDestroyed && route === remote.link
    private var shownAt = 0L
    private var teach: Pair<String, Boolean>? = null

    private inner class Picture(c: Activity) : View(c) {
        var frame: Bitmap? = null
        val area = RectF()
        private val paint = Paint(Paint.FILTER_BITMAP_FLAG)

        override fun onDraw(canvas: Canvas) {
            val b = frame ?: return
            val s = minOf(width / b.width.toFloat(), height / b.height.toFloat())
            val w = b.width * s
            val h = b.height * s
            area.set((width - w) / 2, (height - h) / 2, (width + w) / 2, (height + h) / 2)
            canvas.drawBitmap(b, null, area, paint)
        }

        override fun onTouchEvent(e: MotionEvent): Boolean {
            if (e.action == MotionEvent.ACTION_UP && frame != null && area.contains(e.x, e.y)) {
                performClick()
                touched(((e.x - area.left) / area.width()).toDouble(), ((e.y - area.top) / area.height()).toDouble())
            }
            return true
        }
        override fun performClick(): Boolean { super.performClick(); return true }
    }

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        remote = Remote.get(this)
        route = remote.link
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        picture = Picture(this).apply { contentDescription = "Gym Monster screen" }
        status = TextView(this).apply { setTextColor(Color.WHITE); textSize = 14f; setPadding(32, 24, 32, 24); setBackgroundColor(0xaa000000.toInt()); text = "Connecting…" }
        val teachButton = TextView(this).apply { text = "Teach a control"; setTextColor(Color.WHITE); textSize = 14f; setPadding(32, 24, 32, 24); setBackgroundColor(0xaa14532d.toInt()); setOnClickListener { chooseTeach() } }
        setContentView(FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            keepClearOfBars(this)
            addView(picture, FrameLayout.LayoutParams(-1, -1))
            addView(status, FrameLayout.LayoutParams(-2, -2, android.view.Gravity.TOP or android.view.Gravity.START))
            addView(teachButton, FrameLayout.LayoutParams(-2, -2, android.view.Gravity.BOTTOM or android.view.Gravity.END))
        })
    }

    override fun onStart() {
        super.onStart()
        if (!running) return finish()
        val id = ++generation
        Thread({ loop(id) }, "opengm-mirror").start()
    }

    override fun onStop() {
        generation++
        picture.frame = null
        teach = null
        super.onStop()
    }

    private fun note(text: String) = runOnUiThread { status.text = text; status.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE }

    private fun loop(id: Int) {
        while (id == generation && running) {
            if (remote.demoMode) {
                show(demoPicture(), id)
                if (teach == null) note("Demo · Tap −, + or the weight button")
                Thread.sleep(300)
                continue
            }
            try {
                val endpoint = remote.stream("/mirror.mjpeg") ?: throw IOException("Mirroring needs Wi-Fi to the Gym Monster.")
                stream(endpoint, id)
            } catch (e: Exception) {
                if (running && id == generation) note(e.message ?: "Mirror stopped")
            }
            runOnUiThread {
                if (id == generation) { picture.frame = null; picture.invalidate() }
            }
            if (running && id == generation) Thread.sleep(1500)
        }
        if (id == generation) runOnUiThread { finish() }
    }

    private fun show(b: Bitmap, id: Int) = runOnUiThread {
        if (running && generation == id) {
            shownAt = android.os.SystemClock.elapsedRealtime()
            picture.frame = b
            picture.invalidate()
        }
    }

    private fun stream(endpoint: StreamEndpoint, id: Int) {
        val conn = endpoint.open { running && generation == id }
        try {
            if (conn.responseCode != 200) throw IOException(if (conn.responseCode == 503) "Start Mirror & Audio in Open GM Helper on the Gym Monster." else "Mirror refused (${conn.responseCode}).")
            val inp = BufferedInputStream(conn.inputStream, 1 shl 16)
            var first = true
            while (running && generation == id) {
                var length = -1
                while (true) {
                    val line = line(inp) ?: return
                    if (line.isEmpty() && length >= 0) break
                    if (line.startsWith("Content-Length:", true)) length = line.substringAfter(':').trim().toInt()
                }
                if (length !in 1..8_000_000) throw IOException("Bad picture from the Gym Monster.")
                val data = ByteArray(length)
                var n = 0
                while (n < length) { val r = inp.read(data, n, length - n); if (r < 0) return; n += r }
                BitmapFactory.decodeByteArray(data, 0, length)?.let { show(it, id) }
                if (first) { first = false; runOnUiThread { if (teach == null && id == generation) note("") } }
            }
        } finally { endpoint.close(conn) }
    }

    private fun line(i: InputStream): String? {
        val sb = StringBuilder()
        while (true) {
            val c = i.read()
            if (c < 0) return null
            if (c == '\n'.code) return sb.toString().trimEnd('\r')
            if (sb.length < 500) sb.append(c.toChar())
        }
    }

    private fun touched(x: Double, y: Double) {
        val id = generation
        val time = shownAt
        val current = { running && id == generation && android.os.SystemClock.elapsedRealtime() - time < 2000 }
        if (!current()) return note("Waiting for a fresh picture. Check the machine.")
        val t = teach
        teach = null
        Thread {
            val r = runCatching {
                if (t == null) route.tap(x, y, current)
                else route.request("POST", "/selectors/teach", JSONObject().put(if (t.second) "reader" else "action", t.first).put("nx", x).put("ny", y), current = current)
            }.getOrElse { JSONObject().put("ok", false).put("detail", it.message) }
            when {
                !r.optBoolean("ok") -> note(r.optString("detail").ifEmpty { "That tap did not go through." })
                t != null -> note("Learned \"${label(t.first)}\".")
                else -> note("")
            }
        }.start()
    }

    private fun label(key: String) = key.replace('_', ' ').replaceFirstChar { it.uppercase() }

    private fun chooseTeach() {
        val items = READERS.map { it to true } + ACTIONS.map { it to false }
        AlertDialog.Builder(this).setTitle("Which one will you tap?")
            .setItems(items.map { (k, reader) -> if (reader) "Where it shows: ${label(k)}" else "Button: ${label(k)}" }.toTypedArray()) { _, i ->
                teach = items[i]
                note("Now tap \"${label(items[i].first)}\" on the picture. This will not press it.")
            }.setNegativeButton("Cancel", null).show()
    }

    private fun demoPicture(): Bitmap {
        val s = remote.state ?: JSONObject()
        val b = Bitmap.createBitmap(960, 540, Bitmap.Config.ARGB_8888)
        val c = Canvas(b)
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER; color = Color.WHITE }
        fun text(t: String, x: Float, y: Float, size: Float) { p.textSize = size; c.drawText(t, x, y, p) }
        c.drawColor(Color.rgb(32, 40, 48))
        text("Demo Gym Monster", 480f, 70f, 32f)
        text("−", 160f, 300f, 120f)
        text("+", 800f, 300f, 120f)
        val value = when (s.optString("mode")) {
            "pilates" -> "${s.optJSONArray("pilates_bands")?.length() ?: 0} bands"
            "rowing" -> "Level ${s.optInt("rowing_level")}"
            else -> "${s.optDouble("weight_value", 0.0).toInt()} lbs"
        }
        text(value, 480f, 290f, 80f)
        val on = s.optBoolean("weight_on")
        p.color = if (on) Color.rgb(185, 28, 28) else Color.rgb(21, 128, 61)
        c.drawRoundRect(300f, 400f, 660f, 500f, 20f, 20f, p)
        p.color = Color.WHITE
        text(if (on) "Turn Off" else "Turn On", 480f, 465f, 40f)
        remote.poll()
        return b
    }

    private companion object {
        val READERS = listOf("weight", "extra_weight", "rowing_level", "exercise_name", "volume", "power_watts", "calories")
        val ACTIONS = listOf("turn_on", "turn_off", "cancel_turn_off", "weight_plus", "weight_minus", "extra_weight_plus", "extra_weight_minus", "flip_screen", "end_rest", "skip_step", "pause", "resume",
            "next_screen", "previous_screen", "more_time_15s", "continue_training", "turn_left", "turn_right", "set_barbell", "set_dumbbell", "mode_standard", "mode_chain", "mode_eccentric",
            "mode_constant_speed", "assistance_zero", "assistance_low", "assistance_high", "level_plus", "level_minus", "remove_all_bands") +
            listOf("yellow", "pink", "blue", "orange", "green", "purple").flatMap { listOf("band_add_$it", "band_remove_$it") }
    }
}
