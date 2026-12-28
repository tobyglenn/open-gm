package com.opengm.voice

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Records what the app heard and did, so a missed command can be looked into. Audio is kept only while
 * a session is recording, stays on the phone, and leaves it only when the user shares the zip.
 */
class FieldDebugRecorder(private val outDir: File) {
    @Volatile private var id: String? = null
    private var startedAt = 0L
    private val events = ArrayList<String>()
    private val markers = ArrayList<JSONObject>()
    private var clips = 0

    val isRecording: Boolean get() = id != null
    private fun dir() = File(outDir, "session")

    @Synchronized
    fun start(): String {
        val new = "fd-" + UUID.randomUUID().toString().take(8)
        id = new
        startedAt = System.currentTimeMillis()
        events.clear(); markers.clear(); clips = 0
        dir().deleteRecursively()
        dir().mkdirs()
        logEvent("session_started")
        return new
    }

    @Synchronized
    fun discard() {
        id = null
        events.clear()
        markers.clear()
        clips = 0
        dir().deleteRecursively()
    }

    fun deleteExports() {
        outDir.listFiles()?.filter { it.name.startsWith("field_debug_fd-") && it.extension == "zip" }?.forEach { it.delete() }
    }

    fun hasExports() = outDir.listFiles()?.any { it.name.startsWith("field_debug_fd-") && it.extension == "zip" } == true

    @Synchronized
    fun logEvent(event: String, detail: JSONObject = JSONObject()) {
        if (!isRecording) return
        events += JSONObject().put("offset_ms", System.currentTimeMillis() - startedAt).put("event", event).put("detail", detail).toString()
    }

    /** Saves one utterance as a 16 kHz WAV and returns its name. Keeps the latest 200. */
    @Synchronized
    fun addClip(samples: FloatArray): String? {
        if (!isRecording) return null
        val name = "audio/%04d.wav".format(++clips)
        val f = File(dir(), name)
        f.parentFile!!.mkdirs()
        if (runCatching { f.writeBytes(wav(samples)) }.isFailure) return null
        if (clips > 200) File(dir(), "audio/%04d.wav".format(clips - 200)).delete()
        return name
    }

    /** Flags the most recent utterance as a command that should have worked. */
    @Synchronized
    fun addMarker(label: String = "missed", note: String = "") {
        if (!isRecording) return
        markers += JSONObject().put("offset_ms", System.currentTimeMillis() - startedAt).put("label", label).put("note", note)
            .put("clip", if (clips > 0) "audio/%04d.wav".format(clips) else JSONObject.NULL)
    }

    @Synchronized
    fun stopAndExportZip(info: JSONObject): File? {
        val session = id ?: return null
        val zip = File(outDir, "field_debug_$session.zip")
        val manifest = JSONObject().put("session_id", session).put("started_at_ms", startedAt).put("ended_at_ms", System.currentTimeMillis())
            .put("platform", "android").put("app_version", info.remove("app_version") ?: "unknown")
        for (k in listOf("locale", "wake_word_enabled", "voice_guard_enabled", "connection_mode")) if (info.has(k)) manifest.put(k, info.remove(k))
        ZipOutputStream(FileOutputStream(zip)).use { z ->
            fun add(name: String, data: ByteArray) { z.putNextEntry(ZipEntry(name)); z.write(data); z.closeEntry() }
            add("manifest.json", manifest.toString(2).toByteArray())
            add("device.json", info.toString(2).toByteArray())
            add("pipeline.log", events.joinToString("\n").toByteArray())
            add("markers.json", JSONArray(markers).toString(2).toByteArray())
            File(dir(), "audio").listFiles()?.sorted()?.forEach { add("audio/${it.name}", it.readBytes()) }
        }
        discard()
        return zip
    }

    companion object {
        fun wav(x: FloatArray): ByteArray {
            val b = java.nio.ByteBuffer.allocate(44 + x.size * 2).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            b.put("RIFF".toByteArray()).putInt(36 + x.size * 2).put("WAVEfmt ".toByteArray()).putInt(16).putShort(1).putShort(1)
                .putInt(16000).putInt(32000).putShort(2).putShort(16).put("data".toByteArray()).putInt(x.size * 2)
            for (v in x) b.putShort((v * 32767).toInt().coerceIn(-32768, 32767).toShort())
            return b.array()
        }
    }
}
