package com.opengm.helper

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import android.util.Base64
import com.opengm.link.LinkProtocol
import org.json.JSONObject
import java.security.SecureRandom
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Bluetooth LE access to the same endpoints as Wi-Fi, so voice control works with no shared network
 * and keeps working when Wi-Fi drops. Needs a machine whose Bluetooth chip can advertise.
 */
@SuppressLint("MissingPermission")
class BleLink(private val context: Context, private val api: HelperApi) {
    private class Peer(val nonce: String) {
        var lastId = 0L
        var mtu = 23
        val inbox = LinkProtocol.Assembler()
        val outbox = ArrayDeque<ByteArray>()
        var sending = false
        val worker = ThreadPoolExecutor(0, 6, 30L, TimeUnit.SECONDS, SynchronousQueue())
    }

    private val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private var server: BluetoothGattServer? = null
    private lateinit var response: BluetoothGattCharacteristic
    private val peers = ConcurrentHashMap<String, Peer>()
    private val advertise = object : AdvertiseCallback() {
        override fun onStartSuccess(settings: AdvertiseSettings?) { active = true }
        override fun onStartFailure(errorCode: Int) { active = false; problem = "advertising failed ($errorCode)" }
    }

    fun start() {
        if (server != null) return
        val adapter = manager?.adapter
        problem = when {
            adapter == null -> "no Bluetooth"
            !permitted(context) -> "permission needed"
            !adapter.isEnabled -> "Bluetooth is off"
            adapter.bluetoothLeAdvertiser == null -> "this machine cannot advertise"
            else -> null
        }
        if (problem != null) return
        val gatt = manager!!.openGattServer(context, callback) ?: run { problem = "could not open"; return }
        server = gatt
        val service = BluetoothGattService(LinkProtocol.SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(BluetoothGattCharacteristic(LinkProtocol.NONCE, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ_ENCRYPTED))
        service.addCharacteristic(BluetoothGattCharacteristic(LinkProtocol.REQUEST, BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE_ENCRYPTED))
        response = BluetoothGattCharacteristic(LinkProtocol.RESPONSE, BluetoothGattCharacteristic.PROPERTY_NOTIFY, BluetoothGattCharacteristic.PERMISSION_READ_ENCRYPTED)
        response.addDescriptor(BluetoothGattDescriptor(LinkProtocol.CLIENT_CONFIG, BluetoothGattDescriptor.PERMISSION_READ_ENCRYPTED or BluetoothGattDescriptor.PERMISSION_WRITE_ENCRYPTED))
        service.addCharacteristic(response)
        gatt.addService(service)
        adapter!!.bluetoothLeAdvertiser.startAdvertising(
            AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED).setConnectable(true).build(),
            AdvertiseData.Builder().addServiceUuid(ParcelUuid(LinkProtocol.SERVICE)).build(), advertise)
    }

    fun stop() {
        runCatching { manager?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertise) }
        runCatching { server?.close() }
        server = null
        active = false
        peers.values.forEach { it.worker.shutdownNow() }
        peers.clear()
    }

    private fun peer(device: BluetoothDevice) = peers.getOrPut(device.address) {
        Peer(Base64.encodeToString(ByteArray(12).also { SecureRandom().nextBytes(it) }, Base64.NO_WRAP))
    }

    private val callback = object : BluetoothGattServerCallback() {
        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            peers.remove(device.address)?.worker?.shutdownNow()  // every connection gets a fresh nonce
        }

        override fun onMtuChanged(device: BluetoothDevice, mtu: Int) { peer(device).mtu = mtu }

        override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, c: BluetoothGattCharacteristic) {
            val value = if (c.uuid == LinkProtocol.NONCE) peer(device).nonce.toByteArray() else ByteArray(0)
            server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value.copyOfRange(minOf(offset, value.size), value.size))
        }

        override fun onDescriptorWriteRequest(device: BluetoothDevice, requestId: Int, d: BluetoothGattDescriptor, prepared: Boolean, needsResponse: Boolean, offset: Int, value: ByteArray) {
            if (needsResponse) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value)
        }

        override fun onCharacteristicWriteRequest(device: BluetoothDevice, requestId: Int, c: BluetoothGattCharacteristic, prepared: Boolean, needsResponse: Boolean, offset: Int, value: ByteArray) {
            if (needsResponse) server?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, value)
            if (c.uuid != LinkProtocol.REQUEST) return
            val p = peer(device)
            val raw = p.inbox.add(value) ?: return
            val req = LinkProtocol.open(HelperState.pairingToken, p.nonce, p.lastId, raw)
            if (req == null) {
                val id = runCatching { JSONObject(String(raw)).optLong("id") }.getOrDefault(0)
                return send(device, p, id, HelperApi.Reply(401, JSONObject().put("ok", false).put("error", "unauthorized")))
            }
            p.lastId = req.getLong("id")
            val work = Runnable {
                val reply = runCatching { api.handle(req.getString("method"), req.getString("path"), req.optString("body")) }
                    .getOrElse { HelperApi.Reply(500, JSONObject().put("ok", false).put("error", "internal")) }
                send(device, p, req.getLong("id"), reply)
            }
            // Never put a load command behind an adjustment. The executor arbitrates
            // simultaneous requests across both transports and gives unload priority.
            runCatching { p.worker.execute(work) }.onFailure {
                send(device, p, req.getLong("id"), HelperApi.Reply(409, JSONObject().put("ok", false).put("reason", "busy")))
            }
        }

        override fun onNotificationSent(device: BluetoothDevice, status: Int) {
            val p = peers[device.address] ?: return
            synchronized(p) { p.sending = false }
            pump(device, p)
        }
    }

    private fun send(device: BluetoothDevice, p: Peer, id: Long, reply: HelperApi.Reply) {
        val message = JSONObject().put("id", id).put("status", reply.status).put("body", reply.body).toString().toByteArray()
        synchronized(p) { p.outbox.addAll(LinkProtocol.split(message, p.mtu - 3)) }
        pump(device, p)
    }

    private fun pump(device: BluetoothDevice, p: Peer) = synchronized(p) {
        if (p.sending) return@synchronized
        val packet = p.outbox.poll() ?: return@synchronized
        p.sending = true
        val g = server ?: return@synchronized
        if (Build.VERSION.SDK_INT >= 33) g.notifyCharacteristicChanged(device, response, false, packet)
        else @Suppress("DEPRECATION") { response.value = packet; g.notifyCharacteristicChanged(device, response, false) }
    }

    companion object {
        @Volatile var active = false
            private set
        @Volatile var problem: String? = "not started"
            private set

        val PERMISSIONS = if (Build.VERSION.SDK_INT >= 31) arrayOf(Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT) else emptyArray()
        fun permitted(context: Context) = PERMISSIONS.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
    }
}
