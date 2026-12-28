package com.opengm.voice

import android.app.Activity
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.Switch
import android.widget.TextView
import android.os.Build
import android.view.View
import android.view.WindowInsets

/** Draws behind the status and navigation bars, as Android 15 and later require, and keeps the content clear of them, the notch and the keyboard. */
fun Activity.keepClearOfBars(root: View) {
    if (Build.VERSION.SDK_INT < 30) { root.fitsSystemWindows = true; return }
    window.setDecorFitsSystemWindows(false)
    root.setOnApplyWindowInsetsListener { v, insets ->
        val b = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
        v.setPadding(b.left, b.top, b.right, b.bottom)
        WindowInsets.CONSUMED
    }
}

/** Colours and small view builders shared by the app's screens. */
abstract class UiActivity : Activity() {
    // Palette — calm, high-contrast dark gym UI
    internal val bg = Color.rgb(11, 17, 23)
    internal val surface = Color.rgb(20, 27, 36)
    internal val surfaceAlt = Color.rgb(30, 39, 52)
    internal val stroke = Color.rgb(44, 56, 72)
    internal val green = Color.rgb(34, 197, 94)
    internal val greenDark = Color.rgb(19, 78, 43)
    internal val red = Color.rgb(220, 38, 38)
    internal val blue = Color.rgb(37, 99, 210)
    internal val amber = Color.rgb(245, 158, 11)
    internal val textPrimary = Color.rgb(243, 244, 246)
    internal val textMuted = Color.rgb(148, 163, 184)

    internal fun card(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16), dp(14), dp(16), dp(14))
        background = rounded(surface, stroke, 16)
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(12)
        }
    }

    internal fun fullButton(label: String, bgColor: Int, fgColor: Int, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        isAllCaps = false
        textSize = 15f
        setTypeface(typeface, Typeface.BOLD)
        setTextColor(if (bgColor == green) bg else fgColor)
        minHeight = dp(52)
        setPadding(dp(10), dp(10), dp(10), dp(10))
        filterTouchesWhenObscured = true
        background = rounded(bgColor, Color.argb(30, 255, 255, 255), 14)
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(8)
        }
        setOnClickListener { onClick() }
    }

    internal fun bigButton(label: String, bgColor: Int, fgColor: Int, weight: Float, onClick: () -> Unit): Button = Button(this).apply {
        text = label
        isAllCaps = false
        textSize = 15f
        setTypeface(typeface, Typeface.BOLD)
        setTextColor(if (bgColor == green) bg else fgColor)
        minHeight = dp(52)
        setPadding(dp(10), dp(10), dp(10), dp(10))
        filterTouchesWhenObscured = true
        background = rounded(bgColor, Color.argb(30, 255, 255, 255), 14)
        layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, weight).apply {
            bottomMargin = dp(8)
        }
        setOnClickListener { onClick() }
    }

    internal fun sectionRow(vararg items: Triple<String, Int, () -> Unit>): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        items.forEachIndexed { i, (label, bgColor, fn) ->
            addView(bigButton(label, bgColor, Color.WHITE, 1f, fn).apply {
                textSize = 13f
                minHeight = dp(46)
                maxLines = 1  // phones with a wide font shrink the word instead of splitting it
                setPadding(dp(4), paddingTop, dp(4), paddingBottom)
                setAutoSizeTextTypeUniformWithConfiguration(8, 13, 1, android.util.TypedValue.COMPLEX_UNIT_SP)
                (layoutParams as LinearLayout.LayoutParams).height = dp(48)  // resizing text needs a fixed height
                if (i < items.lastIndex) (layoutParams as LinearLayout.LayoutParams).marginEnd = dp(6)
            })
        }
    }

    internal fun chip(label: String, bgColor: Int, fgColor: Int, onClick: () -> Unit): TextView = TextView(this).apply {
        text = label
        textSize = 12f
        setTypeface(typeface, Typeface.BOLD)
        setTextColor(fgColor)
        gravity = Gravity.CENTER
        minHeight = dp(48)
        setPadding(dp(8), dp(8), dp(8), dp(8))
        background = pillBox(bgColor, Color.argb(40, 255, 255, 255))
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT)
        setOnClickListener { onClick() }
    }

    internal fun makeInput(hintText: String, value: String): EditText = EditText(this).apply {
        hint = hintText
        isSingleLine = true
        isSaveEnabled = false
        setText(value)
        textSize = 14f
        setHintTextColor(textMuted)
        setTextColor(textPrimary)
        setPadding(dp(12), dp(10), dp(12), dp(10))
        background = rounded(bg, stroke, 10)
        layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(8)
        }
    }

    internal fun rounded(fill: Int, strokeColor: Int, radiusDp: Int): GradientDrawable = GradientDrawable().apply {
        cornerRadius = dp(radiusDp).toFloat()
        setColor(fill)
        if (strokeColor != Color.TRANSPARENT) setStroke(1, strokeColor)
    }

    internal fun pillBox(fill: Int, strokeColor: Int): GradientDrawable = GradientDrawable().apply {
        cornerRadius = dp(999).toFloat()
        setColor(fill)
        setStroke(1, strokeColor)
    }

    internal fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    internal fun label(value: String, size: Float = 14f, color: Int = textPrimary, bold: Boolean = false): TextView = TextView(this).apply {
        text = value
        textSize = size
        setTextColor(color)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    internal fun toggle(title: String, detail: String, on: Boolean, change: (Boolean) -> Unit): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(0, dp(6), 0, dp(6))
        addView(Switch(this@UiActivity).apply {
            text = title; textSize = 15f; setTextColor(textPrimary); isChecked = on; minHeight = dp(48)
            setOnCheckedChangeListener { _, v -> change(v) }
        })
        if (detail.isNotEmpty()) addView(label(detail, 12f, textMuted))
    }

    internal fun chipRow(vararg chips: TextView): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(0, dp(8), 0, 0)
        chips.forEachIndexed { i, c ->
            val weight = c.text.length.coerceIn(7, 18).toFloat()
            c.layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, weight).apply {
                if (i < chips.lastIndex) marginEnd = dp(6)
            }
            addView(c)
        }
    }
}
