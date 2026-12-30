package com.opengm.helper

import org.json.JSONObject
import java.util.ArrayDeque
import java.util.Base64
import java.util.UUID

/** One physical USB attachment. No audio goes into diagnostics, logs, storage or /state.
 * A paired client pulls over TLS. Without fresh polls the board stops transmitting. */
internal class StickAudio {
    private data class Frame(val seq: Long, val bytes: ByteArray, val at: Long)
    private val lock = Object()
    @Volatile private var micAt: Long? = null
    @Volatile private var closed = false
    @Volatile private var paused = false
    @Volatile var microphoneBoard = false
        private set
    fun available(now: Long) = !closed && !paused && micAt?.let { now - it in 0..3400L } == true

    private class Lease(val client: String, var until: Long) {
        val session = UUID.randomUUID().toString().replace("-", "").take(16)
        var nextStream = 0L
        var feedback: String? = null
        var latest = -1L
        val samples = ArrayDeque<Frame>()
        // Only timestamps survive after the Mac acknowledges its audio.
        val delivered = LinkedHashMap<Long, Long>()
    }
    private var lease: Lease? = null

    private fun current(now: Long): Lease? {
        if (!available(now) || lease?.let { it.until <= now } == true) lease = null
        return lease
    }

    // A resumed device must advertise MIC again. Keep its hardware role so
    // no queued local commands are accepted in the meantime.
    fun standby(value: Boolean) = synchronized(lock) {
        if (paused == value) return@synchronized
        paused = value
        micAt = null
        lease = null
        lock.notifyAll()
    }

    fun close() = synchronized(lock) {
        closed = true
        lease = null
        lock.notifyAll()
    }

    // Called by the USB reader. Never block USB on a network write.
    fun accept(line: String, now: Long) {
        if (line == "MIC 1") {
            synchronized(lock) {
                microphoneBoard = true
                if (!paused && !closed) micAt = now
            }
            return
        }
        if (!line.startsWith("PCM ")) return
        synchronized(lock) {
            val active = current(now) ?: return
            val fields = line.split(' ', limit = 4)
            if (fields.size != 4 || fields[1] != active.session || fields[3].length != 856) return
            val seq = fields[2].toLongOrNull() ?: return
            if (seq !in 0..0xffffffffL || seq.toString() != fields[2] || seq <= active.latest) return
            val pcm = try { Base64.getDecoder().decode(fields[3]) } catch (_: IllegalArgumentException) { return }
            if (pcm.size != 640) return
            if (seq != active.latest + 1) {
                // No stitching unrelated syllables across dropped frames.
                active.samples.clear()
                active.delivered.clear()
            }
            active.latest = seq
            while (active.samples.size >= 25) active.samples.removeFirst()
            active.samples.addLast(Frame(seq, pcm, now))
            if (active.samples.size >= 5) lock.notifyAll()
        }
    }

    fun control(now: Long): String? = synchronized(lock) {
        val active = current(now) ?: return null
        if (now >= active.nextStream) {
            active.nextStream = now + 500
            return "STREAM ${active.session}\n"
        }
        val text = active.feedback ?: return null
        active.feedback = null
        "RESULT ${active.session} $text\n"
    }

    /** Null means the caller must start a new poll without a session. */
    fun poll(body: JSONObject, clock: () -> Long, waitMs: Long = 100): JSONObject? {
        val client = body.opt("client") as? String ?: return null
        val session = if (body.isNull("session")) null else body.opt("session") as? String ?: return null
        val after = integer(body.opt("after")) ?: return null
        val feedback = if (body.isNull("feedback")) null else body.opt("feedback") as? String ?: return null
        if (!CLIENT.matches(client) || after !in -1L..0xffffffffL ||
            (session == null && (after != -1L || feedback != null)) ||
            (feedback != null && (feedback.length !in 1..60 || feedback.any { it !in ' '..'~' }))) return null
        return synchronized(lock) {
            val now = clock()
            if (!available(now)) return null
            val active = current(now) ?: if (session == null)
                Lease(client, now + LEASE_MS).also { lease = it } else return null
            if (client != active.client || session != null && session != active.session || after > active.latest) return null
            active.until = now + LEASE_MS
            if (feedback != null) active.feedback = feedback
            val frames = active.samples
            while (frames.isNotEmpty() && (frames.first.seq <= after || now - frames.first.at > 500)) frames.removeFirst()
            if (frames.size < 5 && waitMs > 0) lock.wait(waitMs)
            val returning = clock()
            if (current(returning) !== active) return null
            while (frames.isNotEmpty() && returning - frames.first.at > 500) frames.removeFirst()
            val bytes = ByteArray(640 * frames.size)
            val history = active.delivered
            history.entries.removeAll { returning - it.value > MAX_AGE }
            frames.forEachIndexed { i, frame ->
                frame.bytes.copyInto(bytes, i * 640)
                history[frame.seq] = frame.at
            }
            while (history.size > 200) history.remove(history.keys.first())
            JSONObject().put("session", active.session).put("first", frames.peekFirst()?.seq ?: after + 1)
                .put("pcm", Base64.getEncoder().encodeToString(bytes))
        }
    }

    // Check on receipt and immediately before each gesture. A guessed future
    // sequence, expired attachment, missed poll or stalled microphone invalidates it.
    fun permits(body: JSONObject, now: Long): Boolean = synchronized(lock) {
        val active = current(now) ?: return false
        if (body.opt("stick_client") != active.client || body.opt("stick_session") != active.session) return false
        val seq = integer(body.opt("stick_seq")) ?: return false
        val at = active.delivered[seq] ?: return false
        val latest = active.samples.peekLast()?.at ?: active.delivered[active.latest] ?: return false
        now - at in 0..MAX_AGE && now - latest in 0..650L
    }

    companion object {
        private const val LEASE_MS = 2000L
        private const val MAX_AGE = 3500L
        private val CLIENT = Regex("[A-Fa-f0-9]{8}-(?:[A-Fa-f0-9]{4}-){3}[A-Fa-f0-9]{12}")
        private fun integer(value: Any?): Long? = when (value) {
            is Long -> value
            is Int -> value.toLong()
            else -> null
        }
        fun marked(body: JSONObject) = body.has("stick_session") || body.has("stick_client") || body.has("stick_seq")
    }
}
