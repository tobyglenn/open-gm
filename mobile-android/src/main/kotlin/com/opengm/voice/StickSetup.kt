package com.opengm.voice

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.concurrent.thread

/** One USB serial device. Both a running Stick and a Stick in download mode are standard USB modems to Android. */
class StickUsbPort(usb: UsbManager, device: UsbDevice, private val leave: Boolean) : StickPort {
    private val connection: UsbDeviceConnection
    private val control: UsbInterface
    private val data: UsbInterface
    private val input: android.hardware.usb.UsbEndpoint
    private val output: android.hardware.usb.UsbEndpoint

    init {
        val all = (0 until device.interfaceCount).map { device.getInterface(it) }
        control = all.firstOrNull { it.interfaceClass == UsbConstants.USB_CLASS_COMM && it.interfaceSubclass == 2 } ?: throw IOException("This is not a StickS3.")
        data = all.firstOrNull { it.interfaceClass == UsbConstants.USB_CLASS_CDC_DATA } ?: throw IOException("This is not a StickS3.")
        val ends = (0 until data.endpointCount).map { data.getEndpoint(it) }.filter { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK }
        input = ends.first { it.direction == UsbConstants.USB_DIR_IN }
        output = ends.first { it.direction == UsbConstants.USB_DIR_OUT }
        connection = usb.openDevice(device) ?: throw IOException("This phone could not open the Stick. Unplug it and plug it in again.")
        val ok = connection.claimInterface(control, true) && connection.claimInterface(data, true) &&
            connection.controlTransfer(0x21, 0x20, 0, control.id, byteArrayOf(0, 0xc2.toByte(), 1, 0, 0, 0, 8), 7, 500) == 7 &&
            connection.controlTransfer(0x21, 0x22, 3, control.id, null, 0, 500) >= 0
        if (!ok) { connection.close(); throw IOException("Another app is using the Stick. Unplug it and plug it in again.") }
    }

    override fun read(into: ByteArray, timeoutMs: Int) = connection.bulkTransfer(input, into, minOf(into.size, 16384), timeoutMs.coerceAtLeast(1)).coerceAtLeast(0)

    override fun write(bytes: ByteArray) {
        var sent = 0
        while (sent < bytes.size) {
            val n = connection.bulkTransfer(output, bytes, sent, minOf(bytes.size - sent, 16384), 5000)
            if (n <= 0) throw IOException("The Stick stopped listening.")
            sent += n
        }
    }

    override fun close() {
        // In download mode these lines can restart the chip, so they are left as they are.
        if (leave) connection.controlTransfer(0x21, 0x22, 0, control.id, null, 0, 200)
        connection.releaseInterface(data); connection.releaseInterface(control)
        connection.close()
    }
}

/** Sets up an M5 StickS3 that is plugged into this phone. One for the whole app, so leaving the page does not interrupt an installation. */
class StickSetup private constructor(private val app: Context) {
    enum class Place { NONE, SEVERAL, OTHER, ASK, FACTORY, DOWNLOAD, OPEN_GM }

    private val usb = app.getSystemService(UsbManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val image by lazy { app.assets.open("opengm-sticks3.bin").use { it.readBytes() } }
    private val backups = File(app.filesDir, "stick-backups")

    // Read and changed on the main thread
    var place = Place.NONE; private set
    var busy = false; private set
    @Volatile var listening = false; private set
    var installing = false; private set
    var note = ""; private set
    var noteOk = true; private set
    var percent = -1; private set
    var version: String? = null; private set
    var battery: Int? = null; private set
    var charging = false; private set
    var level = 0f; private set
    var heard = false; private set
    var result: StickInstaller.Result? = null; private set
    /** The Stick has started again after an installation. */
    var back = false; private set
    var changed: () -> Unit = {}
    /** The Stick software inside this app. */
    @Volatile var newest: String? = null; private set
    val hasUsb = usb != null && app.packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_USB_HOST)

    private var device: UsbDevice? = null
    private var asked: String? = null
    private var read: String? = null
    /** The Stick that was asked to restart into its installer, by its serial number. */
    private var expected: String? = null
    private var expectedUntil = 0L
    private var restartedAt = 0L

    init { thread { runCatching { StickSoftware.versionOf(image) }.getOrNull().let { v -> main.post { newest = v; changed() } } } }

    /** Between the request to restart and the installer appearing. */
    val restarting get() = expected != null
    val canUpdate get() = place == Place.OPEN_GM && !busy && StickSoftware.older(version, newest)
    val lastBackup get() = backups.listFiles { f -> f.name.endsWith(".bin") }?.maxByOrNull { it.name }

    private fun kind(d: UsbDevice) = when {
        d.vendorId != 0x303A -> null
        d.productId == 0x0002 && d.productName == "Open GM StickS3" -> Place.OPEN_GM
        d.productId == 0x832B && d.productName == "StickS3(UiFlow2)" -> Place.FACTORY
        d.productId == 0x1001 -> Place.DOWNLOAD
        else -> Place.OTHER
    }

    /** Looks at USB. The page calls it about once a second. */
    fun look() {
        if (busy || !hasUsb) return
        val found = usb!!.deviceList.values.filter { kind(it) != null }
        val d = found.singleOrNull()
        if (d?.deviceName != device?.deviceName) {
            read = null; version = null; battery = null; heard = false; level = 0f
            if (d != null && back) { result = null; back = false }  // another Stick, or the same one later
            if (d != null && result == null && expected == null) note = ""
        }
        device = d
        val kind = d?.let { kind(it) }
        val before = place
        place = when {
            found.size > 1 -> Place.SEVERAL
            d == null -> Place.NONE
            (kind == Place.OPEN_GM || kind == Place.DOWNLOAD) && !usb.hasPermission(d) -> Place.ASK
            else -> kind!!
        }
        val now = System.currentTimeMillis()
        if (place == Place.ASK && asked != d!!.deviceName) { asked = d.deviceName; allow() }
        if (place == Place.OPEN_GM && read != d!!.deviceName) { read = d.deviceName; if (result != null) back = true; report(d) }
        if (place == Place.DOWNLOAD && expected != null) {
            val same = expected == serial(d!!)
            expected = null
            if (same) install() else say("The connected device changed. Nothing was written.", false)
        } else if (place != Place.ASK && expected != null && now > expectedUntil) {
            expected = null
            say("The Stick did not start its installer. Hold its side button beside S3 until the green light blinks, then release.", false)
        }
        if (result != null && !back && place == Place.DOWNLOAD && restartedAt > 0 && now - restartedAt > 10_000) {
            restartedAt = 0; say("Installed. The Stick has not restarted by itself, so press its side button once.")
        }
        if (before != place) changed()
    }

    fun allow() {
        val d = device ?: return
        // The answer is read from Android itself on the next look, never from the intent.
        val done = PendingIntent.getBroadcast(app, 0, Intent("com.opengm.voice.STICK").setPackage(app.packageName), PendingIntent.FLAG_IMMUTABLE)
        usb!!.requestPermission(d, done)
    }

    private fun serial(d: UsbDevice) = runCatching { d.serialNumber }.getOrNull()?.replace(":", "")?.uppercase()?.takeIf { it.matches(Regex("[0-9A-F]{12}")) }
    private fun say(text: String, ok: Boolean = true) { note = text; noteOk = ok; changed() }

    private fun work(name: String, job: () -> (() -> Unit)) {
        if (busy) return
        busy = true; changed()
        thread(name = name) {
            val after: () -> Unit = try { job() } catch (e: Exception) {
                Log.w("OpenGMStick", name, e);
                { say(e.message ?: "Something went wrong. Unplug the Stick and try again.", false) }
            }
            main.post { busy = false; installing = false; listening = false; percent = -1; after(); changed() }
        }
    }

    /** Asks a Stick that runs Open GM how it is. It says so about once a second. */
    private fun report(d: UsbDevice) = work("Reading the Stick") {
        val r = StickReport()
        StickUsbPort(usb!!, d, true).use { p ->
            val end = System.currentTimeMillis() + 3500
            val buffer = ByteArray(4096)
            while (System.currentTimeMillis() < end && !r.complete) r.feed(buffer, p.read(buffer, 250))
        };
        {
            version = r.version; battery = r.battery; charging = r.charging
            val done = result
            if (done != null) when {
                r.version == null || r.version == done.installed -> say(if (done.wasCurrent) "The Stick was already up to date. Nothing was replaced." else "Update complete.")
                else -> say("The Stick still runs ${r.version}. Unplug it, plug it back in and update again.", false)
            }
        }
    }

    /** A Stick with Open GM restarts into its installer by itself. After that Android asks for USB access once more. */
    fun update() {
        val d = device?.takeIf { place == Place.OPEN_GM } ?: return
        result = null; back = false; note = "Preparing the Stick. Tap OK if Android asks about USB."; noteOk = true
        work("Restarting the Stick") {
            val id = serial(d) ?: throw IOException("Couldn't identify this Stick. Unplug it and plug it in again.")
            val asked = StickUsbPort(usb!!, d, true).use { StickRestart.toInstaller(it) };
            {
                if (asked) { expected = id; expectedUntil = System.currentTimeMillis() + 45_000 }
                else say("Hold the side button beside S3 until the green light blinks, then release.", false)
            }
        }
    }

    fun install() {
        val d = device?.takeIf { place == Place.DOWNLOAD } ?: return
        result = null; back = false; installing = true; note = "Checking the Stick…"; noteOk = true
        work("Installing on the Stick") {
            val loader = FlashLoader.parse(app.assets.open("stick-loader.json").use { it.readBytes().toString(Charsets.UTF_8) })
            var shown = -1
            val done = StickUsbPort(usb!!, d, false).use { p ->
                val installer = StickInstaller(p, loader)
                try {
                    installer.install(image, ::save) { step, n ->
                        val key = step.ordinal * 1000 + n
                        if (key != shown) {
                            shown = key
                            main.post { percent = if (step == StickInstaller.Step.CHECKING || step == StickInstaller.Step.SAVING) -1 else n; say(words(step)) }
                        }
                    }
                } catch (e: Exception) {
                    if (installer.wrote) throw IOException("The installation did not finish, so the Stick can't start yet. Keep it connected and tap Install again. Its old software is saved on this phone.", e)
                    throw if (e is StickInstaller.Refused) e else IOException("${e.message ?: "The connection was lost."} Nothing was written to the Stick.", e)
                }
            };
            {
                result = done; restartedAt = System.currentTimeMillis(); read = null
                Log.i("OpenGMStick", "verified previous=${done.previous} installed=${done.installed} current=${done.wasCurrent}")
                say(if (done.wasCurrent) "The Stick was already up to date. Restarting it…" else "Installed and checked. Restarting the Stick…")
            }
        }
    }

    private fun words(s: StickInstaller.Step) = when (s) {
        StickInstaller.Step.CHECKING -> "Checking the Stick…"
        StickInstaller.Step.READING -> "Reading what is on the Stick…"
        StickInstaller.Step.SAVING -> "Saving a private copy on this phone…"
        StickInstaller.Step.WRITING -> "Installing Open GM…"
        StickInstaller.Step.VERIFYING -> "Checking the installation…"
    }

    private fun save(flash: ByteArray) {
        try {
            backups.mkdirs()
            val part = File(backups, "saving.partial")
            try {
                FileOutputStream(part).use { it.write(flash); it.flush(); it.fd.sync() }
                if (!part.readBytes().contentEquals(flash)) throw IOException()
                if (!part.renameTo(File(backups, "StickS3-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())}.bin"))) throw IOException()
            } finally { part.delete() }
        } catch (e: IOException) { throw StickInstaller.Refused("The copy of the old software could not be saved. Free 10 MB on this phone and try again.") }
    }

    /** Plays nothing and keeps nothing: it only shows how loud the Stick's microphone is. */
    fun listen() {
        val d = device?.takeIf { place == Place.OPEN_GM } ?: return
        listening = true; heard = false; level = 0f; note = ""
        work("Listening to the Stick") {
            val r = StickReport()
            val bytes = ByteArray(8).also { java.security.SecureRandom().nextBytes(it) }
            val request = "STREAM ${bytes.joinToString("") { "%02x".format(it) }}\n".toByteArray()
            var seen = 0
            StickUsbPort(usb!!, d, true).use { p ->
                val buffer = ByteArray(8192)
                val end = System.currentTimeMillis() + 20_000
                var next = 0L
                var fresh = System.currentTimeMillis()
                var loud = 0f
                var drawn = 0L
                while (listening && System.currentTimeMillis() < end) {
                    val now = System.currentTimeMillis()
                    if (now >= next) { p.write(request); next = now + 500 }
                    r.feed(buffer, p.read(buffer, 100)) { if (it == "PCM") loud = maxOf(loud, r.level) }
                    if (r.frames != seen) { seen = r.frames; fresh = now }
                    if (now - fresh > 5000) throw IOException("No sound came from the Stick. Unplug it and plug it in again.")
                    if (now - drawn > 90) { drawn = now; val v = loud; loud = 0f; main.post { level = v; if (v > 0.06f) heard = true; changed() } }
                }
            };
            { level = 0f; say(if (heard) "The microphone works." else "The microphone sends sound, but nothing loud enough. Try again and speak up.", heard) }
        }
    }
    fun stopListening() { listening = false }

    companion object {
        @android.annotation.SuppressLint("StaticFieldLeak") private var one: StickSetup? = null
        fun get(c: Context) = one ?: StickSetup(c.applicationContext).also { one = it }
    }
}
