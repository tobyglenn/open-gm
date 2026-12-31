package com.opengm.voice

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import kotlin.math.sqrt

data class MicInputOption(
    val id: String,          // "auto" or AudioDeviceInfo.id.toString()
    val label: String,       // Human-friendly name e.g. "USB · LARK M2"
    val kind: String,        // "auto" | "usb" | "bluetooth" | "wired" | "builtin"
    val device: AudioDeviceInfo? = null
)

/**
 * Keeps the microphone open and turns each utterance into text on the phone itself.
 *
 * From Android 13 the app records, splits the stream into utterances and hands the same samples to the
 * on-device recogniser, Voice Guard and Field Debug. Android 12 has the on-device recogniser but no way
 * to give it audio, so there the recogniser listens itself and Voice Guard cannot check who spoke.
 * Older versions are refused: their recogniser may send audio to a server.
 */
class VoiceEngine(
    private val context: Context,
    private val onUtterance: (alternatives: List<String>, samples: FloatArray?, completedAt: Long) -> Unit,
    private val onError: (String) -> Unit,
    private val onMicChanged: (String) -> Unit = {}
) {
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val handler = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    @Volatile private var listeningLoop = false
    val isListening: Boolean get() = listeningLoop
    /** Phrases the recogniser should favour. */
    @Volatile var hints: List<String> = emptyList()
    @Volatile private var capture: Thread? = null
    private data class Utterance(val samples: FloatArray, val completedAt: Long)
    private val queue = ArrayDeque<Utterance>()
    private var busy = false
    private var askedForLanguage = false
    /** While set, utterances go here instead of the recogniser (Voice Guard enrollment). */
    @Volatile var enrollment: ((FloatArray) -> Unit)? = null
    val noiseFloor: Double get() = segmenter.noiseFloor
    private val segmenter = UtteranceSegmenter()
    private var callbackRegistered = false
    @Volatile private var restartPending = false
    @Volatile private var session = 0
    private var cancelRecognition: (() -> Unit)? = null
    private fun current(id: Int) = listeningLoop && id == session

    // "auto" (prefers USB-C RX -> Bluetooth mic -> wired -> built-in) or device id string
    var preferredMicId: String = "auto"

    private val deviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
            handleRouteChange()
        }
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
            handleRouteChange()
        }
    }

    fun registerDeviceCallback() {
        if (callbackRegistered) return
        audioManager.registerAudioDeviceCallback(deviceCallback, handler)
        callbackRegistered = true
        onMicChanged(activeMicLabel())
    }

    fun unregisterDeviceCallback() {
        if (!callbackRegistered) return
        try { audioManager.unregisterAudioDeviceCallback(deviceCallback) } catch (_: Exception) {}
        callbackRegistered = false
    }

    private fun handleRouteChange() {
        if (listeningLoop) applyPreferredRoute()
        onMicChanged(activeMicLabel())
        if (listeningLoop) {
            scheduleRestart(300L)
        }
    }

    fun listInputOptions(): List<MicInputOption> {
        val inputs = audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS)
        val out = mutableListOf(MicInputOption("auto", "Auto (Prefer USB / Wireless)", "auto", null))
        val seen = mutableSetOf<Int>()
        for (dev in inputs) {
            if (!seen.add(dev.id)) continue
            val kind = classify(dev) ?: continue
            val rawName = dev.productName?.toString()?.trim().orEmpty()
            val prefix = when (kind) {
                "usb" -> "USB"
                "bluetooth" -> "BT"
                "wired" -> "Wired"
                else -> "Phone"
            }
            val friendly = when {
                rawName.isNotEmpty() && !rawName.equals(Build.MODEL, ignoreCase = true) -> "$prefix · $rawName"
                kind == "builtin" -> "Phone · Built-in mic"
                kind == "usb" -> "USB · External mic"
                kind == "bluetooth" -> "BT · Wireless mic"
                else -> "Wired headset mic"
            }
            out.add(MicInputOption(dev.id.toString(), friendly, kind, dev))
        }
        return out
    }

    private fun classify(dev: AudioDeviceInfo): String? = when (dev.type) {
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET -> "usb"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetooth"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired"
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "builtin"
        else -> {
            if (Build.VERSION.SDK_INT >= 31 && dev.type == AudioDeviceInfo.TYPE_BLE_HEADSET) "bluetooth"
            else null
        }
    }

    fun resolveActiveOption(): MicInputOption {
        val opts = listInputOptions()
        if (preferredMicId != "auto") {
            opts.firstOrNull { it.id == preferredMicId }?.let { return it }
        }
        // Auto priority: USB-C wireless RX (Hollyland / DJI RX / BOYA) > BT mic (DJI direct / AirPods) > Wired > Built-in
        return opts.firstOrNull { it.kind == "usb" }
            ?: opts.firstOrNull { it.kind == "bluetooth" }
            ?: opts.firstOrNull { it.kind == "wired" }
            ?: opts.firstOrNull { it.kind == "builtin" }
            ?: opts.first()
    }

    /** Voiceprints are kept per kind of microphone, because each one colours the voice differently. */
    fun micProfile(): String = resolveActiveOption().kind

    fun activeMicLabel(): String = resolveActiveOption().label

    fun selectPreferredMic(id: String) {
        preferredMicId = id
        if (listeningLoop) applyPreferredRoute()
        onMicChanged(activeMicLabel())
        if (listeningLoop) scheduleRestart(250L)
    }

    private fun applyPreferredRoute() {
        val chosen = resolveActiveOption()
        val dev = chosen.device
        if (Build.VERSION.SDK_INT >= 31) {
            try {
                if (dev == null || chosen.kind == "builtin") {
                    audioManager.clearCommunicationDevice()
                } else {
                    // Explicitly routes BT SCO / BLE headset (e.g. DJI Mic 2 / Mini direct BT, AirPods) and USB headsets.
                    // Pure TYPE_USB_DEVICE (Hollyland Lark M2/M2S RX, DJI RX) may return false here yet still capture via default USB input.
                    val ok = audioManager.setCommunicationDevice(dev)
                    if (!ok && chosen.kind == "usb") {
                        audioManager.clearCommunicationDevice()
                    }
                }
            } catch (_: Exception) {}
        } else {
            @Suppress("DEPRECATION")
            try {
                if (chosen.kind == "bluetooth") {
                    audioManager.startBluetoothSco()
                    audioManager.isBluetoothScoOn = true
                } else {
                    audioManager.stopBluetoothSco()
                    audioManager.isBluetoothScoOn = false
                }
            } catch (_: Exception) {}
        }
    }

    private fun clearPreferredRoute() {
        if (Build.VERSION.SDK_INT >= 31) {
            try { audioManager.clearCommunicationDevice() } catch (_: Exception) {}
        } else {
            @Suppress("DEPRECATION")
            try {
                audioManager.stopBluetoothSco()
                audioManager.isBluetoothScoOn = false
            } catch (_: Exception) {}
        }
    }

    @SuppressLint("MissingPermission")
    fun measureMicPeak(durationMs: Long = 1400L, onResult: (String, Float) -> Unit) {
        val chosen = resolveActiveOption()
        Thread {
            val sampleRate = 16000
            val minBuf = AudioRecord.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) {
                handler.post { onResult(chosen.label, -1f) }
                return@Thread
            }
            var rec: AudioRecord? = null
            var peakRms = 0f
            try {
                rec = AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    sampleRate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minBuf * 2
                )
                chosen.device?.let { rec.setPreferredDevice(it) }
                if (rec.state != AudioRecord.STATE_INITIALIZED) {
                    handler.post { onResult(chosen.label, -1f) }
                    return@Thread
                }
                rec.startRecording()
                val buf = ShortArray(minBuf)
                val end = System.currentTimeMillis() + durationMs
                while (System.currentTimeMillis() < end) {
                    val n = rec.read(buf, 0, buf.size)
                    if (n > 0) {
                        var sum = 0.0
                        for (i in 0 until n) {
                            val s = buf[i] / 32768.0
                            sum += s * s
                        }
                        val rms = sqrt(sum / n).toFloat()
                        if (rms > peakRms) peakRms = rms
                    }
                }
                val activeName = try {
                    rec.routedDevice?.let { dev ->
                        val k = classify(dev) ?: "builtin"
                        val p = when (k) { "usb" -> "USB"; "bluetooth" -> "BT"; "wired" -> "Wired"; else -> "Phone" }
                        val nm = dev.productName?.toString()?.trim().orEmpty()
                        if (nm.isNotEmpty()) "$p · $nm" else chosen.label
                    } ?: chosen.label
                } catch (_: Exception) { chosen.label }
                handler.post { onResult(activeName, peakRms.coerceIn(0f, 1f)) }
            } catch (_: Exception) {
                handler.post { onResult(chosen.label, -1f) }
            } finally {
                try { rec?.stop() } catch (_: Exception) {}
                try { rec?.release() } catch (_: Exception) {}
            }
        }.start()
    }

    /** Why hands-free listening cannot run on this phone, or null when it can. */
    fun unavailableReason(): String? = when {
        context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED -> "Allow the microphone to use voice control."
        Build.VERSION.SDK_INT < 31 -> "Private, on-device speech recognition needs Android 12 or later."
        !SpeechRecognizer.isOnDeviceRecognitionAvailable(context) -> "This phone has no on-device speech recogniser. Install or update Speech Services by Google."
        else -> null
    }

    val canCheckSpeaker: Boolean get() = Build.VERSION.SDK_INT >= 33

    fun startHotMic(): Boolean {
        if (listeningLoop) return true
        val problem = if (enrollment != null && canCheckSpeaker) null else unavailableReason()
        if (problem != null) { onError(problem); return false }
        val id = ++session
        listeningLoop = true
        applyPreferredRoute()
        onMicChanged(activeMicLabel())
        if (canCheckSpeaker) startCapture() else handler.post { if (current(id)) startSelfListening() }
        return true
    }

    fun stopHotMic() {
        enrollment = null
        if (!listeningLoop) return
        listeningLoop = false
        session++
        restartPending = false
        capture = null
        // Called on the main thread. Stop synchronously so the next session cannot inherit old audio.
        queue.clear()
        busy = false
        cancelRecognition?.invoke()
        cancelRecognition = null
        runCatching { recognizer?.destroy() }
        recognizer = null
        clearPreferredRoute()
    }

    // Android 13+: one open microphone, many utterances

    @SuppressLint("MissingPermission")
    private fun startCapture() {
        val id = session
        segmenter.reset()
        val t = Thread({
            while (listeningLoop && capture === Thread.currentThread()) {
                val size = maxOf(AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), RATE / 2)
                var rec: AudioRecord? = null
                try {
                    rec = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size)
                    if (rec.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("The microphone is busy.")
                    val mic = resolveActiveOption()
                    mic.device?.let { rec.preferredDevice = it }
                    rec.startRecording()
                    val buf = ShortArray(640)
                    while (listeningLoop && capture === Thread.currentThread() && !restartPending) {
                        val n = rec.read(buf, 0, buf.size)
                        if (n < 0) throw IllegalStateException("The microphone stopped ($n).")
                        if (!current(id)) break
                        for (u in segmenter.push(FloatArray(n) { buf[it] / 32768f })) {
                            val taken = enrollment
                            val completedAt = android.os.SystemClock.elapsedRealtime()
                            handler.post {
                                if (!current(id) || enrollment !== taken) return@post
                                if (taken != null) taken(u) else enqueue(Utterance(u, completedAt))
                            }
                        }
                    }
                } catch (e: Exception) {
                    if (current(id)) onError(e.message ?: "Microphone error")
                    break
                } finally {
                    runCatching { rec?.stop() }
                    rec?.release()
                    if (current(id)) restartPending = false
                }
            }
        }, "opengm-mic")
        capture = t
        t.start()
    }

    private fun enqueue(u: Utterance) {
        if (!listeningLoop) return
        if (queue.size >= 4) queue.removeFirst()
        queue.addLast(u)
        next()
    }

    private fun next() {
        if (busy) return
        val u = queue.removeFirstOrNull() ?: return
        busy = true
        val id = session
        recognise(u.samples) { alternatives ->
            if (!current(id) || enrollment != null) return@recognise
            busy = false
            onUtterance(alternatives, u.samples, u.completedAt)
            next()
        }
    }

    /** Recognises recorded samples on the device. Main thread only. */
    @android.annotation.TargetApi(33)
    fun recognise(samples: FloatArray, done: (List<String>) -> Unit) {
        val pipe = try { ParcelFileDescriptor.createPipe() } catch (_: Exception) {
            onError("The speech service is busy. Try again.")
            return done(emptyList())
        }
        var finished = false
        lateinit var timeout: Runnable
        fun finish(r: List<String>) {
            if (finished) return
            finished = true
            handler.removeCallbacks(timeout)
            cancelRecognition = null
            runCatching { pipe[0].close() }
            done(r)
        }
        val r = try {
            recognizer ?: SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { recognizer = it }
        } catch (_: RuntimeException) {
            pipe.forEach { runCatching { it.close() } }
            onError("On-device speech recognition is unavailable. Check your offline English pack.")
            return done(emptyList())
        }
        timeout = Runnable {
            if (!finished) {
                runCatching { r.cancel() }
                finish(emptyList())
            }
        }
        cancelRecognition = { finish(emptyList()) }
        r.setRecognitionListener(listener({ finish(it) }) fail@{ code ->
            if (finished) return@fail
            if (code == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE || code == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED) {
                onError("Your phone needs its offline English speech pack. Accept the download Android shows, then try again.")
                if (!askedForLanguage) { askedForLanguage = true; runCatching { r.triggerModelDownload(baseIntent()) } }
            }
            if (code == SpeechRecognizer.ERROR_SERVER_DISCONNECTED || code == SpeechRecognizer.ERROR_CLIENT) { runCatching { r.destroy() }; recognizer = null }
            finish(emptyList())
        })
        handler.postDelayed(timeout, 8000)
        try {
            r.startListening(baseIntent()
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0])
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE)
                .putStringArrayListExtra(RecognizerIntent.EXTRA_BIASING_STRINGS, ArrayList(hints)))
        } catch (_: RuntimeException) {
            runCatching { pipe[1].close() }
            onError("Speech recognition stopped. Check microphone access and your offline English pack.")
            return finish(emptyList())
        }
        Thread {
            runCatching {
                ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { out ->
                    out.write(FieldDebugRecorder.wav(samples), 44, samples.size * 2)
                    // The segment already ends with 400 ms of natural silence.
                    out.write(ByteArray(RATE / 5))
                }
            }
        }.start()
    }

    // Android 12: the recogniser owns the microphone

    private fun startSelfListening() {
        if (!listeningLoop) return
        val id = session
        try {
            val r = recognizer ?: SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { recognizer = it }
            r.setRecognitionListener(listener({
                if (current(id)) {
                    if (it.isNotEmpty()) onUtterance(it, null, android.os.SystemClock.elapsedRealtime())
                    scheduleRestart(100)
                }
            }) { code ->
                if (current(id)) when (code) {
                    SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> onError("Allow the microphone to use voice control.")
                    SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE, SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED ->
                        onError("Install the offline English speech pack on this phone.")
                    else -> scheduleRestart(if (code == SpeechRecognizer.ERROR_NO_MATCH || code == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) 100 else 800)
                }
            })
            r.startListening(baseIntent())
        } catch (_: RuntimeException) {
            onError("On-device speech recognition is unavailable. Check microphone access and your offline English pack.")
        }
    }

    private fun scheduleRestart(delayMs: Long) {
        if (restartPending || !listeningLoop) return
        restartPending = true
        if (canCheckSpeaker) return  // the capture loop reopens the microphone and clears the flag
        val id = session
        handler.postDelayed({
            if (!current(id)) return@postDelayed
            restartPending = false
            runCatching { recognizer?.cancel() }
            startSelfListening()
        }, delayMs)
    }

    private fun baseIntent() = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "en-US")
        .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 5)
        .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)  // see SpokenText

    private fun listener(onText: (List<String>) -> Unit, onFail: (Int) -> Unit) = object : RecognitionListener {
        private val spoken = SpokenText()
        private fun texts(b: Bundle?) = b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        override fun onReadyForSpeech(params: Bundle?) { spoken.reset() }
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onError(error: Int) { spoken.reset(); onFail(error) }
        override fun onResults(results: Bundle?) = onText(spoken.finished(texts(results)))
        override fun onPartialResults(partialResults: Bundle?) = spoken.partial(texts(partialResults))
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private companion object { const val RATE = 16000 }
}
