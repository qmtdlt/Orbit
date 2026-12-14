@file:Suppress("DEPRECATION")
package com.qmtdlt.orbit

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import java.net.*
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlin.coroutines.resume
import kotlinx.serialization.Serializable

private const val portNumber = 47824
private const val clipServiceType = "_orbit-clip._tcp"
private fun clipServiceName(key: String) = "OC-" + key.digest().take(16)
// DNS-SD can rename a service while the previous advertisement expires.
private val clipInstance = Regex("""(oc-[0-9a-f]{16})(?: \([0-9]+\)|-[0-9]+)?""")
internal fun clipInstanceBase(name: String?) = name?.let { clipInstance.matchEntire(it.lowercase())?.groupValues?.get(1) }

@Serializable internal data class ClipRoute(val policy: ConnectionPolicy = ConnectionPolicy.automatic,
    val lan: String = "", val tail: String = "") {
    fun permits(isLAN: Boolean) = if (isLAN) policy != ConnectionPolicy.tailscaleOnly else policy != ConnectionPolicy.lanOnly
    fun valid() = (lan.isEmpty() || clipAddress(lan) == true) && (tail.isEmpty() || clipAddress(tail) == false)
}

// true = private LAN, false = Tailscale. Never resolve a user supplied hostname.
private fun clipAddress(value: String?): Boolean? {
    val parts = value?.split('.')?.takeIf { it.size == 4 } ?: return null
    val octets = parts.map { p -> p.toIntOrNull()?.takeIf { it in 0..255 && it.toString() == p } ?: return null }
    return when {
        octets[0] == 100 && octets[1] in 64..127 -> false
        LANDiscovery.isPrivate(octets.fold(0L) { n, b -> (n shl 8) + b }) -> true
        else -> null
    }
}

internal class ClipLink(val key: String, val lan: Boolean, val preferred: Boolean, val wire: ClipWire) {
    val cursor = ClipCursor()
    val rank get() = (if (lan) 2 else 0) + (if (preferred) 1 else 0)
    private class Pending(val id: String, val offset: Long, val reply: CompletableDeferred<ClipMessage>)
    private val pending = mutableMapOf<String, Pending>()

    suspend fun request(op: String, id: String, offset: Long): ByteArray {
        val token = uuid()
        val result = CompletableDeferred<ClipMessage>()
        pending[token] = Pending(id, offset, result)
        try {
            val reply = withTimeoutOrNull(20000L) {
                wire.send(ClipMessage(op, id, request = token, offset = offset))
                result.await()
            } ?: fail("来源设备响应超时，请重试。")
            if (reply.op == "error") fail(reply.message?.take(120) ?: "来源设备无法提供此内容。")
            return withContext(Dispatchers.Default) { requireNotNull(reply.data).unbase64() }
        } finally { pending.remove(token) }
    }
    fun deliver(message: ClipMessage) {
        val request = message.request ?: return
        val expected = pending[request] ?: return
        if (message.id == expected.id && message.offset == expected.offset) expected.reply.complete(message)
    }
    fun supersede() {
        cursor.reset()
        pending.values.toList().forEach { it.reply.completeExceptionally(OrbitFailure("剪贴板已更新。")) }
        pending.clear()
    }
    fun close() {
        cursor.reset()
        wire.close()
        pending.values.toList().forEach { it.reply.completeExceptionally(OrbitFailure("来源设备已离线。")) }
        pending.clear()
    }
}

/** Connection and discovery state live on Main. Sockets and cryptography run off Main. */
internal class ClipNetwork(private val app: Context, private val identity: ClipIdentity,
    private val routes: Map<String, ClipRoute>, private val connected: (ClipLink) -> Unit,
    private val disconnected: (ClipLink) -> Unit, private val message: suspend (ClipLink, ClipMessage) -> Unit,
    private val problem: (String) -> Unit) {
    private val worker = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val sockets = mutableSetOf<Socket>()
    private val links = mutableMapOf<String, ClipLink>()
    private val trying = mutableSetOf<String>()
    private var server: ServerSocket? = null
    private val nsd = app.getSystemService(NsdManager::class.java)
    private var lock: WifiManager.MulticastLock? = null
    private var browser: NsdManager.DiscoveryListener? = null
    private var registration: NsdManager.RegistrationListener? = null
    private val discovered = mutableMapOf<String, String>()
    private val found = Channel<Pair<String, NsdServiceInfo>>(64)

    fun start() {
        if (routes.any { it.value.permits(true) }) discover()
        worker.launch {
            while (isActive) {
                try {
                    val listener = ServerSocket()
                    server = listener
                    withContext(Dispatchers.IO) {
                        listener.reuseAddress = true
                        listener.bind(InetSocketAddress("0.0.0.0", portNumber), 12)
                    }
                    if (browser != null) publish()
                    while (isActive) {
                        var incoming: Socket? = null
                        try {
                            val peer = withContext(Dispatchers.IO) { listener.accept().also { incoming = it } }
                            val lan = clipAddress(peer.inetAddress.hostAddress) ?: continue
                            if (sockets.size > routes.size + 8 || routes.none { it.value.permits(lan) }) continue
                            supervise(peer, lan, null)
                            incoming = null
                        } finally { runCatching { incoming?.close() } }
                    }
                } catch (_: Exception) {
                    ensureActive()
                    problem("无法监听端口 $portNumber，仍会尝试主动连接。")
                } finally {
                    runCatching { server?.close() }
                    unpublish()
                }
                delay(10000)
            }
        }
        worker.launch {
            while (isActive) {
                routes.keys.forEach(::dial)
                delay(6000)
            }
        }
    }

    fun stop() {
        worker.cancel()
        runCatching { server?.close() }
        sockets.toList().forEach { runCatching { it.close() } }
        links.values.toList().forEach { it.close() }
        links.clear()
        unpublish()
        browser?.let { runCatching { nsd?.stopServiceDiscovery(it) } }
        browser = null
        runCatching { lock?.release() }
        lock = null
        found.close()
    }

    private fun dial(key: String) {
        val route = routes[key] ?: return
        if (links[key]?.lan == true || !trying.add(key)) return
        worker.launch {
            try {
                if (route.permits(true)) {
                    for (address in listOfNotNull(discovered[key], route.lan).distinct().filter { it.isNotEmpty() }) {
                        if (links[key]?.lan == true) break
                        tryConnect(key, address, true)
                    }
                }
                if (links[key] == null && route.permits(false) && route.tail.isNotEmpty()) tryConnect(key, route.tail, false)
            } finally { trying.remove(key) }
        }
    }

    private suspend fun tryConnect(key: String, address: String, lan: Boolean) {
        if (clipAddress(address) != lan || sockets.size >= routes.size + 8) return
        val socket = Socket(Proxy.NO_PROXY)
        val ready = CompletableDeferred<Unit>()
        supervise(socket, lan, key, address, ready)
        ready.await()
    }

    private fun supervise(socket: Socket, lan: Boolean, expected: String?, address: String? = null,
                          ready: CompletableDeferred<Unit>? = null) {
        sockets.add(socket)
        worker.launch {
            var link: ClipLink? = null
            val deadline = worker.launch { delay(8000); runCatching { socket.close() } }
            try {
                val authenticated = withContext(Dispatchers.IO) {
                    if (address != null) {
                        if (lan) requireNotNull(LANDiscovery.network(app, address)).bindSocket(socket)
                        socket.connect(InetSocketAddress(address, portNumber), 2500)
                    }
                    require(clipAddress(socket.localAddress.hostAddress) == lan && clipAddress(socket.inetAddress.hostAddress) == lan)
                    if (lan) require(LANDiscovery.hasLAN(app, socket.inetAddress.hostAddress))
                    socket.tcpNoDelay = true
                    socket.soTimeout = 7000
                    val wire = ClipWire(socket)
                    val key = wire.authenticate(identity, expected) { routes[it]?.permits(lan) == true }
                    socket.soTimeout = 60000
                    ClipLink(key, lan, (identity.key < key) == (expected != null), wire)
                }
                deadline.cancel()
                val old = links[authenticated.key]
                if (old != null && old.rank >= authenticated.rank) return@launch
                links[authenticated.key] = authenticated
                link = authenticated
                old?.close()
                connected(authenticated)
                ready?.complete(Unit)
                coroutineScope {
                    val heartbeat = launch {
                        while (isActive) {
                            delay(15000)
                            val watchdog = launch { delay(15000); authenticated.wire.close() }
                            try { authenticated.wire.send(ClipMessage("ping")) } finally { watchdog.cancel() }
                        }
                    }
                    try {
                        while (isActive) {
                            val packet = authenticated.wire.read()
                            if (links[authenticated.key] !== authenticated) break
                            when (packet.op) {
                                "ping" -> Unit
                                "data", "error" -> authenticated.deliver(packet)
                                else -> message(authenticated, packet)
                            }
                        }
                    } finally { authenticated.wire.close(); heartbeat.cancel() }
                }
            } catch (_: Exception) {
                // Untrusted discovery records and inbound probes are expected. Never log frame contents.
            } finally {
                deadline.cancel()
                link?.let { peer ->
                    if (links[peer.key] === peer) {
                        links.remove(peer.key)
                        disconnected(peer)
                    }
                    peer.close()
                }
                sockets.remove(socket)
                runCatching { socket.close() }
                ready?.complete(Unit)
            }
        }
    }

    private fun publish() {
        val listener = object : NsdManager.RegistrationListener {
            override fun onRegistrationFailed(info: NsdServiceInfo, error: Int) = Unit
            override fun onUnregistrationFailed(info: NsdServiceInfo, error: Int) = Unit
            override fun onServiceRegistered(info: NsdServiceInfo) = Unit
            override fun onServiceUnregistered(info: NsdServiceInfo) = Unit
        }
        registration = listener
        runCatching {
            nsd?.registerService(NsdServiceInfo().apply {
                serviceName = clipServiceName(identity.key)
                serviceType = clipServiceType
                port = portNumber
            }, NsdManager.PROTOCOL_DNS_SD, listener)
        }
    }
    private fun unpublish() {
        registration?.let { runCatching { nsd?.unregisterService(it) } }
        registration = null
    }
    private fun discover() {
        val manager = nsd ?: return
        val names = routes.filterValues { it.permits(true) }.keys.associateBy { clipServiceName(it).lowercase() }
        val current = mutableMapOf<String, NsdServiceInfo>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) = Unit
            override fun onDiscoveryStopped(type: String) = Unit
            override fun onStopDiscoveryFailed(type: String, error: Int) = Unit
            override fun onStartDiscoveryFailed(type: String, error: Int) {
                worker.launch { problem("未能自动发现，请手动填写对端地址。") }
            }
            override fun onServiceLost(info: NsdServiceInfo) {
                val key = clipInstanceBase(info.serviceName)?.let(names::get) ?: return
                worker.launch {
                    if (current[key]?.serviceName.equals(info.serviceName, ignoreCase = true)) {
                        current.remove(key)
                        discovered.remove(key)
                    }
                }
            }
            override fun onServiceFound(info: NsdServiceInfo) {
                val key = clipInstanceBase(info.serviceName)?.let(names::get) ?: return
                worker.launch {
                    val previous = current.put(key, info)
                    if (found.trySend(key to info).isFailure) {
                        if (previous == null) current.remove(key) else current[key] = previous
                    }
                }
            }
        }
        lock = runCatching {
            app.getSystemService(WifiManager::class.java)?.createMulticastLock("OrbitClipboard")?.apply { acquire() }
        }.getOrNull()
        browser = listener
        runCatching { manager.discoverServices("$clipServiceType.", NsdManager.PROTOCOL_DNS_SD, listener) }
            .onFailure { problem("未能自动发现，请手动填写对端地址。") }
        suspend fun resolve(info: NsdServiceInfo) = withTimeoutOrNull(4500) {
            suspendCancellableCoroutine<NsdServiceInfo?> { wait ->
                runCatching {
                    manager.resolveService(info, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(service: NsdServiceInfo, error: Int) { wait.resume(null) }
                        override fun onServiceResolved(service: NsdServiceInfo) { wait.resume(service) }
                    })
                }.onFailure { wait.resume(null) }
            }
        }
        worker.launch {
            // Older Android versions share one resolver with Core discovery.
            // A busy resolver may not issue another onServiceFound callback.
            for ((key, info) in found) {
                if (current[key] !== info) continue
                var resolved = resolve(info)
                if (resolved == null) {
                    delay(750)
                    if (current[key] !== info) continue
                    resolved = resolve(info)
                }
                if (resolved == null || resolved.port != portNumber || current[key] !== info) continue
                val addresses = if (android.os.Build.VERSION.SDK_INT >= 34) resolved.hostAddresses else listOfNotNull(resolved.host)
                val ip = addresses.filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress }
                    .firstOrNull { LANDiscovery.hasLAN(app, it) } ?: continue
                discovered[key] = ip
                dial(key)
            }
        }
    }
}
