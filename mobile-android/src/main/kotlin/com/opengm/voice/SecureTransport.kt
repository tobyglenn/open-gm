package com.opengm.voice

import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.Socket
import java.net.URL
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager

/** A pin is SHA-256 of the entire DER leaf certificate, not its public key. */
object SecureTransport {
    private val hex64 = Regex("[0-9a-f]{64}")
    private const val UPDATE = "Update Open GM Helper on the Gym Monster and check the address and pairing code."
    fun validPin(value: String) = hex64.matches(value)
    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
    fun digest(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes).hex()
    private fun equal(a: String, b: String) = MessageDigest.isEqual(a.toByteArray(), b.toByteArray())

    fun approvalCode(pin: String, id: String, proofHash: String): String {
        require(validPin(pin) && validPin(proofHash) && id.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        return digest("opengm-manager-v1:$pin:$id:$proofHash".toByteArray()).take(8).uppercase().chunked(4).joinToString(" ")
    }

    fun verifyHelper(message: JSONObject, port: Int, token: String): String {
        val tlsPort = port + 1
        val pin = message.opt("pin") as? String ?: throw IOException(UPDATE)
        val proof = message.opt("proof") as? String ?: throw IOException(UPDATE)
        if (port !in 1..65534 || !AddressPolicy.secret(token) || message.opt("version") != 1 ||
            message.opt("port") != tlsPort || !validPin(pin) || !validPin(proof)) throw IOException(UPDATE)
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(token.toByteArray(), "HmacSHA256")) }
        val expected = mac.doFinal("opengm-helper-v1:$pin:$tlsPort".toByteArray()).hex()
        if (!equal(proof, expected)) throw IOException(UPDATE)
        return pin
    }

    /** A single bounded, anonymous HTTP exchange. No HTTP client cookie jar,
     * credentials, automatic authentication, proxy, redirect or request body. */
    private fun discover(host: String, port: Int, token: String, current: () -> Boolean): String {
        checkCurrent(current)
        if (!AddressPolicy.local(host) || port !in 1..65534 || !AddressPolicy.secret(token)) throw IOException(UPDATE)
        val data = try {
            Socket(Proxy.NO_PROXY).use { socket ->
                socket.connect(InetSocketAddress(host.removeSurrounding("[", "]"), port), 2000)
                socket.soTimeout = 2000
                checkCurrent(current)
                socket.getOutputStream().write(("GET /opengm-tls HTTP/1.1\r\nHost: $host:$port\r\n" +
                    "Connection: close\r\nAccept: application/json\r\n\r\n").toByteArray(Charsets.US_ASCII))
                val input = BufferedInputStream(socket.getInputStream())
                val end = System.nanoTime() + 2_000_000_000L
                var remaining = 8192
                fun line(): String {
                    val buf = StringBuilder()
                    while (--remaining >= 0 && System.nanoTime() < end && current()) {
                        val c = input.read()
                        if (c < 0) break
                        if (c == 10) return buf.toString().removeSuffix("\r")
                        buf.append(c.toChar())
                    }
                    throw IOException(UPDATE)
                }
                if (!line().matches(Regex("HTTP/1\\.[01] 200(?: .*)?"))) throw IOException(UPDATE)
                var size: Int? = null
                while (true) {
                    val header = line()
                    if (header.isEmpty()) break
                    when (header.substringBefore(':').trim().lowercase()) {
                        "content-length" -> {
                            if (size != null) throw IOException(UPDATE)
                            size = header.substringAfter(':').trim().toIntOrNull() ?: throw IOException(UPDATE)
                        }
                        "transfer-encoding" -> throw IOException(UPDATE)
                    }
                }
                val count = size?.takeIf { it in 1..4096 } ?: throw IOException(UPDATE)
                val bytes = ByteArray(count)
                var offset = 0
                while (offset < count) {
                    if (System.nanoTime() >= end || !current()) throw IOException(UPDATE)
                    val read = input.read(bytes, offset, count - offset)
                    if (read < 1) throw IOException(UPDATE)
                    offset += read
                }
                JSONObject(String(bytes, Charsets.UTF_8))
            }
        } catch (_: Exception) {
            checkCurrent(current)
            throw IOException(UPDATE)
        }
        checkCurrent(current)
        return verifyHelper(data, port, token)
    }

    private class LeafTrust(private val pin: String) : X509TrustManager {
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            throw CertificateException("Client certificates are not accepted.")
        }
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            val leaf = chain?.firstOrNull() ?: throw CertificateException("Missing server certificate.")
            leaf.checkValidity()
            if (!equal(digest(leaf.encoded), pin)) throw CertificateException("The certificate changed. Pair again.")
        }
    }

    /** Holding the same socket factory and hostname verifier lets Android
     * reuse verified HTTP/1.1 connections. No tokens enter the TLS cache. */
    private class PinnedOrigin(private val host: String, private val pin: String) {
        val sockets = SSLContext.getInstance("TLS").apply {
            init(null, arrayOf(LeafTrust(pin)), null)
        }.socketFactory
        val names = HostnameVerifier { name, session ->
            name.removeSurrounding("[", "]").equals(host.removeSurrounding("[", "]"), true) &&
                runCatching { equal(digest(session.peerCertificates.first().encoded), pin) }.getOrDefault(false)
        }
    }

    private val origins = object : LinkedHashMap<Triple<String, Int, String>, PinnedOrigin>(8, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Triple<String, Int, String>, PinnedOrigin>?) = size > 8
    }

    private fun pinned(target: URL, pin: String): PinnedOrigin {
        val key = Triple(target.host, target.port, pin)
        synchronized(origins) { origins[key]?.let { return it } }
        val origin = PinnedOrigin(target.host, pin)
        return synchronized(origins) { origins.getOrPut(key) { origin } }
    }

    /** The platform trust store and normal DNS checks remain in force for an
     * unpinned public manager. Each pinned origin has its own TLS context. */
    fun https(url: String, pin: String): HttpsURLConnection {
        if (!AddressPolicy.request(url) || pin.isNotEmpty() && !validPin(pin)) throw IOException("Check the HTTPS address and certificate.")
        val target = URL(url)
        val connection = target.openConnection(Proxy.NO_PROXY) as HttpsURLConnection
        if (pin.isNotEmpty()) {
            val origin = pinned(target, pin)
            connection.sslSocketFactory = origin.sockets
            connection.hostnameVerifier = origin.names
        }
        return connection.apply {
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = 4000
            readTimeout = 60_000
        }
    }

    /** One immutable host, port and code per route. A new pairing gets its
     * own proof. Never hold a lock over network I/O or block a Stop request. */
    class Helper(private val host: String, private val port: Int, private val token: String, private val encrypted: Boolean) {
        @Volatile private var verifiedPin: String? = null
        @Volatile private var closed = false
        private val active = mutableSetOf<HttpURLConnection>()
        fun invalidate() { verifiedPin = null }

        fun release(conn: HttpURLConnection, consumed: Boolean = false) {
            synchronized(active) { active.remove(conn) }
            if (!consumed || closed) conn.disconnect()
        }

        fun close() {
            closed = true
            invalidate()
            val pending = synchronized(active) { active.toList().also { active.clear() } }
            // A stream may be blocked in read. Don't block the main thread on socket shutdown.
            if (pending.isNotEmpty()) Thread({
                pending.forEach { runCatching { it.disconnect() } }
            }, "opengm-close-helper").start()
        }

        fun open(path: String, timeout: Int, current: () -> Boolean): HttpURLConnection {
            val valid = { !closed && current() }
            checkCurrent(valid)
            if (!path.matches(Regex("/[a-zA-Z0-9._/-]+")) || ".." in path || "//" in path ||
                !AddressPolicy.local(host) || port !in 1..65534 || !AddressPolicy.secret(token))
                throw IOException("Invalid local helper request.")
            // The choice belongs to the immutable pairing. Never try HTTP after a TLS failure.
            val conn = if (encrypted) {
                val pin = verifiedPin ?: discover(host, port, token, valid).also {
                    checkCurrent(valid)
                    verifiedPin = it
                }
                https("https://$host:${port + 1}$path", pin)
            } else {
                URL("http://$host:$port$path").openConnection(Proxy.NO_PROXY) as HttpURLConnection
            }
            conn.apply {
                instanceFollowRedirects = false
                useCaches = false
                connectTimeout = 2000
                readTimeout = timeout
                setRequestProperty("X-GM-Token", token)
            }
            synchronized(active) { checkCurrent(valid); active.add(conn) }
            return conn
        }
    }
}

/** Each stream uses the same immutable Wi-Fi choice and credential as control requests. */
class StreamEndpoint(private val helper: SecureTransport.Helper, private val path: String, private val active: () -> Boolean) {
    fun open(current: () -> Boolean): HttpURLConnection = helper.open(path, 10_000) { active() && current() }
    fun close(connection: HttpURLConnection) = helper.release(connection)
}
