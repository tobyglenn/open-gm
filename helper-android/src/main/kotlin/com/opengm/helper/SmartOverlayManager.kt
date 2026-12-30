package com.opengm.helper

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject

/** Weight and volume over recent sessions, oldest first. */
private class TrendView(context: Context, private val color: Int) : View(context) {
    var values: List<Float> = emptyList()
        set(v) { field = v; invalidate() }
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 5f; color = this@TrendView.color; strokeJoin = Paint.Join.ROUND }
    private val dot = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = this@TrendView.color }

    override fun onDraw(canvas: Canvas) {
        if (values.isEmpty()) return
        val lo = values.min()
        val span = (values.max() - lo).takeIf { it > 0 } ?: 1f
        val pad = 8f
        fun x(i: Int) = pad + (width - 2 * pad) * (if (values.size == 1) 1f else i / (values.size - 1f))
        fun y(v: Float) = height - pad - (height - 2 * pad) * (v - lo) / span
        val path = Path()
        values.forEachIndexed { i, v -> if (i == 0) path.moveTo(x(i), y(v)) else path.lineTo(x(i), y(v)) }
        canvas.drawPath(path, line)
        canvas.drawCircle(x(values.size - 1), y(values.last()), 7f, dot)
    }
}

/**
 * Cards drawn over Speediance: stats bar, current exercise, progress trends and your note. They never
 * take touches, and a value that is not known is left out instead of shown as zero.
 */
class SmartOverlayManager(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private class Card(val view: LinearLayout, var gravity: Int, val x: Int, val y: Int) { var shown: WindowManager? = null }

    private val density = context.resources.displayMetrics.density
    private fun dp(v: Int) = (v * density).toInt()

    private val stats = label(18f, Color.WHITE, true)
    private val exerciseTitle = label(17f, Color.WHITE, true)
    private val exerciseBody = label(14f, Color.rgb(203, 213, 225), false)
    private val progressTitle = label(15f, Color.WHITE, true)
    private val weightText = label(13f, Color.rgb(125, 211, 252), false)
    private val weightTrend = TrendView(context, Color.rgb(125, 211, 252))
    private val volumeText = label(13f, Color.rgb(253, 186, 116), false)
    private val volumeTrend = TrendView(context, Color.rgb(253, 186, 116))
    private val note = label(16f, Color.rgb(254, 240, 138), true)

    private val statsCard = card(Gravity.TOP or Gravity.CENTER_HORIZONTAL, 0, 12, stats)
    private val exerciseCard = card(Gravity.TOP or Gravity.START, 12, 72, exerciseTitle, exerciseBody)
    private val progressCard = card(Gravity.TOP or Gravity.END, 12, 72, progressTitle, weightText, weightTrend, volumeText, volumeTrend)
    private val noteCard = card(Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL, 0, 24, note)
    private var last = JSONObject()
    private val tick = object : Runnable {
        override fun run() { draw(); if (last.optLong("weight_on_since_ms") > 0) main.postDelayed(this, 1000) }
    }

    private fun label(size: Float, color: Int, bold: Boolean) = TextView(context).apply {
        textSize = size
        setTextColor(color)
        maxWidth = dp(460)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    private fun card(gravity: Int, x: Int, y: Int, vararg views: View) = Card(LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14), dp(8), dp(14), dp(8))
        background = GradientDrawable().apply { cornerRadius = dp(12).toFloat(); setColor(Color.rgb(15, 23, 42)) }
        views.forEach { addView(it, if (it is TrendView) LinearLayout.LayoutParams(dp(220), dp(44)) else LinearLayout.LayoutParams(-2, -2)) }
    }, gravity, dp(x), dp(y))

    fun render(snapshot: JSONObject) {
        main.post { last = snapshot; main.removeCallbacks(tick); tick.run() }
    }

    fun detach() { main.post { main.removeCallbacks(tick); listOf(statsCard, exerciseCard, progressCard, noteCard).forEach { hide(it) } } }

    private fun num(o: JSONObject, key: String): String? = o.opt(key)?.let { (it as? Number)?.toDouble() }?.let { fmt(it) }
    private fun fmt(v: Double) = if (v == Math.rint(v)) v.toLong().toString() else "%.1f".format(v)
    private fun str(o: JSONObject, key: String) = if (o.isNull(key)) null else o.optString(key).takeIf { it.isNotBlank() }
    private fun JSONArray?.floats() = this?.let { a -> List(a.length()) { a.optDouble(it, 0.0).toFloat() } }.orEmpty()

    private fun draw() {
        val s = last
        val cfg = HelperState.overlayConfig
        move(exerciseCard, cfg.exerciseCorner)
        move(progressCard, cfg.progressCorner)
        val unit = str(s, "unit").orEmpty()
        val since = s.optLong("weight_on_since_ms")
        stats.text = listOfNotNull(
            num(s, "weight_value")?.let { "$it $unit".trim() },
            num(s, "extra_weight_value")?.takeIf { it != "0" }?.let { "+$it extra" },
            if (s.isNull("weight_on")) null else if (s.optBoolean("weight_on")) "On" else "Off",
            if (since > 0) ((System.currentTimeMillis() - since) / 1000).let { "%d:%02d".format(it / 60, it % 60) } else null,
            num(s, "rowing_level")?.let { "Level $it" },
            num(s, "power_watts")?.let { "$it W" },
            num(s, "calories")?.let { "$it kcal" },
            num(s, "volume")?.let { "Volume $it" }
        ).let { if (it.isNotEmpty() && HelperState.autoSkipRest) it + "Auto Skip Rest" else it }.joinToString("   ")
        show(statsCard, cfg.statsBar && stats.text.isNotEmpty())

        val ctx = s.optJSONObject("exercise_context")
        val name = str(s, "exercise_name")
        exerciseTitle.text = name.orEmpty()
        val sets = ctx?.optJSONArray("last_sets")
        exerciseBody.text = listOfNotNull(
            ctx?.let { str(it, "accessories") }?.let { "Use: $it" },
            ctx?.let { str(it, "cable_position") }?.let { "Cables: $it" },
            ctx?.let { str(it, "bench_angle") }?.let { "Bench: $it" },
            sets?.takeIf { it.length() > 0 }?.let { a -> "Last time: " + List(minOf(6, a.length())) { a.optString(it) }.joinToString(", ") }
        ).joinToString("\n")
        exerciseBody.visibility = if (exerciseBody.text.isEmpty()) View.GONE else View.VISIBLE
        show(exerciseCard, cfg.exerciseCard && name != null)

        val weights = ctx?.optJSONArray("weight_trend").floats()
        val volumes = ctx?.optJSONArray("volume_trend").floats()
        val ctxUnit = ctx?.let { str(it, "unit") }.orEmpty()
        progressTitle.text = ctx?.let { str(it, "best") }?.let { "Best $it" } ?: "Progress"
        weightText.text = trend("Weight", weights, ctxUnit)
        volumeText.text = trend("Volume", volumes, ctxUnit)
        weightTrend.values = weights
        volumeTrend.values = volumes
        show(progressCard, cfg.progressPanel && weights.isNotEmpty())

        note.text = str(s, "active_note").orEmpty()
        show(noteCard, cfg.customNoteBanner && note.text.isNotEmpty())
    }

    private fun trend(name: String, v: List<Float>, unit: String): String {
        if (v.isEmpty()) return ""
        val text = "$name ${fmt(v.last().toDouble())} $unit".trim()
        if (v.size < 2 || v.first() == 0f) return text
        val pct = Math.round((v.last() - v.first()) / v.first() * 100)
        return "$text (${if (pct >= 0) "+" else ""}$pct% over ${v.size} sessions)"
    }

    private fun move(card: Card, corner: String) {
        val g = (if (corner.startsWith("bottom")) Gravity.BOTTOM else Gravity.TOP) or (if (corner.endsWith("right")) Gravity.END else Gravity.START)
        if (g != card.gravity) { hide(card); card.gravity = g }
    }

    private fun show(card: Card, visible: Boolean) {
        if (!visible) return hide(card)
        if (card.shown != null) return
        // An accessibility overlay is trusted, so touches pass through to Speediance even where a card is drawn.
        val service = SpeedianceAccessibilityService.instance
        val owner: Context = service ?: context
        if (service == null && !Settings.canDrawOverlays(context)) return
        val lp = WindowManager.LayoutParams(-2, -2,
            if (service != null) WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY else WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE, PixelFormat.TRANSLUCENT)
        lp.gravity = card.gravity
        lp.x = card.x
        lp.y = card.y
        lp.alpha = 0.8f  // Android 12 blocks touches through untrusted overlays that are more opaque than this
        val wm = owner.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        runCatching { wm.addView(card.view, lp); card.shown = wm }
    }

    private fun hide(card: Card) {
        card.shown?.let { runCatching { it.removeView(card.view) } }
        card.shown = null
    }
}
