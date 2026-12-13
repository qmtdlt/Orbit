package com.qmtdlt.orbit

import android.content.Context
import android.net.*
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address

/** NSD contributes addresses only. A name match is never sufficient to trust a host. */
@Suppress("DEPRECATION")
class LANDiscovery(private val context: Context) {
    private val manager = requireNotNull(context.getSystemService(NsdManager::class.java))
    private val handler = Handler(Looper.getMainLooper())
    private var browser: NsdManager.DiscoveryListener? = null
    private var lock: WifiManager.MulticastLock? = null

    fun start(key: String, port: Int, found: (OrbitEndpoint) -> Unit) {
        stop()
        if (!key.matches(Regex("[a-f0-9]{64}")) || port !in 1..65535 || !hasLAN(context)) return
        val seen = mutableSetOf<String>()
        var resolving = false
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) = Unit
            override fun onDiscoveryStopped(type: String) = Unit
            override fun onStopDiscoveryFailed(type: String, error: Int) = Unit
            override fun onStartDiscoveryFailed(type: String, error: Int) {
                handler.post { if (browser === this) stop() }
            }
            override fun onServiceLost(service: NsdServiceInfo) = Unit
            override fun onServiceFound(service: NsdServiceInfo) {
                val owner = this
                if (service.serviceName != "Orbit-${key.take(16)}") return
                handler.post {
                    if (browser !== owner || resolving) return@post
                    resolving = true
                    runCatching {
                        manager.resolveService(service, object : NsdManager.ResolveListener {
                            override fun onResolveFailed(info: NsdServiceInfo, error: Int) {
                                handler.post { if (browser === owner) resolving = false }
                            }
                            override fun onServiceResolved(info: NsdServiceInfo) {
                                val addresses = if (android.os.Build.VERSION.SDK_INT >= 34) info.hostAddresses
                                    else listOfNotNull(info.host)
                                handler.post resolved@{
                                    if (browser !== owner) return@resolved
                                    resolving = false
                                    if (info.port != port) return@resolved
                                    for (ip in addresses.mapNotNull { it.hostAddress }) {
                                        if (seen.size >= 4) break
                                        val endpoint = localURL(context, ip, port, key) ?: continue
                                        if (seen.add(ip)) found(endpoint)
                                    }
                                }
                            }
                        })
                    }.onFailure {
                        resolving = false
                    }
                }
            }
        }
        browser = listener
        lock = runCatching {
            requireNotNull(context.applicationContext.getSystemService(WifiManager::class.java))
                .createMulticastLock("Orbit").apply { acquire() }
        }.getOrNull()
        runCatching { manager.discoverServices("_orbit-core._tcp.", NsdManager.PROTOCOL_DNS_SD, listener) }
            .onFailure { stop() }
    }

    fun stop() {
        browser?.let { runCatching { manager.stopServiceDiscovery(it) } }
        browser = null
        lock?.let { runCatching { it.release() } }
        lock = null
    }

    companion object {
        private fun ipv4(address: String): Long? {
            val parts = address.split('.')
            if (parts.size != 4) return null
            return parts.fold(0L) { ip, part ->
                val octet = part.toIntOrNull() ?: return null
                if (octet !in 0..255 || part != octet.toString()) return null
                (ip shl 8) + octet
            }
        }
        fun isPrivate(ip: Long) = ip in 0x0a000000L..0x0affffffL ||
            ip in 0xac100000L..0xac1fffffL || ip in 0xc0a80000L..0xc0a8ffffL

        // Bind LAN sockets to the actual infrastructure network, never a
        // cellular or virtual interface which happens to have a private IP.
        fun network(context: Context, address: String? = null): Network? {
            val peer = if (address == null) null else ipv4(address)?.takeIf(::isPrivate) ?: return null
            val manager = requireNotNull(context.getSystemService(ConnectivityManager::class.java))
            return manager.allNetworks.firstOrNull { network ->
                val caps = manager.getNetworkCapabilities(network) ?: return@firstOrNull false
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) ||
                    !(caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)))
                    return@firstOrNull false
                manager.getLinkProperties(network)?.linkAddresses?.any { link ->
                    if (link.address !is Inet4Address || link.prefixLength !in 1..31) return@any false
                    val local = ipv4(link.address.hostAddress ?: return@any false) ?: return@any false
                    val hostMask = (1L shl (32 - link.prefixLength)) - 1
                    isPrivate(local) && (peer == null || (peer != local && (local xor peer) <= hostMask &&
                        (hostMask == 1L || (peer and hostMask) in 1 until hostMask)))
                } == true
            }
        }
        fun hasLAN(context: Context, address: String? = null) = network(context, address) != null
        fun localURL(context: Context, address: String, port: Int, key: String): OrbitEndpoint? {
            if (port !in 1..65535) return null
            val network = network(context, address) ?: return null
            return OrbitEndpoint("https://$address:$port", key, network)
        }
    }
}
