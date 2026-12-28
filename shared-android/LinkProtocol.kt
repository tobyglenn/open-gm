package com.opengm.link

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.UUID
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Bluetooth LE link between a phone and the helper, compiled into both APKs (Swift twin: LinkProtocol.swift).
 *
 * Each message is JSON, split into packets of [flags, payload] where flag 1 marks the first and 2 the last packet.
 * The helper hands out a random nonce per connection; every request carries a growing id and
 * HMAC-SHA256(token, nonce + "|" + id + "|" + method + "|" + path + "|" + body), so the pairing token is
 * never sent over the air and a captured request cannot be replayed.
 */
object LinkProtocol {
    // The v2 service requires OS-level encrypted GATT. Never select the original plaintext service.
    val SERVICE: UUID = UUID.fromString("8f0e6a20-6d1c-4c1b-9b1e-0f6a4f50474d")
    val NONCE: UUID = UUID.fromString("8f0e6a11-6d1c-4c1b-9b1e-0f6a4f50474d")
    val REQUEST: UUID = UUID.fromString("8f0e6a12-6d1c-4c1b-9b1e-0f6a4f50474d")
    val RESPONSE: UUID = UUID.fromString("8f0e6a13-6d1c-4c1b-9b1e-0f6a4f50474d")
    val CLIENT_CONFIG: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    const val MAX_MESSAGE = 256 * 1024

    fun sign(token: String, nonce: String, id: Long, method: String, path: String, body: String): String {
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(token.toByteArray(), "HmacSHA256")) }
        return mac.doFinal("$nonce|$id|$method|$path|$body".toByteArray()).joinToString("") { "%02x".format(it) }
    }

    fun request(token: String, nonce: String, id: Long, method: String, path: String, body: String): ByteArray =
        JSONObject().put("id", id).put("method", method).put("path", path).put("body", body)
            .put("mac", sign(token, nonce, id, method, path, body)).toString().toByteArray()

    /** Returns the request if it is genuine and newer than [lastId], otherwise null. */
    fun open(token: String, nonce: String, lastId: Long, raw: ByteArray): JSONObject? {
        val o = runCatching { JSONObject(String(raw)) }.getOrNull() ?: return null
        val id = o.optLong("id", -1)
        val want = sign(token, nonce, id, o.optString("method"), o.optString("path"), o.optString("body"))
        val ok = token.isNotEmpty() && id > lastId && MessageDigest.isEqual(want.toByteArray(), o.optString("mac").toByteArray())
        return if (ok) o else null
    }

    fun split(message: ByteArray, packetSize: Int): List<ByteArray> {
        // Bluetooth values may not be longer than 512 bytes, however large the negotiated packet is.
        val room = (minOf(packetSize, 512) - 1).coerceAtLeast(1)
        val count = maxOf(1, (message.size + room - 1) / room)
        return List(count) { i ->
            val part = message.copyOfRange(i * room, minOf(message.size, (i + 1) * room))
            val flags = (if (i == 0) 1 else 0) or (if (i == count - 1) 2 else 0)
            byteArrayOf(flags.toByte()) + part
        }
    }

    class Assembler {
        private val buf = ByteArrayOutputStream()
        private var open = false

        /** Returns the whole message once its last packet arrives. */
        fun add(packet: ByteArray): ByteArray? {
            if (packet.isEmpty()) return null
            val flags = packet[0].toInt()
            if (flags and 1 != 0) { buf.reset(); open = true }
            if (!open) return null
            if (buf.size() + packet.size > MAX_MESSAGE) { open = false; buf.reset(); return null }
            buf.write(packet, 1, packet.size - 1)
            if (flags and 2 == 0) return null
            open = false
            return buf.toByteArray()
        }
    }
}
