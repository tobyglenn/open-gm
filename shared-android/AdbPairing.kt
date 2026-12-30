package com.opengm.adb

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.math.BigInteger
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Points on edwards25519, only as much as the pairing exchange needs. Used once per code, so speed does not matter. */
internal class EdPoint(private val x: BigInteger, private val y: BigInteger, private val z: BigInteger, private val t: BigInteger) {
    operator fun plus(o: EdPoint): EdPoint {
        val a = ((y - x) * (o.y - o.x)).mod(P)
        val b = ((y + x) * (o.y + o.x)).mod(P)
        val c = (t * TWO * D * o.t).mod(P)
        val d = (z * TWO * o.z).mod(P)
        val e = b - a; val f = d - c; val g = d + c; val h = b + a
        return EdPoint((e * f).mod(P), (g * h).mod(P), (f * g).mod(P), (e * h).mod(P))
    }
    operator fun unaryMinus() = EdPoint(x.negate().mod(P), y, z, t.negate().mod(P))
    operator fun times(n: BigInteger): EdPoint {
        var r = ZERO
        for (i in n.bitLength() - 1 downTo 0) { r += r; if (n.testBit(i)) r += this }
        return r
    }
    fun encode(): ByteArray {
        val inv = z.modInverse(P)
        val out = little((y * inv).mod(P), 32)
        if ((x * inv).mod(P).testBit(0)) out[31] = (out[31].toInt() or 0x80).toByte()
        return out
    }

    companion object {
        private val TWO = BigInteger.valueOf(2)
        val P: BigInteger = BigInteger.ONE.shiftLeft(255) - BigInteger.valueOf(19)
        val ORDER: BigInteger = BigInteger.ONE.shiftLeft(252) + BigInteger("27742317777372353535851937790883648493")
        private val D = (BigInteger.valueOf(-121665) * BigInteger.valueOf(121666).modInverse(P)).mod(P)
        private val ROOT = TWO.modPow((P - BigInteger.ONE).shiftRight(2), P)
        val ZERO = EdPoint(BigInteger.ZERO, BigInteger.ONE, BigInteger.ONE, BigInteger.ZERO)
        val BASE by lazy { decode(ByteArray(32) { if (it == 0) 0x58 else 0x66 })!! }

        fun decode(b: ByteArray): EdPoint? {
            if (b.size != 32) return null
            val odd = b[31].toInt() and 0x80 != 0
            val y = unlittle(b.copyOf().also { it[31] = (it[31].toInt() and 0x7f).toByte() })
            if (y >= P) return null
            val yy = (y * y).mod(P)
            val xx = ((yy - BigInteger.ONE) * (D * yy + BigInteger.ONE).modInverse(P)).mod(P)
            var x = xx.modPow((P + BigInteger.valueOf(3)).shiftRight(3), P)
            if ((x * x).mod(P) != xx) x = (x * ROOT).mod(P)
            if ((x * x).mod(P) != xx) return null
            if (x.testBit(0) != odd) x = (P - x).mod(P)
            return EdPoint(x, y, BigInteger.ONE, (x * y).mod(P))
        }
    }
}

/** SPAKE2 as BoringSSL does it, the "Alice" side: both ends prove they know the code without ever sending it. */
internal class Spake2(password: ByteArray, private val me: ByteArray, private val other: ByteArray, seed: ByteArray = ByteArray(64).also { SecureRandom().nextBytes(it) }) {
    private val passwordHash: ByteArray = MessageDigest.getInstance("SHA-512").digest(password)
    // BoringSSL makes this a multiple of eight by adding the group order, and both sides have to do the same.
    private val code = generateSequence(unlittle(passwordHash).mod(EdPoint.ORDER)) { it + EdPoint.ORDER }.first { it.toInt() and 7 == 0 }
    private val secret = unlittle(seed).mod(EdPoint.ORDER).shiftLeft(3)
    val message: ByteArray = (EdPoint.BASE * secret + M * code).encode()

    fun key(theirs: ByteArray): ByteArray {
        val point = EdPoint.decode(theirs) ?: throw IOException("The pairing answer was not valid.")
        val shared = ((point + -(N * code)) * secret).encode()
        val sha = MessageDigest.getInstance("SHA-512")
        for (part in listOf(me, other, message, theirs, shared, passwordHash)) {
            sha.update(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(part.size.toLong()).array())
            sha.update(part)
        }
        return sha.digest()
    }

    companion object {
        private fun hex(s: String) = ByteArray(32) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
        val M by lazy { EdPoint.decode(hex("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e"))!! }
        val N by lazy { EdPoint.decode(hex("10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778"))!! }
    }
}

class WrongCodeException : IOException("The code did not match. It changes each time the box opens, so check it and try again.")

/** Android's "Pair device with pairing code": afterwards the machine accepts [AdbKey] for Wireless debugging. */
object AdbPairing {
    private const val PEER_INFO = 8192

    fun pair(host: String, port: Int, code: String, key: AdbKey, timeoutMs: Int = 15_000) {
        Socket().use { s ->
            s.connect(InetSocketAddress(host, port), timeoutMs)
            s.soTimeout = timeoutMs
            s.tcpNoDelay = true
            val tls = AdbTls(s.getInputStream(), s.getOutputStream(), key)
            val spake = Spake2(code.toByteArray() + tls.export("adb-label\u0000".toByteArray(), 64),
                "adb pair client\u0000".toByteArray(), "adb pair server\u0000".toByteArray())
            tls.write(packet(0, spake.message))
            val aes = SecretKeySpec(hkdfExpand(hmac(ByteArray(32), spake.key(answer(tls, 0))), "adb pairing_auth aes-128-gcm key".toByteArray(), 16), "AES")
            fun crypt(mode: Int, data: ByteArray) =  // each direction uses its counter once, so both are zero
                Cipher.getInstance("AES/GCM/NoPadding").run { init(mode, aes, GCMParameterSpec(128, ByteArray(12))); doFinal(data) }
            tls.write(packet(1, crypt(Cipher.ENCRYPT_MODE, (byteArrayOf(0) + key.line().toByteArray()).copyOf(PEER_INFO))))
            // With a wrong code Android simply hangs up here.
            val reply = try { answer(tls, 1) } catch (e: java.io.EOFException) { throw WrongCodeException() } catch (e: java.net.SocketException) { throw WrongCodeException() }
            try { if (crypt(Cipher.DECRYPT_MODE, reply).size != PEER_INFO) throw IOException("The pairing answer was not valid.") }
            catch (_: AEADBadTagException) { throw WrongCodeException() }
        }
    }

    private fun packet(type: Int, body: ByteArray) = ByteArrayOutputStream().apply {
        write(byteArrayOf(1, type.toByte())); write(ByteBuffer.allocate(4).putInt(body.size).array()); write(body)
    }.toByteArray()

    private fun answer(tls: AdbTls, type: Int): ByteArray {
        val head = ByteBuffer.wrap(tls.readFully(6))
        if (head.get().toInt() != 1 || head.get().toInt() != type) throw IOException("This is not an Android pairing service.")
        val size = head.int
        if (size !in 1..PEER_INFO * 2) throw IOException("The pairing answer was not valid.")
        return tls.readFully(size)
    }
}
