package com.opengm.voice

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicBoolean

class AudioPassthroughPlayer(private val context: Context) {
    private val active = AtomicBoolean(false)
    private var track: AudioTrack? = null
    private val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var focusRequest: AudioFocusRequest? = null
    var volume: Float = 0.8f
        set(value) {
            field = value.coerceIn(0f, 1f)
            track?.setVolume(field)
        }
    var duckMusic: Boolean = false

    /** Plays until stopped, reconnecting when the stream drops. It takes no audio focus, so your music keeps playing. */
    fun start(url: () -> String?, onStatus: (String) -> Unit) {
        if (active.getAndSet(true)) return
        if (duckMusic) requestDuckFocus()
        Thread({
            while (active.get()) {
                try { play(url() ?: throw java.io.IOException("Audio needs Wi-Fi to the Gym Monster."), onStatus) }
                catch (e: Exception) { if (active.get()) onStatus(e.message ?: "Audio stopped") }
                if (active.get()) Thread.sleep(2000)
            }
        }, "opengm-passthrough").start()
    }

    private fun play(url: String, onStatus: (String) -> Unit) {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 4000
        conn.readTimeout = 10_000
        try {
            if (conn.responseCode != 200) throw java.io.IOException(if (conn.responseCode == 503) "Start Mirror & Audio in Open GM Helper on the Gym Monster." else "Audio refused (${conn.responseCode}).")
            val rate = conn.getHeaderField("X-Sample-Rate")?.toIntOrNull() ?: 16000
            val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val t = AudioTrack.Builder()
                .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(maxOf(min, rate / 4)).setTransferMode(AudioTrack.MODE_STREAM).build()
            track = t
            t.setVolume(volume)
            t.play()
            onStatus("Playing Gym Monster audio")
            conn.inputStream.use { inp ->
                val buf = ByteArray(4097)
                while (active.get()) {
                    // Whole samples only: an odd byte count would turn everything after it into noise.
                    var n = inp.read(buf, 0, 4096)
                    if (n < 0) break
                    if (n % 2 == 1) { val b = inp.read(); if (b < 0) break; buf[n++] = b.toByte() }
                    // After a network stall, skip old audio instead of falling further behind.
                    if (inp.available() > rate * 2) { inp.skip((inp.available() and 1.inv()).toLong()); continue }
                    t.write(buf, 0, n)
                }
            }
        } finally {
            conn.disconnect()
            track?.let { runCatching { it.stop() }; it.release() }
            track = null
        }
    }

    private fun requestDuckFocus() {
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK).build()
        focusRequest = req
        am.requestAudioFocus(req)
    }

    val isActive: Boolean get() = active.get()

    fun stop() {
        active.set(false)
        focusRequest?.let { am.abandonAudioFocusRequest(it) }
        focusRequest = null
    }
}
