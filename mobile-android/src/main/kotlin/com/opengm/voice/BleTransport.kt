package com.opengm.voice

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import com.opengm.link.LinkProtocol
import org.json.JSONObject
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** Talks to the helper's Bluetooth service, with no Wi-Fi and no dongle. See LinkProtocol for the format. */
@SuppressLint("MissingPermission")
class BleTransport(private val context: Context, private val token: () -> String) : Transport {
    override val name = "Bluetooth"
    private val adapter = (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
    private val connectLock = Any()
    private val writeLock = Any()
    @Volatile private var link: Link? = null
    @Volatile private var retryAt = 0L
    @Volatile private var closed = false

    private inner class Link(val gatt: BluetoothGatt) {
        lateinit var request: BluetoothGattCharacteristic
        var nonce = ""
        var mtu = 23
        val ids = AtomicLong()
    }

    private class Event(val kind: String, val ok: Boolean, val value: ByteArray? = null)
    private val events = LinkedBlockingQueue<Event>()
    private val waiting = ConcurrentHashMap<Long, LinkedBlockingQueue<JSONObject>>()
    private val inbox = LinkProtocol.Assembler()

    override fun available() = !closed && token().isNotEmpty() && permitted(context) &&
        runCatching { adapter?.isEnabled == true }.getOrDefault(false)

    override fun close() {
        closed = true
        runCatching { link?.gatt?.close() }
        link = null
        events.offer(Event("lost", false))
        waiting.values.forEach { it.offer(JSONObject().put("status", 499)) }
    }

    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int, current: () -> Boolean): JSONObject {
        val l = synchronized(connectLock) {
            if (closed || !current()) throw IOException("Bluetooth request cancelled.")
            link ?: connect()
        }
        if (l.gatt.device.bondState != BluetoothDevice.BOND_BONDED) throw drop(l, PAIR)
        val id = l.ids.incrementAndGet()
        val box = LinkedBlockingQueue<JSONObject>()
        waiting[id] = box
        var sent = false
        try {
            synchronized(writeLock) {
                val message = LinkProtocol.request(token(), l.nonce, id, method, path, body?.toString().orEmpty())
                for (packet in LinkProtocol.split(message, l.mtu - 3)) {
                    if (closed || !current() || l !== link) throw drop(l, "Bluetooth request cancelled.")
                    if (l.gatt.device.bondState != BluetoothDevice.BOND_BONDED) throw drop(l, PAIR)
                    sent = true
                    write(l, packet)
                    if (!await("write", 3000).ok) throw drop(l, "Bluetooth write failed")
                }
            }
            val reply = box.poll(timeoutMs.toLong(), TimeUnit.MILLISECONDS) ?: throw drop(l, "Bluetooth did not answer")
            val out = reply.optJSONObject("body") ?: JSONObject()
            val status = reply.optInt("status")
            return if (status < 400) out else out.put("ok", false).put("http_status", status)
        } catch (error: IOException) {
            if (sent && method != "GET") throw UncertainDelivery(error)
            throw error
        } finally {
            waiting.remove(id)
        }
    }

    private fun drop(l: Link, why: String): IOException {
        runCatching { l.gatt.disconnect(); l.gatt.close() }
        if (link === l) link = null
        return IOException(why)
    }

    private fun await(kind: String, ms: Long): Event {
        val end = System.currentTimeMillis() + ms
        while (true) {
            val e = events.poll(maxOf(0, end - System.currentTimeMillis()), TimeUnit.MILLISECONDS) ?: return Event(kind, false)
            if (e.kind == kind) return e
            if (e.kind == "lost") return Event(kind, false)
        }
    }

    private fun connect(): Link {
        if (System.currentTimeMillis() < retryAt) throw IOException("Gym Monster not in Bluetooth range")
        val device = scan() ?: run { retryAt = System.currentTimeMillis() + 5000; throw IOException("Gym Monster not found over Bluetooth") }
        if (closed) throw IOException("Bluetooth request cancelled.")
        if (device.bondState != BluetoothDevice.BOND_BONDED) throw IOException(PAIR)
        events.clear()
        val gatt = device.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE) ?: throw IOException("Bluetooth connection failed")
        val l = Link(gatt)
        fun need(ok: Boolean, what: String) { if (!ok) throw drop(l, "Bluetooth: $what failed") }
        need(await("connected", 8000).ok, "connecting")
        gatt.requestMtu(517)
        await("mtu", 3000).value?.let { l.mtu = String(it).toInt() }
        need(gatt.discoverServices() && await("services", 8000).ok, "reading services")
        val service = gatt.getService(LinkProtocol.SERVICE)
        need(service != null, "finding the helper")
        l.request = service!!.getCharacteristic(LinkProtocol.REQUEST) ?: throw drop(l, "Missing request channel")
        val response = service.getCharacteristic(LinkProtocol.RESPONSE) ?: throw drop(l, "Missing response channel")
        if (gatt.device.bondState != BluetoothDevice.BOND_BONDED) throw drop(l, PAIR)
        need(gatt.setCharacteristicNotification(response, true), "enabling notifications")
        val config = response.getDescriptor(LinkProtocol.CLIENT_CONFIG) ?: throw drop(l, "Missing notifications")
        if (Build.VERSION.SDK_INT >= 33) gatt.writeDescriptor(config, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
        else @Suppress("DEPRECATION") { config.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE; gatt.writeDescriptor(config) }
        need(await("descriptor", 4000).ok, "subscribing")
        val nonce = service.getCharacteristic(LinkProtocol.NONCE) ?: throw drop(l, "Missing pairing channel")
        if (gatt.device.bondState != BluetoothDevice.BOND_BONDED) throw drop(l, PAIR)
        need(gatt.readCharacteristic(nonce), "handshake")
        l.nonce = await("read", 4000).value?.let { String(it) }.orEmpty()
        need(l.nonce.isNotEmpty(), "handshake")
        link = l
        if (closed) throw drop(l, "Bluetooth request cancelled.")
        return l
    }

    private fun write(l: Link, packet: ByteArray) {
        if (Build.VERSION.SDK_INT >= 33) l.gatt.writeCharacteristic(l.request, packet, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
        else @Suppress("DEPRECATION") { l.request.value = packet; l.gatt.writeCharacteristic(l.request) }
    }

    private fun scan(): BluetoothDevice? {
        val scanner = adapter?.bluetoothLeScanner ?: return null
        val found = LinkedBlockingQueue<BluetoothDevice>()
        val unpaired = java.util.concurrent.atomic.AtomicBoolean()
        val cb = object : ScanCallback() {
            override fun onScanResult(type: Int, r: ScanResult) {
                if (runCatching { r.device.bondState == BluetoothDevice.BOND_BONDED }.getOrDefault(false)) found.offer(r.device)
                else unpaired.set(true)
            }
        }
        scanner.startScan(listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(LinkProtocol.SERVICE)).build()),
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), cb)
        try {
            val match = found.poll(6, TimeUnit.SECONDS)
            if (match == null && unpaired.get()) throw IOException(PAIR)
            return match
        } finally { runCatching { scanner.stopScan(cb) } }
    }

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) {
            if (state == BluetoothProfile.STATE_CONNECTED) events.offer(Event("connected", status == 0))
            else if (state == BluetoothProfile.STATE_DISCONNECTED) {
                events.offer(Event("lost", false))
                if (link?.gatt === g) link = null
                runCatching { g.close() }
            }
        }
        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) { events.offer(Event("mtu", status == 0, if (status == 0) "$mtu".toByteArray() else null)) }
        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) { events.offer(Event("services", status == 0)) }
        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) { events.offer(Event("descriptor", status == 0)) }
        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) { events.offer(Event("write", status == 0)) }
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray, status: Int) { events.offer(Event("read", status == 0, value)) }
        @Deprecated("Android 12 and earlier")
        override fun onCharacteristicRead(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
            @Suppress("DEPRECATION") if (Build.VERSION.SDK_INT < 33) events.offer(Event("read", status == 0, c.value))
        }
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) = receive(value)
        @Deprecated("Android 12 and earlier")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION") if (Build.VERSION.SDK_INT < 33) receive(c.value)
        }
    }

    private fun receive(packet: ByteArray) {
        val message = inbox.add(packet) ?: return
        val o = runCatching { JSONObject(String(message)) }.getOrNull() ?: return
        waiting[o.optLong("id")]?.offer(o)
    }

    companion object {
        const val PAIR = "Pair the Gym Monster in Android Bluetooth settings first, then return here."
        val PERMISSIONS = if (Build.VERSION.SDK_INT >= 31) arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        else arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        fun permitted(c: Context) = PERMISSIONS.all { c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }
}
