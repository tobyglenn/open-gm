package com.opengm.helper

import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class LocalHttpServer(private val api: HelperApi, private val port: Int = PORT) {
    private val running = AtomicBoolean(false)
    @Volatile private var serverSocket: ServerSocket? = null
    private val pool = Executors.newCachedThreadPool()

    /** Keeps trying when the port is busy; [onStatus] gets null once listening, or the problem. */
    fun start(onStatus: (String?) -> Unit) {
        if (running.getAndSet(true)) return
        pool.execute {
            while (running.get()) {
                try {
                    ServerSocket().use { ss ->
                        ss.reuseAddress = true
                        ss.bind(InetSocketAddress("0.0.0.0", port))
                        serverSocket = ss
                        onStatus(null)
                        while (running.get()) {
                            val sock = ss.accept()
                            pool.execute { runCatching { handleClient(sock) } }
                        }
                    }
                } catch (e: Exception) {
                    if (!running.get()) break
                    onStatus("Port $port: ${e.message}")
                    try { Thread.sleep(5000) } catch (_: InterruptedException) { break }
                }
            }
        }
    }

    fun stop() {
        running.set(false)
        runCatching { serverSocket?.close() }
        pool.shutdownNow()
    }

    private fun handleClient(socket: Socket) {
        socket.use { s ->
            s.soTimeout = 15000
            val input = BufferedInputStream(s.getInputStream())
            val out = BufferedOutputStream(s.getOutputStream())
            val headerBytes = readUntilHeadersEnd(input) ?: return
            val headerLines = headerBytes.toString(Charsets.UTF_8).split("\r\n")
            if (headerLines.isEmpty()) return
            val parts = headerLines[0].split(" ")
            if (parts.size < 2) return
            val method = parts[0].uppercase()
            val rawTarget = parts[1]
            val qIdx = rawTarget.indexOf('?')
            val path = if (qIdx >= 0) rawTarget.substring(0, qIdx) else rawTarget
            val query = if (qIdx >= 0) parseQuery(rawTarget.substring(qIdx + 1)) else emptyMap()

            val headers = mutableMapOf<String, String>()
            for (i in 1 until headerLines.size) {
                val line = headerLines[i]
                val colon = line.indexOf(':')
                if (colon > 0) {
                    headers[line.substring(0, colon).trim().lowercase()] = line.substring(colon + 1).trim()
                }
            }

            if (method == "GET" && path == "/health") return sendJson(out, 200, api.health())

            // Browsers and media players cannot set headers, so only the streams accept ?token=.
            val stream = path == "/ws" || path == "/mirror.mjpeg" || path == "/audio.pcm"
            val token = headers["x-gm-token"] ?: if (stream) query["token"].orEmpty() else ""
            if (token.isEmpty() || !MessageDigest.isEqual(token.toByteArray(), HelperState.pairingToken.toByteArray())) {
                return sendJson(out, 401, JSONObject().put("ok", false).put("error", "unauthorized").put("detail", "Wrong pairing token."))
            }

            if (path == "/ws" && headers["upgrade"]?.equals("websocket", ignoreCase = true) == true) {
                return handleWebSocket(out, headers["sec-websocket-key"].orEmpty())
            }
            if (method == "GET" && path == "/mirror.mjpeg") {
                if (!MediaBridge.mirrorActive) return sendJson(out, 503, unavailable("mirror_off"))
                return streamMjpeg(out)
            }
            if (method == "GET" && path == "/audio.pcm") {
                if (!MediaBridge.audioActive) return sendJson(out, 503, unavailable("audio_off"))
                return streamPcm(out)
            }

            val length = headers["content-length"]?.toIntOrNull() ?: 0
            if (length !in 0..2_000_000) return sendJson(out, 413, JSONObject().put("ok", false).put("error", "too_large"))
            val reply = runCatching { api.handle(method, path, String(readExact(input, length), Charsets.UTF_8)) }
                .getOrElse { HelperApi.Reply(500, JSONObject().put("ok", false).put("error", "internal").put("detail", it.toString())) }
            sendJson(out, reply.status, reply.body)
        }
    }

    private fun unavailable(code: String) = JSONObject().put("ok", false).put("error", code)
        .put("detail", "Tap Start Mirror & Audio in Open GM Helper on the Gym Monster.")

    private fun handleWebSocket(out: BufferedOutputStream, key: String) {
        val accept = Base64.getEncoder().encodeToString(
            MessageDigest.getInstance("SHA-1").digest((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toByteArray())
        )
        val resp = "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: $accept\r\n\r\n"
        out.write(resp.toByteArray())
        out.flush()
        val queue = LinkedBlockingQueue<String>(32)
        val listener: (JSONObject) -> Unit = { snap -> queue.offer(snap.toString()) }
        HelperState.addListener(listener)
        try {
            sendWsText(out, HelperState.toJson().toString())
            while (running.get()) {
                val msg = queue.poll(5, TimeUnit.SECONDS)
                if (msg != null) sendWsText(out, msg)
                else { out.write(byteArrayOf(0x89.toByte(), 0)); out.flush() }  // ping, so a dead client is noticed
            }
        } catch (_: Exception) {
        } finally {
            HelperState.removeListener(listener)
        }
    }

    private fun sendWsText(out: BufferedOutputStream, text: String) {
        val payload = text.toByteArray(Charsets.UTF_8)
        out.write(0x81)
        when {
            payload.size <= 125 -> out.write(payload.size)
            payload.size <= 65535 -> {
                out.write(126)
                out.write((payload.size shr 8) and 0xFF)
                out.write(payload.size and 0xFF)
            }
            else -> {
                out.write(127)
                for (shift in 56 downTo 0 step 8) out.write(((payload.size.toLong() shr shift) and 0xFF).toInt())
            }
        }
        out.write(payload)
        out.flush()
    }

    private fun streamMjpeg(out: BufferedOutputStream) {
        val hdr = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=gmframe\r\nCache-Control: no-cache\r\n\r\n"
        out.write(hdr.toByteArray())
        out.flush()
        var seen = -1L
        MediaBridge.watchers.incrementAndGet()
        try {
            while (running.get() && MediaBridge.mirrorActive) {
                val (seq, jpeg) = MediaBridge.nextFrame(seen, 2000) ?: continue
                seen = seq
                out.write("--gmframe\r\nContent-Type: image/jpeg\r\nContent-Length: ${jpeg.size}\r\n\r\n".toByteArray())
                out.write(jpeg)
                out.write("\r\n".toByteArray())
                out.flush()
            }
        } finally {
            MediaBridge.watchers.decrementAndGet()
        }
    }

    private fun streamPcm(out: BufferedOutputStream) {
        val hdr = "HTTP/1.1 200 OK\r\nContent-Type: audio/L16\r\nX-Sample-Rate: ${MediaBridge.SAMPLE_RATE}\r\nX-Channels: 1\r\nX-Encoding: s16le\r\nCache-Control: no-cache\r\n\r\n"
        out.write(hdr.toByteArray())
        out.flush()
        val queue = LinkedBlockingQueue<ByteArray>(64)
        val listener: (ByteArray) -> Unit = { chunk -> queue.offer(chunk) }
        MediaBridge.addAudioListener(listener)
        try {
            while (running.get() && MediaBridge.audioActive) {
                val chunk = queue.poll(2, TimeUnit.SECONDS) ?: continue
                out.write(chunk)
                out.flush()
            }
        } catch (_: Exception) {
        } finally {
            MediaBridge.removeAudioListener(listener)
        }
    }

    private fun sendJson(out: BufferedOutputStream, status: Int, body: JSONObject) {
        val bytes = body.toString().toByteArray(Charsets.UTF_8)
        val reason = when (status) { 200 -> "OK"; 400 -> "Bad Request"; 401 -> "Unauthorized"; 404 -> "Not Found"; 503 -> "Unavailable"; else -> "Error" }
        val hdr = "HTTP/1.1 $status $reason\r\nContent-Type: application/json\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n"
        out.write(hdr.toByteArray())
        out.write(bytes)
        out.flush()
    }

    private fun readUntilHeadersEnd(input: BufferedInputStream): ByteArray? {
        val buf = ByteArrayOutputStream()
        var matched = 0
        while (buf.size() < 16384) {
            val b = input.read()
            if (b == -1) return null
            buf.write(b)
            matched = when {
                (matched == 0 || matched == 2) && b == '\r'.code -> matched + 1
                (matched == 1 || matched == 3) && b == '\n'.code -> matched + 1
                b == '\r'.code -> 1
                else -> 0
            }
            if (matched == 4) return buf.toByteArray()
        }
        return null
    }

    private fun readExact(input: BufferedInputStream, len: Int): ByteArray {
        val out = ByteArray(len)
        var read = 0
        while (read < len) {
            val n = input.read(out, read, len - read)
            if (n <= 0) break
            read += n
        }
        return out
    }

    private fun parseQuery(q: String): Map<String, String> = q.split("&").mapNotNull { pair ->
        val idx = pair.indexOf('=')
        if (idx <= 0) null
        else URLDecoder.decode(pair.substring(0, idx), "UTF-8") to URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
    }.toMap()

    companion object { const val PORT = 8765 }
}
