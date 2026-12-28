package com.opengm.voice

import android.app.AlertDialog
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputFilter
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ScrollView
import org.json.JSONObject

/** Isolated one-shot dictation for workout planning. No command parser, helper or voice recording. */
class WorkoutBuilder(
    private val ui: UiActivity,
    private val remote: Remote,
    private val withMic: (() -> Unit) -> Unit
) {
    private var sheet: AlertDialog? = null
    private var consent: AlertDialog? = null
    private lateinit var body: LinearLayout
    private lateinit var scroll: ScrollView
    private lateinit var route: LinkRouter
    @Volatile private var request = 0
    private var recognizer: SpeechRecognizer? = null
    private var speechId = 0
    private var endCapture: ((String) -> Unit)? = null
    private val main = Handler(Looper.getMainLooper())
    private val deadline = Runnable { stopSpeech("Listening timed out. Try again or type your request.") }

    private fun active() = sheet?.isShowing == true && route === remote.link && !remote.demoMode && !ui.isDestroyed

    fun close() {
        sheet?.dismiss()
        clear()
    }

    private fun clear() {
        request++
        stopSpeech()
        consent?.dismiss()
        consent = null
        sheet = null
        if (::body.isInitialized) body.removeAllViews()
    }

    fun open() = with(ui) {
        if (sheet != null || remote.managerBase() == null) return@with
        // Stop queued mic actions and background listening before the user describes a workout.
        remote.stopListening()
        route = remote.link
        body = LinearLayout(ui).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(12), dp(20), dp(8))
        }
        scroll = ScrollView(ui).apply { addView(body) }
        val dialog = AlertDialog.Builder(ui).setTitle("Build by voice").setView(scroll)
            .setNegativeButton("Close", null).create()
        sheet = dialog
        dialog.setOnDismissListener { if (sheet === dialog) clear() }
        dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        dialog.show()
        status()
    }

    private fun page() {
        stopSpeech()
        body.removeAllViews()
        scroll.scrollTo(0, 0)
    }

    private fun text(value: String, warning: Boolean = false, title: Boolean = false) = with(ui) {
        body.addView(label(value, if (title) 17f else 14f, if (warning) amber else textPrimary, title)
            .apply { setPadding(0, dp(3), 0, dp(9)) })
    }

    private fun call(step: String, data: JSONObject?, done: (JSONObject) -> Unit) {
        if (!active()) return
        val base = remote.managerBase() ?: return
        val destination = remote.link
        val target = remote.target
        val id = ++request
        fun current() = id == request && destination === remote.link && !remote.demoMode
        Thread({
            val answer = try {
                managerCall(if (data == null) "GET" else "POST", "$base/api/v1/workout-builder/$step",
                    data, target.managerToken, target.managerPin, ::current)
            } catch (_: java.net.SocketTimeoutException) {
                JSONObject().put("error", "Open Manager timed out.")
            } catch (_: Exception) {
                JSONObject().put("error", "Could not reach or verify Open Manager. Check your connection and pairing.")
            }
            ui.runOnUiThread { if (current() && active()) done(answer) }
        }, "opengm-workout-$step").start()
    }

    private fun status(previous: String = "") {
        page()
        text("Checking your Open Manager subscription…")
        call("status", null) { result ->
            val provider = (result.opt("provider") as? String).orEmpty().trim()
            if (result.opt("enabled") != true || result.has("error") || provider !in setOf("ChatGPT", "Claude", "Google Antigravity")) {
                page()
                text(result.optString("reason").ifBlank { result.optString("error") }.ifBlank {
                    "Connect a supported subscription in the latest Open Manager to build workouts."
                }, warning = true)
                body.addView(ui.fullButton("Check again", ui.surfaceAlt, ui.textPrimary) { status(previous) })
            } else editor(provider, previous)
        }
    }

    private fun editor(provider: String, previous: String) = with(ui) {
        page()
        text("Connected to $provider", title = true)
        text("Hands-free control is off. Dictate a request on this phone or type it below. You can edit it before sharing.")
        val input = makeInput("Use my last workout, custom weights at 50%", previous).apply {
            isSingleLine = false
            minLines = 3
            maxLines = 6
            filters = arrayOf(InputFilter.LengthFilter(2000))
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            imeOptions = imeOptions or android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            setSelection(text.length)
        }
        body.addView(input)
        val info = label("", 14f, amber).apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
        val review = fullButton("Review request", green, bg) {
            val prompt = input.text.toString().trim()
            if (prompt.isEmpty()) { info.text = "Describe a workout first."; return@fullButton }
            if (!active() || recognizer != null || consent != null) return@fullButton
            val confirmation = AlertDialog.Builder(ui)
                .setTitle("Share with $provider?")
                .setMessage("“$prompt”\n\nOpen Manager shares this text, including any personal details you enter, and formatting instructions with $provider. Your subscription usage applies. Open Manager uses workout history locally. Audio stays on this phone.")
                .setNegativeButton("Cancel", null)
                .setPositiveButton("Share request") { _, _ ->
                    if (active() && input.isAttachedToWindow && prompt == input.text.toString().trim()) draft(provider, prompt)
                }.create()
            consent = confirmation
            confirmation.setOnDismissListener { if (consent === confirmation) consent = null }
            confirmation.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            confirmation.show()
        }
        val speak = fullButton("Speak request", blue, textPrimary) {}
        speak.setOnClickListener {
            if (recognizer != null) { stopSpeech("Dictation canceled."); return@setOnClickListener }
            val id = ++speechId
            withMic {
                if (id != speechId || !active() || !input.isAttachedToWindow) return@withMic
                remote.stopListening()
                input.isEnabled = false
                review.isEnabled = false
                speak.text = "Cancel dictation"
                info.text = "Listening for your workout request…"
                endCapture = { message ->
                    input.isEnabled = true
                    review.isEnabled = true
                    speak.text = "Speak request"
                    info.text = message
                }
                listen(id) { transcript ->
                    input.setText(transcript)
                    input.setSelection(input.text.length)
                }
            }
        }
        val available = Build.VERSION.SDK_INT >= 31 && runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(ui) }.getOrDefault(false)
        if (available) body.addView(speak)
        else info.text = "On-device speech needs Android 12 or later and a local speech model. Type your request here."
        body.addView(info)
        body.addView(review)
    }

    fun stopSpeech(message: String = "Dictation stopped.") {
        speechId++
        main.removeCallbacks(deadline)
        val old = recognizer
        recognizer = null
        runCatching { old?.cancel() }
        runCatching { old?.destroy() }
        endCapture?.invoke(message)
        endCapture = null
    }

    private fun listen(id: Int, completed: (String) -> Unit) {
        if (Build.VERSION.SDK_INT < 31) return stopSpeech("Type your workout request here.")
        val failure = "Could not transcribe on this phone. Check the local speech model or type your request."
        try {
            val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(ui)
            this.recognizer = recognizer
            recognizer.setRecognitionListener(object : RecognitionListener {
                override fun onResults(results: Bundle?) {
                    if (id != speechId || !active()) return
                    val words = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim().orEmpty()
                    if (words.isEmpty()) return stopSpeech("No speech heard. Try again or type your request.")
                    stopSpeech("Review the transcription before sharing.")
                    completed(words)
                }
                override fun onError(error: Int) { if (id == speechId) stopSpeech(failure) }
                override fun onPartialResults(results: Bundle?) {}
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onEndOfSpeech() {}
                override fun onRmsChanged(rms: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
            main.postDelayed(deadline, 35_000)
            recognizer.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            })
        } catch (_: Exception) { stopSpeech(failure) }
    }

    private fun draft(provider: String, prompt: String) {
        page()
        text("Creating a draft with $provider…")
        text("This can take up to a minute. Nothing has been saved to Speediance.")
        call("draft", JSONObject().put("prompt", prompt).put("consent", true).put("provider", provider)) { response ->
            page()
            val draft = runCatching { WorkoutDraft.parse(response) }.getOrNull()
            if (draft == null) {
                text(response.optString("error").ifBlank { "Could not verify every set. No workout was saved." }, warning = true)
                body.addView(ui.fullButton("Edit request", ui.surfaceAlt, ui.textPrimary) { status(prompt) })
                return@call
            }
            text("Review workout", title = true)
            text(draft.name, title = true)
            if (draft.summary.isNotEmpty()) text(draft.summary)
            draft.warnings.forEach { text(it, warning = true) }
            draft.exercises.forEach { (name, sets) ->
                text(name, title = true)
                text(sets.joinToString("\n"))
            }
            text("Check every weight and set. Saving adds this workout to your Speediance account without starting it.", warning = true)
            body.addView(ui.fullButton("Edit request", ui.surfaceAlt, ui.textPrimary) { status(prompt) })
            var submitted = false
            body.addView(ui.fullButton("Save to Speediance", ui.green, ui.bg) {
                if (active() && !submitted) {
                    submitted = true
                    save(draft)
                }
            })
        }
    }

    private fun save(draft: WorkoutDraft) {
        page()
        text("Saving to Speediance…")
        call("save", JSONObject().put("draft_id", draft.id)) { result ->
            page()
            if (result.opt("saved") == true && !result.has("error")) {
                text("Saved to Speediance", title = true)
                text(result.optString("name").ifBlank { draft.name })
                result.optString("code").takeIf { it.isNotBlank() }?.let { text("Workout code · $it") }
            } else {
                text(result.optString("error").ifBlank { "Open Manager did not confirm the save." }, warning = true)
                text("Check your Speediance workouts before creating a new draft. This save will not be retried automatically.")
            }
        }
    }
}

