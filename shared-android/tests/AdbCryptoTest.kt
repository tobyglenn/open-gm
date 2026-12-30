package com.opengm.adb

import java.math.BigInteger
import java.security.MessageDigest

private var failed = 0
private fun check(ok: Boolean, what: String) { if (!ok) { failed++; System.err.println("FAILED: $what") } }
private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

/** Fixed numbers, no device. The live test covers the real thing. */
fun main() {
    check(hex(EdPoint.BASE.encode()) == "58" + "66".repeat(31), "base point")
    check((EdPoint.BASE * EdPoint.ORDER).encode().contentEquals(EdPoint.ZERO.encode()), "the base point has the right order")
    // RFC 8032, test 1: secret key to public key.
    val h = MessageDigest.getInstance("SHA-512").digest(BigInteger("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", 16).toByteArray().takeLast(32).toByteArray())
    h[0] = (h[0].toInt() and 248).toByte(); h[31] = ((h[31].toInt() and 127) or 64).toByte()
    check(hex((EdPoint.BASE * unlittle(h.copyOf(32))).encode()) == "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "RFC 8032 public key")
    // The two fixed points come from hashing these sentences, so a typing mistake in them cannot hide.
    for ((name, point) in listOf("M" to Spake2.M, "N" to Spake2.N)) {
        var v = MessageDigest.getInstance("SHA-256").digest("edwards25519 point generation seed ($name)".toByteArray())
        while (EdPoint.decode(v) == null) v = MessageDigest.getInstance("SHA-256").digest(v)
        check(v.contentEquals(point.encode()), "SPAKE2 point $name")
    }
    // RFC 5869, test 1.
    val prk = hmac(ByteArray(13) { it.toByte() }, ByteArray(22) { 11 })
    check(hex(hkdfExpand(prk, ByteArray(10) { (0xf0 + it).toByte() }, 42)) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", "RFC 5869 key")
    if (failed > 0) kotlin.system.exitProcess(1)
    println("Wireless debugging numbers are right.")
}
