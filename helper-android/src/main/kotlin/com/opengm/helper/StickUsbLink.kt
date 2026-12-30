package com.opengm.helper

import android.app.Activity
import android.app.PendingIntent
import android.os.Bundle
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import org.json.JSONObject

/** Android can remember this app for USB attachment. The service always checks
 * the actual device and Android's grant instead of trusting activity extras. */
class StickAttachedActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.action == UsbManager.ACTION_USB_DEVICE_ATTACHED) {
            val manager = getSystemService(UsbManager::class.java)
            if (manager != null && manager.deviceList.values.any { it.isOpenGMStick() && manager.hasPermission(it) })
                runCatching { startForegroundService(Intent(this, HelperForegroundService::class.java)) }
        }
        finish()
    }
}

private fun UsbDevice.isOpenGMStick() =
    vendorId == 0x303a && productId == 0x0002 && productName == "Open GM StickS3"

/** Automatic USB host. Only the CDC interfaces are claimed, leaving the keyboard to Android. */
internal class StickUsbLink(private val context: Context, private val api: HelperApi) {
    private val usb = context.getSystemService(UsbManager::class.java)
    private val power = context.getSystemService(PowerManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var attachment: Attachment? = null
    @Volatile var connected = false
        private set
    @Volatile var status = "looking for USB"
        private set
    private val detection = StickDetection()
    private var awake = true
    // USB_DEVICE_ATTACHED is an activity intent on Android. Also check on
    // service start and periodically for a board already plugged in or a
    // machine build without a USB chooser. Never repeat a denied request.
    private val monitor = object : Runnable {
        override fun run() {
            runCatching { checkDevice() }.onFailure { disconnect("could not check USB") }
            main.postDelayed(this, 1500)
        }
    }

    fun diagnostics() = attachment?.takeIf { connected && !it.stopped }?.let {
        it.syncPower()
        it.protocol.diagnostics(SystemClock.elapsedRealtime())
    }

    val micAvailable get() = connected && attachment?.takeIf { !it.stopped && it.syncPower() }
        ?.protocol?.audio?.available(SystemClock.elapsedRealtime()) == true

    fun poll(body: JSONObject): JSONObject? {
        val link = attachment?.takeIf { connected && !it.stopped } ?: return null
        if (!link.syncPower()) return null
        val edge = link.powerEdge
        val result = link.protocol.audio.poll(body, SystemClock::elapsedRealtime)
        return result?.takeIf {
            attachment === link && !link.stopped && usb.hasPermission(link.device) &&
                link.syncPower() && edge == link.powerEdge
        }
    }

    fun guard(body: JSONObject): () -> Boolean {
        val link = attachment
        return {
            link != null && attachment === link && connected && !link.stopped &&
                runCatching { usb.hasPermission(link.device) }.getOrDefault(false) &&
                link.syncPower() && link.protocol.audio.permits(body, SystemClock.elapsedRealtime())
        }
    }

    fun start() { main.post(monitor) }
    fun stop() {
        main.removeCallbacks(monitor)
        disconnect("helper stopped")
    }

    private fun checkDevice() {
        val nowAwake = power?.isInteractive == true
        if (nowAwake && !awake) detection.woke()
        awake = nowAwake
        if (usb == null) { status = "USB host is unavailable"; return }
        val matches = usb.deviceList.values.filter { it.isOpenGMStick() }
        val device = matches.singleOrNull()
        val current = attachment
        if (current != null && current.device.deviceName != device?.deviceName) disconnect("unplugged")
        if (device == null) {
            detection.clear()
            status = if (matches.isEmpty()) "plug in to connect automatically" else "connect only one Open GM StickS3"
            return
        }
        val allowed = usb.hasPermission(device)
        if (attachment != null) {
            if (attachment?.opened == true && !allowed) disconnect("USB permission lost. Reconnect the Stick.")
            return
        }
        // Do not raise a USB permission dialog while the screen is asleep.
        if (!allowed && !awake) return
        if (!detection.shouldOpen(device.deviceName, allowed, SystemClock.elapsedRealtime(), awake)) {
            if (detection.waiting) status = "allow USB access if Android asks"
            return
        }
        val link = Attachment(device)
        attachment = link
        val filter = IntentFilter(link.permission).apply {
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        runCatching {
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(link, filter, Context.RECEIVER_NOT_EXPORTED)
            else @Suppress("DEPRECATION") context.registerReceiver(link, filter)
            if (usb.hasPermission(device)) link.open()
            else {
                status = "waiting for USB permission"
                // Use our own pending device and re-check the actual grant, never trust intent extras.
                val intent = Intent(link.permission).setPackage(context.packageName)
                usb.requestPermission(device, PendingIntent.getBroadcast(context, 0, intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT))
            }
        }.onFailure { disconnect("could not request USB access") }
    }

    private fun disconnect(reason: String) {
        connected = false
        val link = attachment ?: return
        attachment = null
        link.stopped = true
        link.protocol.audio.close()
        runCatching { context.unregisterReceiver(link) }
        status = reason
    }

    private inner class Attachment(val device: UsbDevice) : BroadcastReceiver() {
        val permission = "com.opengm.helper.USB." + UUID.randomUUID()
        @Volatile var stopped = false
        var opened = false
        val protocol = StickProtocol()
        private val regular = AtomicBoolean()
        private val release = AtomicBoolean()
        private val generation = AtomicLong()
        private val writeLock = Any()
        @Volatile private var weight: Weight? = null

        @Volatile var powerEdge = 0L
            private set

        // Observe broadcasts for prompt transitions and re-check isInteractive
        // before accepting a lease or executing a gesture, even if a broadcast
        // was delayed. Never infer standby from an unreadable weight control.
        @Synchronized fun syncPower(forceOff: Boolean = false): Boolean {
            val standby = forceOff || power?.isInteractive != true
            if (protocol.standby != standby) {
                protocol.updateStandby(standby)
                generation.incrementAndGet()
                weight = null
                powerEdge++
            }
            return !standby
        }

        override fun onReceive(context: Context, intent: Intent) {
            if (attachment !== this) return
            if (intent.action == Intent.ACTION_SCREEN_OFF || intent.action == Intent.ACTION_SCREEN_ON) {
                syncPower(forceOff = intent.action == Intent.ACTION_SCREEN_OFF)
                return
            }
            if (intent.action == permission && !opened) open()
            if (intent.action == UsbManager.ACTION_USB_DEVICE_DETACHED) {
                @Suppress("DEPRECATION")
                val detached = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE)
                if (detached?.deviceName == device.deviceName) {
                    detection.clear()
                    disconnect("unplugged")
                }
            }
        }

        fun open() {
            if (!usb.hasPermission(device)) { disconnect("USB access denied. Unplug and reconnect to retry."); return }
            detection.granted()
            opened = true
            status = "opening USB…"
            thread(name = "StickS3 USB") {
                runCatching {
                    val connection = checkNotNull(usb.openDevice(device))
                    try { serve(connection) } finally { connection.close() }
                }
                stopped = true
                main.post { if (attachment === this) disconnect("USB stopped. Trying again by itself. If it stays like this, check the data cable.") }
            }
        }

        private fun serve(connection: UsbDeviceConnection) {
            val interfaces = (0 until device.interfaceCount).map { device.getInterface(it) }
            val control = interfaces.single { it.interfaceClass == UsbConstants.USB_CLASS_COMM && it.interfaceSubclass == 2 }
            val data = interfaces.single { it.interfaceClass == UsbConstants.USB_CLASS_CDC_DATA }
            val endpoints = (0 until data.endpointCount).map { data.getEndpoint(it) }.filter { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK }
            val input = endpoints.single { it.direction == UsbConstants.USB_DIR_IN }
            val output = endpoints.single { it.direction == UsbConstants.USB_DIR_OUT }
            check(!stopped && connection.claimInterface(control, true) && connection.claimInterface(data, true))
            val coding = byteArrayOf(0, 0xc2.toByte(), 1, 0, 0, 0, 8) // 115200 8N1
            check(connection.controlTransfer(0x21, 0x20, 0, control.id, coding, 7, 500) == 7)
            check(connection.controlTransfer(0x21, 0x22, 3, control.id, null, 0, 500) == 0)
            fun write(line: String) = synchronized(writeLock) {
                if (!stopped) {
                    val bytes = line.toByteArray(Charsets.US_ASCII)
                    if (connection.bulkTransfer(output, bytes, bytes.size, 250) != bytes.size) stopped = true
                }
            }

            syncPower()
            thread(name = "StickS3 state") {
                while (!stopped) {
                    val edge = powerEdge
                    if (syncPower()) {
                        val start = SystemClock.elapsedRealtime()
                        val on = runCatching { api.handle("GET", "/state", "").body.opt("weight_on") as? Boolean }.getOrNull()
                        weight = Weight(start, on, edge)
                    }
                    Thread.sleep(700)
                }
            }
            var next = 0L
            var sentEdge = -1L
            val bytes = ByteArray(1024)
            try {
                while (!stopped) {
                    val now = SystemClock.elapsedRealtime()
                    if (now >= next || sentEdge != powerEdge) {
                        syncPower()
                        sentEdge = powerEdge
                        val fresh = weight?.takeIf { it.edge == sentEdge && now - it.at in 0..1500L }
                        write(protocol.powerHeartbeat(now, fresh?.on))
                        if (!stopped && !connected) main.post {
                            if (attachment === this && !stopped) {
                                connected = true
                                detection.fresh()
                                status = "USB connected. Check for Linked on the Stick."
                            }
                        }
                        next = now + 750
                    }
                    protocol.audio.control(now)?.let { if (syncPower() && sentEdge == powerEdge) write(it) }
                    val count = connection.bulkTransfer(input, bytes, bytes.size, 75)
                    if (!stopped && count > 0) protocol.receive(bytes, count, SystemClock.elapsedRealtime()) {
                        dispatch(it, ::write)
                    }
                }
            } finally {
                stopped = true
                protocol.audio.close()
                connection.controlTransfer(0x21, 0x22, 0, control.id, null, 0, 200)
            }
        }

        // No queue. Release can preempt a command, but a pending load can never follow a release.
        private fun dispatch(request: StickProtocol.Request, write: (String) -> Unit) {
            val isRelease = request.action == "turn_off"
            val busy = if (isRelease) release else regular
            if (!protocol.current(request) || request.body == null || release.get() || !busy.compareAndSet(false, true)) {
                write(request.ack(null))
                return
            }
            val epoch = if (isRelease) generation.incrementAndGet() else generation.get()
            thread(name = "StickS3 command") {
                try {
                    val reply = runCatching {
                        if (!syncPower() || !protocol.current(request)) return@runCatching null
                        val state = api.handle("GET", "/state", "").body
                        if (!request.permits(state) || !usb.hasPermission(device) || stopped ||
                            epoch != generation.get() || SystemClock.elapsedRealtime() > request.expires) null
                        else api.stickCommand(request) {
                            !stopped && syncPower() && generation.get() == epoch && protocol.current(request)
                        }
                    }.getOrNull()
                    if (protocol.current(request)) write(request.ack(reply))
                } finally { busy.set(false) }
            }
        }
    }

    private data class Weight(val at: Long, val on: Boolean?, val edge: Long)
}
