package com.opengm.adb

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.math.BigInteger
import java.net.Inet4Address
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.Date
import java.util.concurrent.ConcurrentHashMap
import javax.security.auth.x500.X500Principal

/** The Android side of [AdbConnection]: a key that never leaves this device, and finding the machine on the Wi-Fi. */
object DebugDoor {
    const val CONNECT = "_adb-tls-connect._tcp"
    const val PAIR = "_adb-tls-pairing._tcp"
    private const val ALIAS = "opengm-debugging-v1"

    @Synchronized fun key(name: String): AdbKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (!store.containsAlias(ALIAS)) {
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, "AndroidKeyStore").apply {
                initialize(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN).setKeySize(2048)
                    .setDigests(KeyProperties.DIGEST_SHA256).setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PSS)
                    .setCertificateSubject(X500Principal("CN=Open GM"))
                    .setCertificateSerialNumber(BigInteger(64, SecureRandom()).setBit(0))
                    .setCertificateNotBefore(Date(System.currentTimeMillis() - 86_400_000L))
                    .setCertificateNotAfter(Date(System.currentTimeMillis() + 7300L * 86_400_000)).build())
                generateKeyPair()
            }
        }
        return AdbKey(store.getKey(ALIAS, null) as PrivateKey, store.getCertificate(ALIAS) as X509Certificate, name)
    }

    data class Found(val name: String, val host: String, val port: Int)

    /** Listens for one kind of service until closed. The list changes as machines come and go. */
    class Finder(context: Context, private val type: String, private val changed: () -> Unit = {}) : AutoCloseable {
        private val nsd = context.applicationContext.getSystemService(NsdManager::class.java)
        private val main = Handler(Looper.getMainLooper())
        private val seen = ConcurrentHashMap<String, Found>()
        private val names = ConcurrentHashMap<String, NsdServiceInfo>()
        private val waiting = ArrayDeque<NsdServiceInfo>()
        private var turn = 0
        private var resolving = false
        private var closed = false
        @Volatile private lateinit var listener: NsdManager.DiscoveryListener
        init { listen() }
        val found: List<Found> get() = seen.values.toList()

        private fun listen() {
            val next = object : NsdManager.DiscoveryListener {
                private fun current() = !closed && listener === this
                override fun onServiceFound(s: NsdServiceInfo) { if (current()) { names[s.serviceName] = s; look(s) } }
                override fun onServiceLost(s: NsdServiceInfo) {
                    if (!current()) return
                    names.remove(s.serviceName)
                    if (seen.remove(s.serviceName) != null) changed()
                }
                override fun onDiscoveryStarted(t: String) {}
                override fun onDiscoveryStopped(t: String) {}
                override fun onStartDiscoveryFailed(t: String, code: Int) {}
                override fun onStopDiscoveryFailed(t: String, code: Int) {}
            }
            listener = next
            nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, next)
        }

        private fun look(s: NsdServiceInfo) {
            synchronized(waiting) { if (waiting.none { it.serviceName == s.serviceName }) waiting += s }
            next()
        }

        /** Android looks up only one service at a time, and never answers for one that has just gone. */
        @Suppress("DEPRECATION")
        private fun next() {
            val mine: Int
            val s = synchronized(waiting) {
                if (resolving || closed) return
                val first = waiting.removeFirstOrNull() ?: return
                resolving = true
                mine = ++turn
                first
            }
            fun done() { synchronized(waiting) { if (turn != mine || !resolving) return; resolving = false }; next() }
            main.postDelayed({ done() }, 3_000)
            runCatching {
                nsd.resolveService(s, object : NsdManager.ResolveListener {
                    override fun onServiceResolved(r: NsdServiceInfo) {
                        val host = r.host
                        if (!closed && host is Inet4Address && r.port in 1..65535 && names.containsKey(s.serviceName)) {
                            val now = Found(s.serviceName, host.hostAddress!!, r.port)
                            if (seen.put(s.serviceName, now) != now) changed()
                        }
                        done()
                    }
                    override fun onResolveFailed(r: NsdServiceInfo, code: Int) = done()
                })
            }.onFailure { done() }
        }

        /** Asks again for the ports. A machine that closes and opens again keeps its name, and Android does not report the new port. */
        fun again() { if (!closed) names.values.forEach(::look) }

        private fun restart() {
            synchronized(this) {
                if (closed) return
                val old = listener
                names.clear()
                listen()
                runCatching { nsd.stopServiceDiscovery(old) }
            }
        }

        /** Waits for the first result that [use] can do something with. A port stays announced for a while after it closed. */
        fun <T : Any> until(timeoutMs: Long, use: (Found) -> T?): T? {
            val start = SystemClock.elapsedRealtime()
            var asked = start
            var restarted = start
            while (SystemClock.elapsedRealtime() - start < timeoutMs) {
                for (f in found) use(f)?.let { return it }
                val now = SystemClock.elapsedRealtime()
                if (now - restarted > 8_000) { restarted = now; asked = now; restart() }
                else if (now - asked > 2_000) { asked = now; again() }
                SystemClock.sleep(400)
            }
            return null
        }

        override fun close() {
            synchronized(this) { if (closed) return; closed = true; synchronized(waiting) { waiting.clear() } }
            runCatching { nsd.stopServiceDiscovery(listener) }
        }
    }
}
