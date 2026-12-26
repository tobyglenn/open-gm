package com.opengm.helper

import android.content.Context
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.DisplayMetrics
import android.view.WindowManager
import java.io.ByteArrayOutputStream
import java.util.concurrent.atomic.AtomicInteger

/** Screen frames and app audio from one MediaProjection grant. */
object MediaBridge {
    const val SAMPLE_RATE = 44100
    private const val MAX_SIDE = 1024

    @Volatile var mirrorActive = false
        private set
    @Volatile var audioActive = false
        private set
    /** Connected mirror viewers; with none, frames are made once a second to save power. */
    val watchers = AtomicInteger()

    private val frameLock = Object()
    private var frameSeq = 0L
    private var frame: ByteArray? = null

    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private var thread: HandlerThread? = null
    @Volatile private var recorder: AudioRecord? = null
    private val pcmListeners = mutableListOf<(ByteArray) -> Unit>()

    fun addAudioListener(listener: (ByteArray) -> Unit) { synchronized(pcmListeners) { pcmListeners.add(listener) } }
    fun removeAudioListener(listener: (ByteArray) -> Unit) { synchronized(pcmListeners) { pcmListeners.remove(listener) } }

    /** Waits for a frame newer than [seen]; after [timeoutMs] repeats the last one so viewers can tell the stream is alive. */
    fun nextFrame(seen: Long, timeoutMs: Long): Pair<Long, ByteArray>? = synchronized(frameLock) {
        if (frameSeq == seen || frame == null) frameLock.wait(timeoutMs)
        frame?.let { frameSeq to it }
    }

    private fun size(context: Context): Triple<Int, Int, Int> {
        val m = DisplayMetrics()
        @Suppress("DEPRECATION")
        (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealMetrics(m)
        val scale = minOf(1.0, MAX_SIDE.toDouble() / maxOf(m.widthPixels, m.heightPixels))
        return Triple((m.widthPixels * scale).toInt() and 1.inv(), (m.heightPixels * scale).toInt() and 1.inv(), m.densityDpi)
    }

    /** The calling service must already be in the foreground with the mediaProjection type (Android 14 rule). */
    fun start(context: Context, mp: MediaProjection, onStopped: () -> Unit) {
        stop()
        projection = mp
        val t = HandlerThread("opengm-mirror").apply { start() }
        thread = t
        val handler = Handler(t.looper)
        mp.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() { stop(); onStopped() }
        }, handler)
        val (w, h, dpi) = size(context)
        val r = newReader(w, h, handler)
        reader = r
        display = mp.createVirtualDisplay("OpenGMMirror", w, h, dpi, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, r.surface, null, handler)
        mirrorActive = true
        if (Build.VERSION.SDK_INT >= 29) startAudio(mp)
    }

    /** Follows a screen flip, so the picture and tap positions keep matching. */
    fun resize(context: Context) {
        val d = display ?: return
        val handler = Handler((thread ?: return).looper)
        val (w, h, dpi) = size(context)
        if (reader?.width == w && reader?.height == h) return
        val old = reader
        val r = newReader(w, h, handler)
        reader = r
        d.resize(w, h, dpi)
        d.surface = r.surface
        handler.post { old?.close() }
    }

    private fun newReader(w: Int, h: Int, handler: Handler): ImageReader {
        val r = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 3)
        var last = 0L
        var queued = false
        val grab = Runnable {
            queued = false
            last = System.currentTimeMillis()
            runCatching {
                r.acquireLatestImage()?.use { img ->
                    val plane = img.planes[0]
                    val wide = Bitmap.createBitmap(plane.rowStride / plane.pixelStride, h, Bitmap.Config.ARGB_8888)
                    wide.copyPixelsFromBuffer(plane.buffer)
                    val crop = Bitmap.createBitmap(wide, 0, 0, w, h)
                    val out = ByteArrayOutputStream()
                    crop.compress(Bitmap.CompressFormat.JPEG, 65, out)
                    if (crop !== wide) crop.recycle()
                    wide.recycle()
                    synchronized(frameLock) { frame = out.toByteArray(); frameSeq++; frameLock.notifyAll() }
                }
            }
        }
        // The delayed grab always runs after the newest frame, so a screen that stops changing is still sent.
        r.setOnImageAvailableListener({
            if (!queued) {
                queued = true
                val gap = if (watchers.get() > 0) 80L else 1000L
                handler.postDelayed(grab, (last + gap - System.currentTimeMillis()).coerceIn(0, gap))
            }
        }, handler)
        return r
    }

    @Suppress("MissingPermission")
    private fun startAudio(mp: MediaProjection) {
        val config = AudioPlaybackCaptureConfiguration.Builder(mp)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA).addMatchingUsage(AudioAttributes.USAGE_GAME).addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build()
        val format = AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(SAMPLE_RATE)
            .setChannelMask(AudioFormat.CHANNEL_IN_MONO).build()
        val rec = runCatching {
            AudioRecord.Builder().setAudioFormat(format).setBufferSizeInBytes(SAMPLE_RATE / 2).setAudioPlaybackCaptureConfig(config).build()
                .also { it.startRecording() }
        }.getOrNull() ?: return  // microphone permission missing: mirror still works
        recorder = rec
        audioActive = true
        Thread({
            val buf = ByteArray(SAMPLE_RATE / 25 * 2)  // 40 ms
            while (recorder === rec) {
                val n = rec.read(buf, 0, buf.size)
                if (n < 0) break
                if (n == 0) continue
                val chunk = buf.copyOf(n)
                synchronized(pcmListeners) { pcmListeners.toList() }.forEach { l -> runCatching { l(chunk) } }
            }
            runCatching { rec.stop() }
            rec.release()
            if (recorder === rec || recorder == null) audioActive = false
        }, "opengm-audio").start()
    }

    @Synchronized
    fun stop() {
        mirrorActive = false
        audioActive = false
        recorder = null
        display?.release(); display = null
        reader?.close(); reader = null
        projection?.let { p -> projection = null; runCatching { p.stop() } }
        thread?.quitSafely(); thread = null
        synchronized(frameLock) { frame = null; frameLock.notifyAll() }
    }
}
