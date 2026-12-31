package com.opengm.voice

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import java.time.LocalDate
import java.time.format.TextStyle
import java.util.Locale

/** Bars or a line over time. Touch it to read one value. */
class HubChart(private val ui: UiActivity, private val points: List<Pair<LocalDate, Double>>, private val bars: Boolean, about: String, private val say: (Int?) -> Unit) : View(ui) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 11 * ui.resources.displayMetrics.scaledDensity }
    private var picked: Int? = null
    private val low: Double; private val high: Double
    init {
        val most = points.maxOfOrNull { it.second } ?: 1.0; val least = points.minOfOrNull { it.second } ?: 0.0
        val room = maxOf((most - least) * 0.12, most * 0.02, 0.5)
        low = if (bars) 0.0 else maxOf(0.0, least - room); high = if (bars) maxOf(most * 1.05, 1.0) else most + room
        contentDescription = about
        layoutParams = LinearLayout.LayoutParams(-1, ui.dp(180)).apply { topMargin = ui.dp(8); bottomMargin = ui.dp(4) }
    }
    private val right get() = width - paint.measureText(J.figure(high, 0)) - ui.dp(8)
    private val foot get() = height - ui.dp(20).toFloat()
    private fun x(i: Int): Float = if (bars) right * (i + 0.5f) / points.size else {
        val first = points.first().first.toEpochDay(); val span = maxOf(1, points.last().first.toEpochDay() - first)
        if (points.size == 1) right / 2 else ui.dp(4) + (right - ui.dp(8)) * (points[i].first.toEpochDay() - first) / span
    }
    private fun y(v: Double) = (foot - (foot - ui.dp(8)) * (v - low) / (high - low)).toFloat()

    override fun onDraw(c: Canvas) {
        if (points.isEmpty()) return
        for (n in 0..2) {
            val v = low + (high - low) * n / 2.1
            paint.color = ui.stroke; paint.strokeWidth = 1f; c.drawLine(0f, y(v), right, y(v), paint)
            paint.color = ui.textMuted; paint.textAlign = Paint.Align.LEFT; c.drawText(J.figure(v, if (high < 10) 1 else 0), right + ui.dp(4), y(v) + ui.dp(4), paint)
        }
        if (bars) {
            val half = minOf(right / points.size * 0.4f, ui.dp(14).toFloat())
            points.forEachIndexed { i, p ->
                paint.color = ui.green; paint.alpha = if (picked == null || picked == i) 255 else 110
                if (p.second > 0) c.drawRoundRect(x(i) - half, y(p.second), x(i) + half, foot, ui.dp(3).toFloat(), ui.dp(3).toFloat(), paint)
            }
        } else {
            paint.color = ui.green; paint.style = Paint.Style.STROKE; paint.strokeWidth = ui.dp(2).toFloat()
            c.drawPath(Path().apply { points.forEachIndexed { i, p -> if (i == 0) moveTo(x(i), y(p.second)) else lineTo(x(i), y(p.second)) } }, paint)
            paint.style = Paint.Style.FILL
            (picked ?: if (points.size == 1) 0 else null)?.let { c.drawCircle(x(it), y(points[it].second), ui.dp(5).toFloat(), paint) }
        }
        paint.alpha = 255; paint.color = ui.textMuted; paint.textAlign = Paint.Align.CENTER
        val every = maxOf(1, (points.size + 3) / 4); val edge = paint.measureText("Dec 30") / 2
        for (i in points.indices.reversed().filter { (points.size - 1 - it) % every == 0 }) c.drawText(points[i].first.format(J.DAY), x(i).coerceIn(edge, maxOf(edge, right - edge)), height - ui.dp(4).toFloat(), paint)
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (points.isEmpty()) return false
        if (e.action == MotionEvent.ACTION_DOWN || e.action == MotionEvent.ACTION_MOVE) {
            picked = points.indices.minByOrNull { Math.abs(x(it) - e.x) }; say(picked); invalidate()
            if (e.action == MotionEvent.ACTION_DOWN) performClick()
        }
        return true
    }
    override fun performClick(): Boolean { super.performClick(); return true }
}

/** A year of days, a column per week. The more minutes trained, the stronger the color. */
class HubHeatMap(private val ui: UiActivity, data: J) : View(ui) {
    private val first = J.date(data["start"].text)
    private val last = J.date(data["end"].text)
    private val days = data["days"].dict.mapValues { maxOf(it.value["minutes"].number, it.value["sessions"].number) }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textSize = 10 * ui.resources.displayMetrics.scaledDensity }
    init {
        contentDescription = "${days.size} training days in the last 12 months"
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.dp(8); bottomMargin = ui.dp(8) }
    }
    override fun onMeasure(w: Int, h: Int) { val wide = MeasureSpec.getSize(w); setMeasuredDimension(wide, ui.dp(16) + wide * 7 / 53) }
    override fun onDraw(c: Canvas) {
        val start = first ?: return; val end = last ?: return
        val step = width / 53f; val most = maxOf(days.values.maxOrNull() ?: 1.0, 1.0); var named = ""; var free = 0f
        for (w in 0 until 53) for (d in 0 until 7) {
            val day = start.plusDays((w * 7 + d).toLong())
            if (day > end) continue
            val much = (days[day.toString()] ?: 0.0) / most
            paint.color = if (much == 0.0) ui.surfaceAlt else ui.green
            if (much > 0) paint.alpha = (255 * (0.35 + 0.65 * Math.ceil(much * 4) / 4)).toInt().coerceAtMost(255)
            c.drawRoundRect(w * step, ui.dp(16) + d * step, (w + 1) * step - 2, ui.dp(16) + (d + 1) * step - 2, 3f, 3f, paint)
            paint.alpha = 255
            val month = day.month.getDisplayName(TextStyle.SHORT, Locale.ENGLISH)
            if (d == 0 && month != named) {
                if (w * step >= free && w < 51 && !(named.isEmpty() && day.dayOfMonth > 14)) { paint.color = ui.textMuted; c.drawText(month, w * step, ui.dp(11).toFloat(), paint); free = w * step + paint.measureText(month) + ui.dp(3) }
                named = month
            }
        }
    }
}
