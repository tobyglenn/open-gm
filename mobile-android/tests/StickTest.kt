import com.opengm.voice.FlashLoader
import com.opengm.voice.StickInstaller
import com.opengm.voice.StickPort
import com.opengm.voice.StickReport
import com.opengm.voice.StickRestart
import com.opengm.voice.StickSoftware
import java.io.File
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.Base64

/** Installing on a StickS3, against a pretend one that the Mac's own installer accepts too. */
fun runStick(repo: File, port: Int?): Int {
    var checks = 0; var failures = 0
    fun test(ok: Boolean, name: String) { checks++; if (!ok) { failures++; println("FAIL stick: $name") } }
    val image = File(repo, "firmware/sticks3/opengm-sticks3.bin").readBytes()
    val loader = FlashLoader.parse(File(repo, "firmware/sticks3/loader/esp32s3.json").readText())
    val newest = StickSoftware.versionOf(image)

    test(StickSoftware.usable(image), "the packed software is usable")
    test(newest != null && Regex("[0-9]+\\.[0-9]+").matches(newest), "it says its version")
    test(!StickSoftware.usable(image.copyOf(5000)) && !StickSoftware.usable(image.copyOf().also { it[0x10000] = 0 }), "damaged software is refused")
    test(StickSoftware.older("1.3", "1.4") && StickSoftware.older("1.9", "1.10") && StickSoftware.older("before 1.0", "1.4") && StickSoftware.older("1.0 or earlier", "1.4"), "older")
    test(!StickSoftware.older("1.4", "1.4") && !StickSoftware.older("2.0", "1.4") && !StickSoftware.older(null, "1.4") && !StickSoftware.older("1.0", null), "not older")

    // What a running Stick says about itself, arriving in pieces
    StickReport().let { r ->
        val text = "noise\r\nRATE 1\r\nLINK 1 2 3\r\nVERSION 1.4\r\nBATTERY 87 1\r\nMIC 1\r\n".toByteArray()
        for (b in text) r.feed(byteArrayOf(b), 1)
        test(r.version == "1.4" && r.battery == 87 && r.charging && r.complete, "report")
    }
    StickReport().let { r -> "RATE 1\nMIC 1\n".toByteArray().let { r.feed(it, it.size) }; test(r.version == "1.0 or earlier" && r.complete, "software without a number") }
    StickReport().let { r ->
        val pcm = ByteArray(640); pcm[10] = 0; pcm[11] = 0x40
        val line = "x".repeat(5000) + "\nPCM 0123456789abcdef 7 ${Base64.getEncoder().encodeToString(pcm)}\n"
        r.feed(line.toByteArray(), line.length)
        test(r.frames == 1 && r.level == 0.5f, "microphone level, after a line that is too long")
    }

    // Restarting into the installer: only when the Stick is idle
    class Script(val line: (Long) -> String?) : StickPort {
        val sent = StringBuilder(); var clock = 0L
        override fun read(into: ByteArray, timeoutMs: Int): Int { clock += 100; val s = line(clock)?.toByteArray() ?: return 0; s.copyInto(into); return s.size }
        override fun write(bytes: ByteArray) { sent.append(String(bytes)) }
        override fun close() {}
    }
    Script { if (it % 1000 == 0L) "MIC 1\n" else null }.let { test(StickRestart.toInstaller(it, clock = { it.clock }) && it.sent.toString() == "UPDATE\n" && it.clock == 3000L, "an idle Stick restarts") }
    Script { if (it % 1000 == 0L) "MIC 1\n" else "PCM x\n" }.let { test(!StickRestart.toInstaller(it, clock = { it.clock }) && it.sent.isEmpty(), "never while it sends sound") }
    Script { "RATE 1\n" }.let { test(!StickRestart.toInstaller(it, clock = { it.clock }) && it.sent.isEmpty(), "old software is left alone") }

    if (port != null) {
        class Tcp(case: String) : StickPort {
            val s = Socket("127.0.0.1", port).apply { tcpNoDelay = true; getOutputStream().write("CASE $case\n".toByteArray()) }
            override fun read(into: ByteArray, timeoutMs: Int): Int { s.soTimeout = timeoutMs; return try { s.getInputStream().read(into).coerceAtLeast(0).also { if (it == 0) Thread.sleep(timeoutMs.toLong()) } } catch (e: SocketTimeoutException) { 0 } }
            override fun write(bytes: ByteArray) = s.getOutputStream().write(bytes)
            override fun close() = s.close()
        }
        class Run(val case: String, failSaving: Boolean = false) {
            var saved: ByteArray? = null; var error: Exception? = null; var result: StickInstaller.Result? = null; val wrote: Boolean
            val steps = LinkedHashSet<StickInstaller.Step>()
            init {
                Tcp(case).use { p ->
                    val i = StickInstaller(p, loader)
                    try { result = i.install(image, { if (failSaving) throw StickInstaller.Refused("full"); saved = it }) { s, _ -> steps += s } } catch (e: Exception) { error = e }
                    wrote = i.wrote
                }
            }
        }
        Run("factory").let {
            test(it.error == null && it.result?.previous == "M5Stack UiFlow2" && it.result?.installed == newest && it.result?.wasCurrent == false, "installs over other software: ${it.error}")
            test(it.saved?.size == StickSoftware.FLASH && StickSoftware.versionOf(it.saved!!) == "M5Stack UiFlow2" && it.saved!![0x100000 + 0xC0] == 0xC0.toByte(), "the copy is complete")
            test(it.steps.toList() == StickInstaller.Step.values().toList(), "steps in order")
        }
        Run("current").let { test(it.error == null && it.result?.wasCurrent == true && it.result?.previous == newest && it.saved == null && !it.wrote, "nothing is written when it is current: ${it.error}") }
        for (case in listOf("loader running", "no confirmation")) Run(case).let { test(it.error == null && it.result?.installed == newest, "$case: ${it.error}") }
        for (case in listOf("protected", "encrypted", "locked", "other package", "small flash")) Run(case).let { test(it.error is StickInstaller.Refused && !it.wrote && it.saved == null, "$case is refused: ${it.error}") }
        Run("unplugged while reading").let { test(it.error != null && !it.wrote && it.saved == null, "unplugged while reading") }
        Run("factory", failSaving = true).let { test(it.error is StickInstaller.Refused && !it.wrote, "nothing is written without a copy") }
        Run("unplugged while writing").let { test(it.error != null && it.wrote && it.saved != null, "unplugged while writing") }
        Run("bad write").let { test(it.error != null && it.wrote && it.result == null, "a bad write is noticed") }
    }
    println("stick: ${checks - failures}/$checks passed")
    return failures
}
