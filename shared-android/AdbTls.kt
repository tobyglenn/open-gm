package com.opengm.adb

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import java.security.interfaces.RSAPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.MGF1ParameterSpec
import java.security.spec.PSSParameterSpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** The key this app shows to Android's Wireless debugging, with its self-signed certificate. */
class AdbKey(val private: PrivateKey, val certificate: X509Certificate, val name: String) {
    init {
        val rsa = certificate.publicKey as? RSAPublicKey
        require(rsa != null && rsa.modulus.bitLength() == 2048) { "Wireless debugging needs a 2048-bit RSA key." }
    }

    /** The public key as adb writes it: Android's own binary layout in Base64, then a name. */
    fun line(): String {
        val rsa = certificate.publicKey as RSAPublicKey
        val n = rsa.modulus
        val word = BigInteger.ONE.shiftLeft(32)
        val b = ByteBuffer.allocate(524).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        b.putInt(64).putInt(word.subtract(n.modInverse(word)).toInt())
        b.put(little(n, 256)).put(little(BigInteger.ONE.shiftLeft(4096).mod(n), 256)).putInt(rsa.publicExponent.toInt())
        return java.util.Base64.getEncoder().encodeToString(b.array()) + " " + name
    }

    internal fun sign(data: ByteArray): ByteArray {
        // Android's key store and a desktop Java name the same signature differently.
        val s = try { Signature.getInstance("SHA256withRSA/PSS").apply { initSign(private) } }
        catch (_: java.security.GeneralSecurityException) {
            Signature.getInstance("RSASSA-PSS").apply {
                setParameter(PSSParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA256, 32, 1)); initSign(private)
            }
        }
        return s.run { update(data); sign() }
    }
}

internal fun little(v: BigInteger, size: Int): ByteArray {
    val big = v.toByteArray()
    return ByteArray(size) { i -> if (i < big.size) big[big.size - 1 - i] else 0 }
}
internal fun unlittle(b: ByteArray) = BigInteger(1, b.reversedArray())
internal fun sha256(vararg parts: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").run { parts.forEach { update(it) }; digest() }
internal fun hmac(key: ByteArray, data: ByteArray): ByteArray =
    Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(if (key.isEmpty()) ByteArray(32) else key, "HmacSHA256")); doFinal(data) }
internal fun hkdfExpand(key: ByteArray, info: ByteArray, size: Int): ByteArray {
    var last = ByteArray(0)
    val out = ByteArrayOutputStream()
    var n = 1
    while (out.size() < size) { last = hmac(key, last + info + byteArrayOf(n++.toByte())); out.write(last) }
    return out.toByteArray().copyOf(size)
}

/** Android refused the certificate, which means this app is not among its paired devices. */
class NotPairedException : IOException("The Gym Monster does not know this device. Pair it with a code first.")

/**
 * The part of TLS 1.3 (RFC 8446) that Android's debugging service speaks. Pairing mixes in a secret taken from the TLS
 * session, and Android gives apps no way to read it from its own TLS. One cipher and one curve, client side only.
 *
 * The server's certificate is NOT checked, as in adb itself: there is nothing to check it against. While pairing, the
 * six-digit code proves both sides, because it is combined with that session secret. Use this for nothing else.
 */
class AdbTls(input: InputStream, private val output: OutputStream, private val key: AdbKey) {
    private class Keys(secret: ByteArray) {
        val key = SecretKeySpec(label(secret, "key", ByteArray(0), 16), "AES")
        val iv = label(secret, "iv", ByteArray(0), 12)
        var count = 0L
        fun crypt(mode: Int, data: ByteArray, header: ByteArray): ByteArray {
            val nonce = iv.copyOf()
            for (i in 0..7) nonce[11 - i] = (nonce[11 - i].toInt() xor (count ushr (8 * i)).toInt()).toByte()
            count++
            return Cipher.getInstance("AES/GCM/NoPadding").run { init(mode, key, GCMParameterSpec(128, nonce)); updateAAD(header); doFinal(data) }
        }
    }

    private val inp = DataInputStream(input.buffered(20_000))
    private val transcript = ByteArrayOutputStream()
    private var reading: Keys? = null
    private var writing: Keys? = null
    private var handshake = ByteArray(0)   // handshake bytes not yet used
    private var ready = ByteArray(0)
    private var at = 0
    private val exporter: ByteArray

    init {
        val pair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val mine = (pair.public as ECPublicKey).w.let { byteArrayOf(4) + big(it.affineX) + big(it.affineY) }
        val random = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val extensions = extension(43, byteArrayOf(2, 3, 4)) + extension(10, u16(2) + u16(23)) +
            extension(13, u16(6) + u16(0x0804) + u16(0x0403) + u16(0x0805)) +
            extension(51, block16(u16(23) + block16(mine)))
        sendHandshake(1, u16(0x0303) + random + byteArrayOf(0) + block16(u16(0x1301)) + byteArrayOf(1, 0) + block16(extensions))

        val hello = ByteBuffer.wrap(nextHandshake(2))
        hello.position(2)
        val serverRandom = ByteArray(32).also { hello.get(it) }
        if (serverRandom.contentEquals(RETRY)) throw IOException("The Gym Monster asked for a kind of encryption this app does not have.")
        hello.position(hello.position() + 1 + (hello.get(hello.position()).toInt() and 255))
        if (hello.short.toInt() != 0x1301) throw IOException("Unexpected cipher.")
        hello.get(); hello.short
        var theirs: ByteArray? = null
        var version = 0
        while (hello.remaining() >= 4) {
            val type = hello.short.toInt()
            val body = ByteArray(hello.short.toInt() and 0xffff).also { hello.get(it) }
            if (type == 43) version = (body[0].toInt() and 255 shl 8) or (body[1].toInt() and 255)
            if (type == 51) theirs = body.copyOfRange(4, body.size)
        }
        val point = theirs
        if (version != 0x0304 || point == null || point.size != 65 || point[0].toInt() != 4) throw IOException("The Gym Monster did not agree on TLS 1.3.")
        val curve = AlgorithmParameters.getInstance("EC").apply { init(ECGenParameterSpec("secp256r1")) }.getParameterSpec(ECParameterSpec::class.java)
        val peer = KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(BigInteger(1, point.copyOfRange(1, 33)), BigInteger(1, point.copyOfRange(33, 65))), curve))
        val shared = KeyAgreement.getInstance("ECDH").run { init(pair.private); doPhase(peer, true); generateSecret() }

        val empty = sha256()
        val early = hmac(ByteArray(32), ByteArray(32))
        val secret = hmac(label(early, "derived", empty, 32), shared)
        val client = label(secret, "c hs traffic", hash(), 32)
        val server = label(secret, "s hs traffic", hash(), 32)
        reading = Keys(server)

        nextHandshake(8)
        var asked: ByteArray? = null
        while (true) {
            val before = hash()
            val (type, body) = anyHandshake()
            when (type) {
                13 -> asked = body.copyOfRange(1, 1 + (body[0].toInt() and 255))
                11, 15 -> {}
                20 -> {
                    if (!MessageDigest.isEqual(body, hmac(label(server, "finished", ByteArray(0), 32), before))) throw IOException("The encrypted connection could not be checked.")
                    break
                }
                else -> throw IOException("Unexpected TLS message $type.")
            }
        }
        val master = hmac(label(secret, "derived", empty, 32), ByteArray(32))
        val whole = hash()
        val clientApp = label(master, "c ap traffic", whole, 32)
        val serverApp = label(master, "s ap traffic", whole, 32)
        exporter = label(master, "exp master", whole, 32)

        writing = Keys(client)
        asked?.let { context ->
            val cert = key.certificate.encoded
            sendHandshake(11, byteArrayOf(context.size.toByte()) + context + block24(block24(cert) + u16(0)))
            val text = ByteArray(64) { 32 } + "TLS 1.3, client CertificateVerify".toByteArray() + byteArrayOf(0) + hash()
            sendHandshake(15, u16(0x0804) + block16(key.sign(text)))
        }
        sendHandshake(20, hmac(label(client, "finished", ByteArray(0), 32), hash()))
        writing = Keys(clientApp)
        reading = Keys(serverApp)
    }

    /** RFC 8446, 7.5, with an empty context. */
    fun export(name: ByteArray, size: Int): ByteArray =
        label(label(exporter, name, sha256(), 32), "exporter", sha256(), size)

    @Synchronized fun write(data: ByteArray, from: Int = 0, size: Int = data.size) {
        var p = from
        val end = from + size
        while (p < end) { val n = minOf(16_384, end - p); record(23, data.copyOfRange(p, p + n)); p += n }
        output.flush()
    }

    fun readFully(size: Int): ByteArray {
        val out = ByteArray(size)
        var p = 0
        while (p < size) {
            while (at == ready.size) {
                val (type, body) = nextRecord()
                when (type) {
                    23 -> { ready = body; at = 0 }
                    22 -> if (body.isEmpty() || body[0].toInt() != 4) throw IOException("Unexpected TLS message.")  // 4: a session ticket, not used
                    else -> throw IOException("Unexpected TLS record.")
                }
            }
            val n = minOf(size - p, ready.size - at)
            System.arraycopy(ready, at, out, p, n)
            at += n; p += n
        }
        return out
    }

    private fun hash() = sha256(transcript.toByteArray())

    private fun sendHandshake(type: Int, body: ByteArray) {
        val m = byteArrayOf(type.toByte()) + block24(body)
        transcript.write(m)
        record(22, m)
        output.flush()
    }

    private fun record(type: Int, body: ByteArray) {
        val k = writing
        if (k == null) { output.write(byteArrayOf(type.toByte(), 3, 1) + block16(body)); return }
        val inner = body + byteArrayOf(type.toByte())
        val head = byteArrayOf(23, 3, 3) + u16(inner.size + 16)
        output.write(head + k.crypt(Cipher.ENCRYPT_MODE, inner, head))
    }

    private fun nextRecord(): Pair<Int, ByteArray> {
        while (true) {
            val head = ByteArray(5).also { inp.readFully(it) }
            val size = (head[3].toInt() and 255 shl 8) or (head[4].toInt() and 255)
            if (size > 16_640) throw IOException("The answer was not encrypted as expected.")
            var body = ByteArray(size).also { inp.readFully(it) }
            var type = head[0].toInt()
            if (type == 20) continue  // sent only to please old network equipment
            val k = reading
            if (k != null && type == 23) {
                body = k.crypt(Cipher.DECRYPT_MODE, body, head)
                val end = body.indexOfLast { it.toInt() != 0 }
                if (end < 0) throw IOException("Empty TLS record.")
                type = body[end].toInt()
                body = body.copyOf(end)
            } else if (k != null && type != 21) throw IOException("The answer was not encrypted.")
            if (type == 21) {
                val code = if (body.size > 1) body[1].toInt() and 255 else 0
                if (code in 41..49 || code == 116) throw NotPairedException()
                throw IOException(if (code == 0) "The Gym Monster closed the connection." else "The Gym Monster refused the connection ($code).")
            }
            return type to body
        }
    }

    private fun anyHandshake(): Pair<Int, ByteArray> {
        fun size() = 4 + ((handshake[1].toInt() and 255 shl 16) or (handshake[2].toInt() and 255 shl 8) or (handshake[3].toInt() and 255))
        while (handshake.size < 4 || handshake.size < size()) {
            val (type, body) = nextRecord()
            if (type != 22) throw IOException("Unexpected TLS record.")
            handshake += body
            if (handshake.size > 200_000) throw IOException("The answer is too long.")
        }
        val n = size()
        val m = handshake.copyOf(n)
        handshake = handshake.copyOfRange(n, handshake.size)
        transcript.write(m)
        return m[0].toInt() to m.copyOfRange(4, n)
    }
    private fun nextHandshake(wanted: Int): ByteArray = anyHandshake().let { (type, body) ->
        if (type != wanted) throw IOException("Unexpected TLS message $type.")
        body
    }

    private companion object {
        val RETRY = BigInteger("cf21ad74e59a6111be1d8c021e65b891c2a211167abb8c5e079e09e2c8a8339c", 16).toByteArray().takeLast(32).toByteArray()
        fun u16(v: Int) = byteArrayOf((v shr 8).toByte(), v.toByte())
        fun block16(b: ByteArray) = u16(b.size) + b
        fun block24(b: ByteArray) = byteArrayOf((b.size shr 16).toByte(), (b.size shr 8).toByte(), b.size.toByte()) + b
        fun extension(type: Int, b: ByteArray) = u16(type) + block16(b)
        fun big(v: BigInteger): ByteArray = little(v, 32).reversedArray()
        fun label(secret: ByteArray, name: String, context: ByteArray, size: Int) = label(secret, name.toByteArray(), context, size)
        fun label(secret: ByteArray, name: ByteArray, context: ByteArray, size: Int): ByteArray {
            val full = "tls13 ".toByteArray() + name
            return hkdfExpand(secret, u16(size) + byteArrayOf(full.size.toByte()) + full + byteArrayOf(context.size.toByte()) + context, size)
        }
    }
}
