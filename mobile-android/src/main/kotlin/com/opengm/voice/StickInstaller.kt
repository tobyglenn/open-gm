package com.opengm.voice

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.Base64
import java.util.zip.Deflater

/** The USB serial connection to a Stick. Reading returns 0 when nothing arrives in time. */
interface StickPort : AutoCloseable {
    fun read(into: ByteArray, timeoutMs: Int): Int
    fun write(bytes: ByteArray)
}

/** What a flash image says about itself. The same rules as sticks3_setup.py on the Mac. */
object StickSoftware {
    const val FLASH = 8 * 1024 * 1024
    private const val APP = 0x10000
    // Software from before the Stick reported its own number, by the digest in the ESP32 application header.
    private val numbered = mapOf(
        "6c4e2a056a98c70533ff6a429a7fa6f94065fb0dde6f8fe25e924fb0a4ca2c60" to "1.0",
        "421491f6d3cbd40f8cc6b2285089f326e7755b08597fcad3c3c80c972f335589" to "1.1")

    /** An Open GM image for the StickS3's chip, with its bootloader and application in place. */
    fun usable(image: ByteArray) = image.size in APP + 1..FLASH && image[0] == 0xE9.toByte() && image[APP] == 0xE9.toByte() &&
        image[12].toInt() == 9 && image[13].toInt() == 0 && versionOf(image)?.matches(NUMBER) == true

    fun versionOf(flash: ByteArray): String? {
        if (find(flash, "Open GM StickS3\u0000", APP) >= 0) {
            val found = HashSet<String>()
            var at = find(flash, "\nVERSION ", APP)
            while (at >= 0) {
                val start = at + 9
                val end = (start until minOf(start + 9, flash.size)).firstOrNull { flash[it] == 10.toByte() }
                if (end != null) String(flash, start, end - start, Charsets.ISO_8859_1).takeIf { it.matches(NUMBER) }?.let { found += it }
                at = find(flash, "\nVERSION ", start)
            }
            if (found.size == 1) return found.first()
            return numbered[hex(flash.copyOfRange(minOf(APP + 0xB0, flash.size), minOf(APP + 0xD0, flash.size)))] ?: "before 1.0"
        }
        if (flash.size >= APP + 0x70 && String(flash, APP + 0x50, 0x20, Charsets.ISO_8859_1).trimEnd('\u0000') == "micropython") return "M5Stack UiFlow2"
        return null
    }

    /** True when [has] is known to be older than [newest], or too old to say. */
    fun older(has: String?, newest: String?): Boolean {
        val b = newest?.takeIf { it.matches(NUMBER) }?.split(".")?.map { it.toInt() } ?: return false
        val a = has?.takeIf { it.matches(NUMBER) }?.split(".")?.map { it.toInt() } ?: return has != null
        return a[0] < b[0] || a[0] == b[0] && a[1] < b[1]
    }

    private fun find(data: ByteArray, text: String, from: Int): Int {
        val want = text.toByteArray(Charsets.ISO_8859_1)
        var i = from
        while (i <= data.size - want.size) {
            if (data[i] == want[0] && want.indices.all { data[i + it] == want[it] }) return i
            i++
        }
        return -1
    }
    internal fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    private val NUMBER = Regex("[0-9]{1,3}\\.[0-9]{1,3}")
}

/** Reads the lines that a Stick running Open GM sends about itself, and the sound from its microphone. */
class StickReport {
    var version: String? = null; private set
    var battery: Int? = null; private set
    var charging = false; private set
    /** It has said everything once, with or without a version number. */
    var complete = false; private set
    /** The loudest sample of the last sound frame, 0 to 1. */
    var level = 0f; private set
    var frames = 0; private set
    private val line = ByteArrayOutputStream()
    private var skipping = false
    private var guess: String? = null

    /** [each] is told about every line that starts a report ("MIC 1") or carries sound ("PCM"). */
    fun feed(bytes: ByteArray, count: Int, each: (String) -> Unit = {}) {
        for (i in 0 until count) {
            val b = bytes[i]
            if (b == 10.toByte()) {
                if (!skipping) take(String(line.toByteArray(), Charsets.ISO_8859_1).trimEnd('\r'), each)
                line.reset(); skipping = false
            } else if (line.size() >= 1000) { skipping = true } else line.write(b.toInt())
        }
    }

    private fun take(s: String, each: (String) -> Unit) {
        Regex("VERSION ([0-9]{1,3}\\.[0-9]{1,3})").matchEntire(s)?.let { version = it.groupValues[1]; complete = true }
        Regex("BATTERY ([0-9]{1,3}) ([01])").matchEntire(s)?.let { battery = it.groupValues[1].toInt().coerceAtMost(100); charging = it.groupValues[2] == "1" }
        if (s.startsWith("RATE ")) guess = "1.0 or earlier" else if (s.startsWith("LINK ")) guess = "1.1"
        if (s == "MIC 1") { if (version == null && guess != null) { version = guess; complete = true }; each("MIC 1") }
        if (s.startsWith("PCM ")) {
            val pcm = runCatching { Base64.getDecoder().decode(s.substringAfterLast(' ')) }.getOrNull()?.takeIf { it.size == 640 }
            if (pcm != null) {
                val words = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                var peak = 0
                while (words.hasRemaining()) peak = maxOf(peak, Math.abs(words.get().toInt()))
                level = peak / 32768f; frames++
            }
            each("PCM")
        }
    }
}

/** A Stick already running Open GM restarts into its installer when asked while it is idle. */
object StickRestart {
    /** Returns false if it did not take the request, for example because its software is too old. */
    fun toInstaller(port: StickPort, waitMs: Long = 7000, clock: () -> Long = { System.nanoTime() / 1_000_000 }): Boolean {
        val report = StickReport()
        val buffer = ByteArray(4096)
        val start = clock()
        var idle = start
        var ready = false
        while (clock() - start < waitMs && !ready) {
            val n = port.read(buffer, 250)
            report.feed(buffer, n) { if (it == "PCM") idle = clock() else if (clock() - idle > 2100) ready = true }
        }
        if (!ready) return false
        port.write("UPDATE\n".toByteArray())
        // Closing at once would drop the line before the Stick has read it.
        Thread.sleep(500)
        return true
    }
}

/** The small program that Espressif provides to read and write the flash quickly. It runs in the Stick's memory only. */
class FlashLoader(val text: ByteArray, val textStart: Int, val data: ByteArray, val dataStart: Int, val entry: Int) {
    companion object {
        fun parse(json: String) = JSONObject(json).let { j ->
            FlashLoader(Base64.getDecoder().decode(j.getString("text")), j.getLong("text_start").toInt(),
                Base64.getDecoder().decode(j.getString("data")), j.getLong("data_start").toInt(), j.getLong("entry").toInt())
        }
    }
}

/**
 * Puts Open GM on a StickS3 that is in download mode: checks the chip, reads everything on it, saves that, writes the new software
 * and reads it back. Follows Espressif's documented serial protocol. Nothing is written unless every check and the backup succeeded.
 */
class StickInstaller(private val port: StickPort, private val loader: FlashLoader) {
    class Refused(message: String) : IOException(message)
    class Result(val previous: String?, val installed: String?, val wasCurrent: Boolean)
    enum class Step { CHECKING, READING, SAVING, WRITING, VERIFYING }

    /** Set once writing began, so that a failure can say whether the Stick still has working software. */
    var wrote = false; private set

    private val input = ByteArray(16384)
    private var have = 0
    private var at = 0

    fun install(image: ByteArray, save: (ByteArray) -> Unit, step: (Step, Int) -> Unit): Result {
        if (!StickSoftware.usable(image)) throw Refused("The Stick software in this app is damaged. Reinstall Open GM on this phone.")
        step(Step.CHECKING, 0)
        val running = connect()
        checkChip()
        if (!running) { keepAwake(); start() }
        if (flashSize() != 0x17) throw Refused("Couldn't verify the Stick's storage. Nothing changed.")
        check(FLASH_PARAMETERS, words(0, StickSoftware.FLASH, 65536, SECTOR, 256, 0xFFFF))
        val original = read(0, StickSoftware.FLASH) { step(Step.READING, it) }
        // Arduino writes its settings on first start. Everything else has to be the same: bootloader, partitions, OTA choice and app.
        val current = same(original, image, 0, SETTINGS) && same(original, image, SETTINGS_END, image.size)
        if (!current) {
            step(Step.SAVING, 0)
            save(original)
            wrote = true
            write(image) { step(Step.WRITING, it) }
            if (!read(0, image.size) { step(Step.VERIFYING, it) }.contentEquals(image)) throw IOException("The Stick did not keep what was written.")
        }
        runCatching { restart() }
        return Result(StickSoftware.versionOf(original), StickSoftware.versionOf(image), current)
    }

    private fun same(a: ByteArray, b: ByteArray, from: Int, to: Int): Boolean { for (i in from until to) if (a[i] != b[i]) return false; return true }

    // The Stick

    /** Returns true if a loader from an earlier attempt is still running. */
    private fun connect(): Boolean {
        repeat(12) {
            quiet(20)
            send(SYNC, byteArrayOf(7, 7, 0x12, 0x20) + ByteArray(32) { 0x55 })
            val reply = runCatching { answer(SYNC, 250) }.getOrNull()
            if (reply != null) {
                var stub = reply.value == 0
                // The boot program answers a sync eight times.
                while (true) { val f = frame(120) ?: break; if (f.size >= 8 && f[1].toInt() == SYNC) stub = stub && word(f, 4) == 0 }
                return stub
            }
        }
        throw Refused("The Stick did not answer. Hold its side button beside S3 until the green light blinks, then release and try again.")
    }

    private fun checkChip() {
        val info = check(SECURITY_INFO, ByteArray(0), 20).data
        val word3 = register(EFUSE + 0x50)
        val memory = (register(EFUSE + 0x54) ushr 3 and 3) or ((register(EFUSE + 0x58) ushr 19 and 1) shl 2)
        val supported = word(info, 12) == 9 && word(info, 0) and 4 == 0 &&       // an ESP32-S3 that is not locked down
            word3 ushr 21 and 7 == 1 && word3 ushr 27 and 7 == 1 && memory == 1 && // the PICO-1 package with 8 MB of each memory
            register(EFUSE + 0x38) and (1 shl 20) == 0 && register(EFUSE + 0x34) and (7 shl 18) == 0
        if (!supported) throw Refused("This device is protected or isn't a supported StickS3. Nothing changed.")
    }

    /** Over USB the chip's watchdogs keep running and could restart it halfway. */
    private fun keepAwake() {
        set(RTC + 0xB0, WATCHDOG_KEY); set(RTC + 0x98, 0); set(RTC + 0xB0, 0)
        set(RTC + 0xB8, SUPER_WATCHDOG_KEY); set(RTC + 0xB4, register(RTC + 0xB4) or (1 shl 31)); set(RTC + 0xB8, 0)
    }

    private fun start() {
        for ((bytes, address) in listOf(loader.text to loader.textStart, loader.data to loader.dataStart)) {
            val blocks = (bytes.size + RAM_BLOCK - 1) / RAM_BLOCK
            check(MEM_BEGIN, words(bytes.size, blocks, RAM_BLOCK, address))
            for (i in 0 until blocks) block(MEM_DATA, bytes.copyOfRange(i * RAM_BLOCK, minOf(bytes.size, (i + 1) * RAM_BLOCK)), i, 3000)
        }
        send(MEM_END, words(0, loader.entry))
        // The boot program may or may not confirm before the loader takes over and says hello.
        val end = now() + 3000
        while (now() < end) if (frame((end - now()).toInt().coerceAtLeast(1))?.let { String(it, Charsets.ISO_8859_1) } == "OHAI") return
        throw IOException("The Stick did not start its installer.")
    }

    /** The size code from the flash chip's own identification: 0x17 is 8 MB. */
    private fun flashSize(): Int {
        val user = register(SPI + 0x18)
        val command = register(SPI + 0x20)
        set(SPI + 0x28, 23)
        set(SPI + 0x18, (1 shl 31) or (1 shl 28))
        set(SPI + 0x20, (7 shl 28) or 0x9F)
        set(SPI + 0x58, 0)
        set(SPI, 1 shl 18)
        if ((1..10).none { register(SPI) and (1 shl 18) == 0 }) throw IOException("The Stick's storage did not answer.")
        val id = register(SPI + 0x58)
        set(SPI + 0x18, user); set(SPI + 0x20, command)
        return id ushr 16 and 0xFF
    }

    private fun read(from: Int, length: Int, progress: (Int) -> Unit): ByteArray {
        check(READ_FLASH, words(from, length, SECTOR, 64))
        val out = ByteArray(length)
        var got = 0
        while (got < length) {
            val part = frame(5000) ?: throw IOException("The Stick stopped answering.")
            if (part.size > length - got || part.size < SECTOR && got + part.size < length) throw IOException("The Stick sent incomplete data.")
            part.copyInto(out, got); got += part.size
            slip(words(got))
            progress((got * 100L / length).toInt())
        }
        val digest = frame(5000)
        if (digest == null || !digest.contentEquals(MessageDigest.getInstance("MD5").digest(out))) throw IOException("The Stick's data did not match its checksum.")
        return out
    }

    private fun write(image: ByteArray, progress: (Int) -> Unit) {
        val packed = ByteArrayOutputStream().also { out ->
            val d = Deflater(9); d.setInput(image); d.finish()
            val b = ByteArray(65536)
            while (!d.finished()) out.write(b, 0, d.deflate(b))
            d.end()
        }.toByteArray()
        val blocks = (packed.size + FLASH_BLOCK - 1) / FLASH_BLOCK
        check(DEFLATE_BEGIN, words(image.size, blocks, FLASH_BLOCK, 0, 0), 0, 10_000)
        for (i in 0 until blocks) {
            block(DEFLATE_DATA, packed.copyOfRange(i * FLASH_BLOCK, minOf(packed.size, (i + 1) * FLASH_BLOCK)), i, 40_000)
            progress((i + 1) * 100 / blocks)
        }
        // A block is confirmed before it is on the flash, so wait for the last one.
        check(DEFLATE_END, words(1), 0, 40_000)
    }

    /** A chip that came into download mode by its button stays there through a normal reset, so its watchdog restarts it. */
    private fun restart() {
        set(RTC + 0xB0, WATCHDOG_KEY)
        set(RTC + 0x9C, 2000)
        set(RTC + 0x98, (1 shl 31) or (5 shl 28) or (1 shl 8) or 2)
        set(RTC + 0xB0, 0)
        Thread.sleep(500)
    }

    // Commands

    private class Reply(val value: Int, val data: ByteArray)

    private fun register(address: Int) = check(READ_REGISTER, words(address)).value
    private fun set(address: Int, value: Int) { check(WRITE_REGISTER, words(address, value, -1, 0)) }
    private fun block(op: Int, bytes: ByteArray, number: Int, timeoutMs: Int) {
        var sum = 0xEF
        for (b in bytes) sum = sum xor (b.toInt() and 0xFF)
        check(op, words(bytes.size, number, 0, 0) + bytes, 0, timeoutMs, sum)
    }

    private fun check(op: Int, data: ByteArray, answer: Int = 0, timeoutMs: Int = 3000, sum: Int = 0): Reply {
        send(op, data, sum)
        val r = answer(op, timeoutMs)
        if (r.data.size < answer + 2) throw IOException("The Stick refused a step (${op.toString(16)}).")
        if (r.data[answer].toInt() != 0) throw IOException("The Stick refused a step (${op.toString(16)}, ${r.data[answer + 1].toInt() and 0xFF}).")
        return Reply(r.value, r.data.copyOf(answer))
    }

    private fun send(op: Int, data: ByteArray, sum: Int = 0) =
        slip(byteArrayOf(0, op.toByte(), data.size.toByte(), (data.size shr 8).toByte()) + words(sum) + data)

    private fun answer(op: Int, timeoutMs: Int): Reply {
        val end = now() + timeoutMs
        while (now() < end) {
            val f = frame((end - now()).toInt().coerceAtLeast(1)) ?: break
            if (f.size >= 8 && f[0].toInt() == 1 && f[1].toInt() and 0xFF == op) return Reply(word(f, 4), f.copyOfRange(8, f.size))
        }
        throw IOException("The Stick stopped answering.")
    }

    // Framing: every message sits between two C0 bytes

    private fun slip(body: ByteArray) {
        val out = ByteArrayOutputStream(body.size + 64)
        out.write(0xC0)
        for (b in body) when (b) {
            0xC0.toByte() -> { out.write(0xDB); out.write(0xDC) }
            0xDB.toByte() -> { out.write(0xDB); out.write(0xDD) }
            else -> out.write(b.toInt())
        }
        out.write(0xC0)
        port.write(out.toByteArray())
    }

    private fun next(end: Long): Int {
        while (at == have) {
            val left = (end - now()).toInt()
            if (left <= 0) return -1
            have = port.read(input, minOf(left, 1000)).coerceAtLeast(0); at = 0
        }
        return input[at++].toInt() and 0xFF
    }

    private fun frame(timeoutMs: Int): ByteArray? {
        val end = now() + timeoutMs
        val out = ByteArrayOutputStream(4200)
        var inside = false
        while (true) {
            val b = next(end)
            if (b < 0) return null
            if (!inside) { inside = b == 0xC0; continue }   // boot messages may come before a frame
            when (b) {
                0xC0 -> if (out.size() > 0) return out.toByteArray()
                0xDB -> when (next(end)) { 0xDC -> out.write(0xC0); 0xDD -> out.write(0xDB); -1 -> return null; else -> throw IOException("The connection to the Stick is unreliable.") }
                else -> out.write(b)
            }
        }
    }

    private fun quiet(ms: Int) { have = 0; at = 0; while (port.read(input, ms) > 0) { /* drop what is left over */ } }
    private fun now() = System.nanoTime() / 1_000_000
    private fun word(b: ByteArray, i: Int) = ByteBuffer.wrap(b).order(ByteOrder.LITTLE_ENDIAN).getInt(i)
    private fun words(vararg v: Int) = ByteBuffer.allocate(v.size * 4).order(ByteOrder.LITTLE_ENDIAN).apply { v.forEach { putInt(it) } }.array()

    private companion object {
        const val SETTINGS = 0x9000        // the "nvs" region in OpenGMStickS3/partitions.csv
        const val SETTINGS_END = 0xE000
        const val SECTOR = 0x1000
        const val RAM_BLOCK = 0x1800
        const val FLASH_BLOCK = 0x4000
        const val EFUSE = 0x60007000
        const val RTC = 0x60008000
        const val SPI = 0x60002000
        const val WATCHDOG_KEY = 0x50D83AA1
        const val SUPER_WATCHDOG_KEY = 0x8F1D312A.toInt()
        const val MEM_BEGIN = 0x05
        const val MEM_END = 0x06
        const val MEM_DATA = 0x07
        const val SYNC = 0x08
        const val WRITE_REGISTER = 0x09
        const val READ_REGISTER = 0x0A
        const val FLASH_PARAMETERS = 0x0B
        const val DEFLATE_BEGIN = 0x10
        const val DEFLATE_DATA = 0x11
        const val DEFLATE_END = 0x12
        const val SECURITY_INFO = 0x14
        const val READ_FLASH = 0xD2
    }
}
