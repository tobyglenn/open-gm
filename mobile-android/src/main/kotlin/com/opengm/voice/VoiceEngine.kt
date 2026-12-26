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
    private val onUtterance: (alternatives: List<String>, samples: FloatArray?) -> Unit,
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
    private val queue = ArrayDeque<FloatArray>()
    private var busy = false
    private var askedForLanguage = false
    /** While set, utterances go here instead of the recogniser (Voice Guard enrollment). */
    @Volatile var enrollment: ((FloatArray) -> Unit)? = null
    val noiseFloor: Double get() = segmenter.noiseFloor
    private val segmenter = UtteranceSegmenter()
    private var callbackRegistered = false
    private var restartPending = false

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
        applyPreferredRoute()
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
        applyPreferredRoute()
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
        listeningLoop = true
        applyPreferredRoute()
        onMicChanged(activeMicLabel())
        if (canCheckSpeaker) startCapture() else handler.post { startSelfListening() }
        return true
    }

    fun stopHotMic() {
        if (!listeningLoop) return
        listeningLoop = false
        restartPending = false
        capture = null
        handler.post {
            queue.clear()
            busy = false
            runCatching { recognizer?.destroy() }
            recognizer = null
        }
        clearPreferredRoute()
    }

    // Android 13+: one open microphone, many utterances

    @SuppressLint("MissingPermission")
    private fun startCapture() {
        segmenter.reset()
        val t = Thread({
            while (listeningLoop && capture === Thread.currentThread()) {
                val size = maxOf(AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), RATE / 2)
                val rec = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size)
                try {
                    if (rec.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("The microphone is busy.")
                    val mic = resolveActiveOption()
                    mic.device?.let { rec.preferredDevice = it }
                    rec.startRecording()
                    val buf = ShortArray(640)
                    while (listeningLoop && capture === Thread.currentThread() && !restartPending) {
                        val n = rec.read(buf, 0, buf.size)
                        if (n < 0) throw IllegalStateException("The microphone stopped ($n).")
                        for (u in segmenter.push(FloatArray(n) { buf[it] / 32768f })) {
                            val taken = enrollment
                            if (taken != null) handler.post { taken(u) } else handler.post { enqueue(u) }
                        }
                    }
                } catch (e: Exception) {
                    if (listeningLoop) onError(e.message ?: "Microphone error")
                    Thread.sleep(1000)  // a call or another app may hold the microphone; keep trying
                } finally {
                    runCatching { rec.stop() }
                    rec.release()
                    restartPending = false
                }
            }
        }, "opengm-mic")
        capture = t
        t.start()
    }

    private fun enqueue(u: FloatArray) {
        if (!listeningLoop) return
        if (queue.size >= 4) queue.removeFirst()
        queue.addLast(u)
        next()
    }

    private fun next() {
        if (busy) return
        val u = queue.removeFirstOrNull() ?: return
        busy = true
        recognise(u) { alternatives ->
            busy = false
            onUtterance(alternatives, u)
            next()
        }
    }

    /** Recognises recorded samples on the device. Main thread only. */
    @android.annotation.TargetApi(33)
    fun recognise(samples: FloatArray, done: (List<String>) -> Unit) {
        val pipe = ParcelFileDescriptor.createPipe()
        var finished = false
        lateinit var timeout: Runnable
        fun finish(r: List<String>) {
            if (finished) return
            finished = true
            handler.removeCallbacks(timeout)
            runCatching { pipe[0].close() }
            done(r)
        }
        timeout = Runnable { runCatching { recognizer?.cancel() }; finish(emptyList()) }
        val r = recognizer ?: SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { recognizer = it }
        r.setRecognitionListener(listener({ finish(it) }) { code ->
            if (code == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE || code == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED) {
                onError("Your phone needs its offline English speech pack. Accept the download Android shows, then try again.")
                if (!askedForLanguage) { askedForLanguage = true; runCatching { r.triggerModelDownload(baseIntent()) } }
            }
            if (code == SpeechRecognizer.ERROR_SERVER_DISCONNECTED || code == SpeechRecognizer.ERROR_CLIENT) { runCatching { r.destroy() }; recognizer = null }
            finish(emptyList())
        })
        handler.postDelayed(timeout, 8000)
        r.startListening(baseIntent()
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0])
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE)
            .putStringArrayListExtra(RecognizerIntent.EXTRA_BIASING_STRINGS, ArrayList(hints)))
        Thread {
            runCatching {
                ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { out ->
                    out.write(FieldDebugRecorder.wav(samples), 44, samples.size * 2)
                    out.write(ByteArray(RATE))  // half a second of silence so the last word is finished
                }
            }
        }.start()
    }

    // Android 12: the recogniser owns the microphone

    private fun startSelfListening() {
        if (!listeningLoop) return
        val r = recognizer ?: SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { recognizer = it }
        r.setRecognitionListener(listener({ if (it.isNotEmpty()) onUtterance(it, null); scheduleRestart(100) }) { code ->
            if (code == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) onError("Allow the microphone to use voice control.")
            scheduleRestart(if (code == SpeechRecognizer.ERROR_NO_MATCH || code == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) 100 else 800)
        })
        r.startListening(baseIntent())
    }

    private fun scheduleRestart(delayMs: Long) {
        if (restartPending || !listeningLoop) return
        restartPending = true
        if (canCheckSpeaker) return  // the capture loop reopens the microphone and clears the flag
        handler.postDelayed({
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

    private fun listener(onText: (List<String>) -> Unit, onFail: (Int) -> Unit) = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onError(error: Int) = onFail(error)
        override fun onResults(results: Bundle?) = onText(results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION).orEmpty())
        override fun onPartialResults(partialResults: Bundle?) {}
        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private companion object { const val RATE = 16000 }
}
