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

    override fun available() = adapter?.isEnabled == true && permitted(context) && token().isNotEmpty()

    fun close() { link?.gatt?.close(); link = null }

    override fun request(method: String, path: String, body: JSONObject?, timeoutMs: Int): JSONObject {
        val l = synchronized(connectLock) { link ?: connect() }
        val id = l.ids.incrementAndGet()
        val box = LinkedBlockingQueue<JSONObject>()
        waiting[id] = box
        try {
            synchronized(writeLock) {
                val message = LinkProtocol.request(token(), l.nonce, id, method, path, body?.toString().orEmpty())
                for (packet in LinkProtocol.split(message, l.mtu - 3)) {
                    write(l, packet)
                    if (!await("write", 3000).ok) throw drop(l, "Bluetooth write failed")
                }
            }
            val reply = box.poll(timeoutMs.toLong(), TimeUnit.MILLISECONDS) ?: throw drop(l, "Bluetooth did not answer")
            val out = reply.optJSONObject("body") ?: JSONObject()
            val status = reply.optInt("status")
            return if (status < 400) out else out.put("ok", false).put("http_status", status)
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
        l.request = service!!.getCharacteristic(LinkProtocol.REQUEST)
        val response = service.getCharacteristic(LinkProtocol.RESPONSE)
        gatt.setCharacteristicNotification(response, true)
        val config = response.getDescriptor(LinkProtocol.CLIENT_CONFIG)
        if (Build.VERSION.SDK_INT >= 33) gatt.writeDescriptor(config, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
        else @Suppress("DEPRECATION") { config.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE; gatt.writeDescriptor(config) }
        need(await("descriptor", 4000).ok, "subscribing")
        need(gatt.readCharacteristic(service.getCharacteristic(LinkProtocol.NONCE)), "handshake")
        l.nonce = await("read", 4000).value?.let { String(it) }.orEmpty()
        need(l.nonce.isNotEmpty(), "handshake")
        link = l
        return l
    }

    private fun write(l: Link, packet: ByteArray) {
        if (Build.VERSION.SDK_INT >= 33) l.gatt.writeCharacteristic(l.request, packet, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
        else @Suppress("DEPRECATION") { l.request.value = packet; l.gatt.writeCharacteristic(l.request) }
    }

    private fun scan(): BluetoothDevice? {
        val scanner = adapter?.bluetoothLeScanner ?: return null
        val found = LinkedBlockingQueue<BluetoothDevice>()
        val cb = object : ScanCallback() { override fun onScanResult(type: Int, r: ScanResult) { found.offer(r.device) } }
        scanner.startScan(listOf(ScanFilter.Builder().setServiceUuid(ParcelUuid(LinkProtocol.SERVICE)).build()),
            ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), cb)
        try { return found.poll(6, TimeUnit.SECONDS) } finally { runCatching { scanner.stopScan(cb) } }
    }

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) {
            if (state == BluetoothProfile.STATE_CONNECTED) events.offer(Event("connected", status == 0))
            else if (state == BluetoothProfile.STATE_DISCONNECTED) {
                events.offer(Event("lost", false))
                if (link?.gatt === g) link = null
                g.close()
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
        val PERMISSIONS = if (Build.VERSION.SDK_INT >= 31) arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        else arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        fun permitted(c: Context) = PERMISSIONS.all { c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }
}
