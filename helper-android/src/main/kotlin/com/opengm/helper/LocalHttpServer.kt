package com.opengm.helper

import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class LocalHttpServer(private val api: HelperApi, private val port: Int = PORT) {
    private val running = AtomicBoolean(false)
    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var discovery: ServerSocket? = null
    private val clients = ConcurrentHashMap.newKeySet<Socket>()
    private val pool = ThreadPoolExecutor(0, 24, 30L, TimeUnit.SECONDS, SynchronousQueue())

    @Volatile private var identity: HelperTls? = null

    fun closeOriginalConnections() {
        clients.filter { it !is javax.net.ssl.SSLSocket }.forEach { runCatching { it.close() } }
    }

    fun start(onStatus: (String?) -> Unit) {
        if (running.getAndSet(true)) return
        // A Keystore failure must not interrupt an original connection. Discovery
        // only advertises a bound TLS socket and never returns a plaintext target.
        pool.execute {
            while (running.get()) {
                try {
                    ServerSocket().use { original ->
                        original.reuseAddress = true
                        original.bind(InetSocketAddress("0.0.0.0", port))
                        discovery = original
                        if (!running.get()) return@execute
                        onStatus(null)
                        pool.execute tlsLoop@{
                            while (running.get() && !original.isClosed) {
                                try {
                                    val tls = HelperTls.load()
                                    tls.listener().use { control ->
                                        control.reuseAddress = true
                                        control.bind(InetSocketAddress("0.0.0.0", port + 1))
                                        serverSocket = control
                                        if (!running.get() || original.isClosed) return@tlsLoop
                                        identity = tls
                                        onStatus(null)
                                        serve(control)
                                    }
                                } catch (e: Exception) {
                                    if (!running.get()) break
                                    onStatus("Encrypted Wi-Fi unavailable: ${e.javaClass.simpleName}")
                                } finally { identity = null }
                                try { Thread.sleep(5000) } catch (_: InterruptedException) { break }
                            }
                        }
                        try { serve(original) } finally { runCatching { serverSocket?.close() } }
                    }
                } catch (e: Exception) {
                    if (!running.get()) break
                    onStatus("Wi-Fi unavailable on $port: ${e.javaClass.simpleName}")
                    try { Thread.sleep(5000) } catch (_: InterruptedException) { break }
                }
            }
        }
    }

    private fun serve(listener: ServerSocket) {
        while (running.get() && !listener.isClosed) {
            val socket = runCatching { listener.accept() }.getOrNull() ?: break
            clients.add(socket)
            val work = Runnable {
                try {
                    runCatching { handleClient(socket) }.onFailure {
                        if (it is javax.net.ssl.SSLHandshakeException)
                            android.util.Log.w("OpenGM-TLS", "Secure connection failed: " + it.cause?.javaClass?.simpleName)
                    }
                }
                finally {
                    clients.remove(socket)
                    runCatching { socket.close() }
                }
            }
            runCatching { pool.execute(work) }.onFailure {
                clients.remove(socket)
                runCatching { socket.close() }
            }
        }
    }

    fun stop() {
        running.set(false)
        runCatching { serverSocket?.close() }
        runCatching { discovery?.close() }
        clients.forEach { runCatching { it.close() } }
        pool.shutdownNow()
    }

    private fun handleClient(s: Socket) {
        s.tcpNoDelay = true
        val original = s !is javax.net.ssl.SSLSocket
        s.soTimeout = 10000
        val input = BufferedInputStream(s.getInputStream())
        val out = BufferedOutputStream(s.getOutputStream())
        while (running.get()) {
            val headerBytes = readUntilHeadersEnd(input) ?: return
            val lines = headerBytes.toString(Charsets.UTF_8).split("\r\n")
            val parts = lines.first().split(" ")
            if (parts.size != 3 || parts[2] !in setOf("HTTP/1.0", "HTTP/1.1")) return
            val method = parts[0].uppercase()
            val path = parts[1]
            if (original && method == "GET" && path == "/opengm-tls") {
                val tls = identity ?: return sendJson(out, 503, JSONObject().put("error", "tls_unavailable"))
                return sendJson(out, 200, tls.descriptor(HelperState.pairingToken, port + 1))
            }
            if (original && HelperState.encryptedOnly)
                return sendJson(out, 404, JSONObject().put("error", "secure_connection_required"))
            val headers = mutableMapOf<String, String>()
            for (line in lines.drop(1)) {
                if (line.isEmpty()) continue
                val colon = line.indexOf(':')
                if (colon <= 0) return
                val name = line.substring(0, colon).trim().lowercase()
                if (name in headers && name in setOf("content-length", "x-gm-token", "transfer-encoding")) return
                headers[name] = line.substring(colon + 1).trim()
            }
            if ("transfer-encoding" in headers) return sendJson(out, 400, JSONObject().put("error", "content_length_required"))
            val length = (headers["content-length"] ?: "0").toIntOrNull() ?: -1
            if (length !in 0..2_000_000) return sendJson(out, 413, JSONObject().put("ok", false).put("error", "too_large"))
            val keep = parts[2] == "HTTP/1.1" && headers["connection"]?.lowercase()?.contains("close") != true
            val token = headers["x-gm-token"].orEmpty()
            val health = method == "GET" && path == "/health"
            if (!health && (token.isEmpty() || !MessageDigest.isEqual(token.toByteArray(), HelperState.pairingToken.toByteArray()))) {
                return sendJson(out, 401, JSONObject().put("ok", false).put("error", "unauthorized").put("detail", "Wrong pairing token."))
            }
            val payload = readExact(input, length)
                ?: return sendJson(out, 400, JSONObject().put("ok", false).put("error", "incomplete_request"))
            if (original && HelperState.encryptedOnly) return
            if (!health && token != HelperState.pairingToken) return sendJson(out, 401, JSONObject().put("error", "unauthorized"))
            if (method == "GET" && path == "/ws" && headers["upgrade"]?.equals("websocket", ignoreCase = true) == true) {
                return handleWebSocket(out, headers["sec-websocket-key"].orEmpty(), token)
            }
            if (method == "GET" && path == "/mirror.mjpeg") {
                if (!MediaBridge.mirrorActive) return sendJson(out, 503, unavailable("mirror_off"))
                return streamMjpeg(out, token)
            }
            if (method == "GET" && path == "/audio.pcm") {
                if (!MediaBridge.audioActive) return sendJson(out, 503, unavailable("audio_off"))
                return streamPcm(out, token)
            }
            val reply = runCatching { api.handle(method, path, String(payload, Charsets.UTF_8), encrypted = !original) }
                .getOrElse { HelperApi.Reply(500, JSONObject().put("ok", false).put("error", "internal").put("detail", "The helper could not complete this request.")) }
            if (!health && token != HelperState.pairingToken) return
            sendJson(out, reply.status, reply.body, keep)
            if (!keep) return
            s.soTimeout = 75000
        }
    }

    private fun unavailable(code: String) = JSONObject().put("ok", false).put("error", code)
        .put("detail", "Tap Start Mirror & Audio in Open GM Helper on the Gym Monster.")

    private fun handleWebSocket(out: BufferedOutputStream, key: String, token: String) {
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
            while (running.get() && token == HelperState.pairingToken) {
                val msg = queue.poll(5, TimeUnit.SECONDS)
                if (token != HelperState.pairingToken) break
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

    private fun streamMjpeg(out: BufferedOutputStream, token: String) {
        val hdr = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=gmframe\r\nCache-Control: no-cache\r\n\r\n"
        out.write(hdr.toByteArray())
        out.flush()
        var seen = -1L
        MediaBridge.watchers.incrementAndGet()
        try {
            while (running.get() && token == HelperState.pairingToken && MediaBridge.mirrorActive) {
                val (seq, jpeg) = MediaBridge.nextFrame(seen, 2000) ?: continue
                if (token != HelperState.pairingToken) break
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

    private fun streamPcm(out: BufferedOutputStream, token: String) {
        val hdr = "HTTP/1.1 200 OK\r\nContent-Type: audio/L16\r\nX-Sample-Rate: ${MediaBridge.SAMPLE_RATE}\r\nX-Channels: 1\r\nX-Encoding: s16le\r\nCache-Control: no-cache\r\n\r\n"
        out.write(hdr.toByteArray())
        out.flush()
        val queue = LinkedBlockingQueue<ByteArray>(64)
        val listener: (ByteArray) -> Unit = { chunk -> queue.offer(chunk) }
        MediaBridge.addAudioListener(listener)
        try {
            while (running.get() && token == HelperState.pairingToken && MediaBridge.audioActive) {
                val chunk = queue.poll(2, TimeUnit.SECONDS) ?: continue
                if (token != HelperState.pairingToken) break
                out.write(chunk)
                out.flush()
            }
        } catch (_: Exception) {
        } finally {
            MediaBridge.removeAudioListener(listener)
        }
    }

    private fun sendJson(out: BufferedOutputStream, status: Int, body: JSONObject, keep: Boolean = false) {
        val bytes = body.toString().toByteArray(Charsets.UTF_8)
        val reason = when (status) { 200 -> "OK"; 400 -> "Bad Request"; 401 -> "Unauthorized"; 404 -> "Not Found"; 409 -> "Conflict"; 503 -> "Unavailable"; else -> "Error" }
        val hdr = "HTTP/1.1 $status $reason\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nContent-Length: ${bytes.size}\r\nConnection: ${if (keep) "keep-alive\r\nKeep-Alive: timeout=75" else "close"}\r\n\r\n"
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

    private fun readExact(input: BufferedInputStream, len: Int): ByteArray? {
        val out = ByteArray(len)
        var read = 0
        while (read < len) {
            val n = input.read(out, read, len - read)
            if (n <= 0) return null
            read += n
        }
        return out
    }

    companion object { const val PORT = 8765 }
}
