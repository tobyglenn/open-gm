package com.opengm.adb

import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** One Wireless debugging connection. Runs one thing at a time, which is all that setting up a machine needs. */
class AdbConnection(host: String, port: Int, key: AdbKey, timeoutMs: Int = 10_000) : Closeable {
    class Result(val code: Int, val out: String) { val ok get() = code == 0 }
    private class Message(val command: Int, val arg0: Int, val arg1: Int, val body: ByteArray)

    private val socket = Socket()
    private val tls: AdbTls
    private var maxData = 4096
    private var nextId = 1
    /** What the machine calls itself, such as "device::ro.product.name=…". */
    val banner: String

    init {
        try {
            socket.connect(InetSocketAddress(host, port), timeoutMs)
            socket.soTimeout = timeoutMs
            socket.tcpNoDelay = true
            val out = socket.getOutputStream()
            out.write(message(CNXN, VERSION, MAX, "host::features=shell_v2,cmd".toByteArray()))
            out.flush()
            val plain = DataInputStream(socket.getInputStream())
            val first = read { n -> ByteArray(n).also { plain.readFully(it) } }
            if (first.command != STLS) throw IOException("Use the port on the Wireless debugging page.")
            out.write(message(STLS, STLS_VERSION, 0))
            out.flush()
            tls = AdbTls(plain, out, key)
            val hello = read(tls::readFully)
            if (hello.command != CNXN) throw IOException("The Gym Monster did not accept the connection.")
            maxData = hello.arg1.coerceIn(4096, MAX)
            banner = String(hello.body).trimEnd('\u0000')
        } catch (e: Throwable) { runCatching { socket.close() }; throw e }
    }

    override fun close() { runCatching { socket.close() } }

    /** Runs a command as Android's shell user and waits for it. */
    fun shell(command: String, timeoutMs: Int = 15_000): Result {
        val packets = ByteArrayOutputStream()
        stream("shell,v2,raw:$command", timeoutMs, null) { packets.write(it) }
        val b = ByteBuffer.wrap(packets.toByteArray()).order(ByteOrder.LITTLE_ENDIAN)
        val text = ByteArrayOutputStream()
        var code = -1
        while (b.remaining() >= 5) {
            val id = b.get().toInt()
            val size = b.int
            if (size < 0 || size > b.remaining()) break
            val body = ByteArray(size).also { b.get(it) }
            if (id == 1 || id == 2) text.write(body)
            if (id == 3 && size > 0) code = body[0].toInt() and 255
        }
        return Result(code, text.toString("UTF-8").trim())
    }

    /** Installs or updates an app and keeps its data. The APK is streamed and never stored on the machine. */
    fun install(apk: InputStream, size: Long, progress: (Long) -> Unit = {}): Result {
        val answer = ByteArrayOutputStream()
        var sent = 0L
        stream("exec:cmd package install -r -S $size", 180_000, { buffer -> apk.read(buffer).also { if (it > 0) { sent += it; progress(sent) } } }) { answer.write(it) }
        val out = answer.toString("UTF-8").trim()
        return Result(if (out.lineSequence().any { it.trim() == "Success" }) 0 else 1, out)
    }

    private fun stream(service: String, timeoutMs: Int, source: ((ByteArray) -> Int)?, sink: (ByteArray) -> Unit) {
        val id = nextId++
        socket.soTimeout = timeoutMs
        send(OPEN, id, 0, (service + "\u0000").toByteArray())
        var remote = 0
        val buffer = ByteArray(minOf(maxData, 256 * 1024))
        var more = source != null
        while (true) {
            val m = read(tls::readFully)
            if (m.arg1 != id) continue  // left over from an earlier command
            when (m.command) {
                OKAY -> {
                    remote = m.arg0
                    if (more) {
                        val n = source!!(buffer)
                        if (n > 0) send(WRTE, id, remote, buffer.copyOf(n)) else more = false
                    }
                }
                WRTE -> { sink(m.body); send(OKAY, id, m.arg0) }
                CLSE -> {
                    if (remote == 0) throw IOException("The Gym Monster refused the command.")
                    send(CLSE, id, m.arg0)
                    return
                }
            }
        }
    }

    private fun send(command: Int, arg0: Int, arg1: Int, body: ByteArray = ByteArray(0)) = tls.write(message(command, arg0, arg1, body))

    private fun read(take: (Int) -> ByteArray): Message {
        val h = ByteBuffer.wrap(take(24)).order(ByteOrder.LITTLE_ENDIAN)
        val command = h.int; val a = h.int; val b = h.int; val size = h.int
        h.int
        if (h.int != command.inv() || size !in 0..MAX) throw IOException("This is not Android's Wireless debugging.")
        return Message(command, a, b, if (size == 0) ByteArray(0) else take(size))
    }

    private fun message(command: Int, arg0: Int, arg1: Int, body: ByteArray = ByteArray(0)): ByteArray =
        ByteBuffer.allocate(24 + body.size).order(ByteOrder.LITTLE_ENDIAN).putInt(command).putInt(arg0).putInt(arg1).putInt(body.size)
            .putInt(body.sumOf { it.toInt() and 255 }).putInt(command.inv()).put(body).array()

    private companion object {
        fun word(s: String) = ByteBuffer.wrap(s.toByteArray()).order(ByteOrder.LITTLE_ENDIAN).int
        val CNXN = word("CNXN"); val STLS = word("STLS"); val OPEN = word("OPEN")
        val OKAY = word("OKAY"); val WRTE = word("WRTE"); val CLSE = word("CLSE")
        const val VERSION = 0x01000001
        const val STLS_VERSION = 0x01000000
        const val MAX = 1024 * 1024
    }
}
