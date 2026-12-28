package com.opengm.voice

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import java.nio.charset.StandardCharsets

data class DiscoveredHost(
    val id: String,
    val name: String,
    val kind: String, // "opengm_mac"
    val address: String,
    val managerPort: Int,
    val managerPin: String
)

/**
 * On-demand mDNS/DNS-SD discovery for OpenGM Mac companions.
 * Ported from AniimoControl HostDiscovery.java with retry backoff.
 */
@Suppress("DEPRECATION")
class HostDiscovery(context: Context, private val main: Handler, private val onChanged: (List<DiscoveredHost>) -> Unit) {
    private val manager = context.getSystemService(NsdManager::class.java)
    private val services = listOf(
        "_opengm._tcp." to "opengm_mac"
    )
    private val listeners = mutableListOf<NsdManager.DiscoveryListener>()
    private val found = linkedMapOf<String, DiscoveredHost>()
    private val pending = ArrayDeque<Pair<NsdServiceInfo, String>>()
    private val available = linkedMapOf<String, NsdServiceInfo>()
    private val retries = mutableMapOf<String, Int>()
    private var resolving = false
    private var active = false

    fun hosts(): List<DiscoveredHost> = found.values.toList()

    fun start() {
        if (manager == null || active) return
        active = true
        for ((svcType, kind) in services) {
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(type: String) {}
                override fun onDiscoveryStopped(type: String) {}
                override fun onStartDiscoveryFailed(type: String, error: Int) {}
                override fun onStopDiscoveryFailed(type: String, error: Int) {}
                override fun onServiceFound(info: NsdServiceInfo) {
                    main.post {
                        if (!active) return@post
                        val key = "$kind:${info.serviceName}"
                        available[key] = info
                        retries.remove(key)
                        pending.removeAll { "${it.second}:${it.first.serviceName}" == key }
                        pending.addLast(info to kind)
                        resolveNext()
                    }
                }
                override fun onServiceLost(info: NsdServiceInfo) {
                    main.post {
                        val key = "$kind:${info.serviceName}"
                        available.remove(key)
                        retries.remove(key)
                        if (found.remove(key) != null) onChanged(hosts())
                    }
                }
            }
            listeners.add(listener)
            try {
                manager.discoverServices(svcType, NsdManager.PROTOCOL_DNS_SD, listener)
            } catch (_: RuntimeException) {}
        }
    }

    fun stop() {
        active = false
        found.clear()
        onChanged(emptyList())
        pending.clear()
        available.clear()
        retries.clear()
        val old = listeners.toList()
        listeners.clear()
        for (l in old) {
            try { manager?.stopServiceDiscovery(l) } catch (_: RuntimeException) {}
        }
    }

    private fun resolveNext() {
        if (!active || resolving || pending.isEmpty()) return
        val (info, kind) = pending.removeFirst()
        val key = "$kind:${info.serviceName}"
        resolving = true
        try {
            manager?.resolveService(info, object : NsdManager.ResolveListener {
                override fun onResolveFailed(failed: NsdServiceInfo, error: Int) { done(null) }
                override fun onServiceResolved(resolved: NsdServiceInfo) { done(resolved) }
                private fun done(resolved: NsdServiceInfo?) {
                    main.post {
                        resolving = false
                        if (resolved == null) {
                            val attempts = retries.getOrDefault(key, 0)
                            if (attempts < 3 && active && available[key] === info) {
                                retries[key] = attempts + 1
                                main.postDelayed({
                                    if (active && available[key] === info) {
                                        pending.addLast(info to kind)
                                        resolveNext()
                                    }
                                }, 600L shl attempts)
                            }
                        } else if (active && available[key] === info) {
                            retries.remove(key)
                            val ip = txt(resolved, "ipv4").ifEmpty { resolved.host?.hostAddress.orEmpty() }
                            val port = txt(resolved, "manager_port").toIntOrNull()
                            val pin = txt(resolved, "manager_pin")
                            if (trustedAdvertisement(txt(resolved, "pairing"), ip, port, pin)) {
                                val label = txt(resolved, "name").ifEmpty { resolved.serviceName }
                                    .filter { it.code >= 32 && it !in '\u202a'..'\u202e' }.take(64)
                                found[key] = DiscoveredHost(key, label, kind, ip, port!!, pin)
                                onChanged(hosts())
                            } else if (found.remove(key) != null) onChanged(hosts())
                        }
                        resolveNext()
                    }
                }
            })
        } catch (_: RuntimeException) {
            resolving = false
            main.post { resolveNext() }
        }
    }

    private fun txt(service: NsdServiceInfo, name: String): String {
        val bytes = service.attributes[name] ?: return ""
        return String(bytes, StandardCharsets.UTF_8)
    }
}
