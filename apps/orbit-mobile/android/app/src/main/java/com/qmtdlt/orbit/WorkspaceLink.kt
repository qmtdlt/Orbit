@file:Suppress("DEPRECATION")
package com.qmtdlt.orbit

import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import androidx.compose.runtime.*
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.*
import kotlinx.serialization.*
import kotlinx.serialization.json.JsonObject
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.modes.ChaCha20Poly1305
import org.bouncycastle.crypto.params.*

internal fun epochNow() = System.currentTimeMillis() / 1000
private val random = SecureRandom()
private fun randomBytes(count: Int) = ByteArray(count).also { random.nextBytes(it) }

// CryptoKit ChaChaPoly.SealedBox.combined = nonce || ciphertext || 16-byte authentication tag.
private fun box(encrypt: Boolean, content: ByteArray, key: ByteArray, aad: ByteArray = byteArrayOf()): ByteArray {
    if (!encrypt && content.size < 28) throw JoinLink.invalid
    val nonce = if (encrypt) randomBytes(12) else content.copyOfRange(0, 12)
    val input = if (encrypt) content else content.copyOfRange(12, content.size)
    val cipher = ChaCha20Poly1305()
    cipher.init(encrypt, AEADParameters(KeyParameter(key), 128, nonce, aad))
    val output = ByteArray(cipher.getOutputSize(input.size))
    val n = cipher.processBytes(input, 0, input.size, output, 0)
    cipher.doFinal(output, n)
    return if (encrypt) nonce + output else output
}

@Serializable data class JoinLink(val key: String, val transport: String, val name: String, val expires: Long,
                                 val deviceKind: String? = null) {
    val id get() = key
    val code get() = (key.unbase64() + transport.unbase64()).sha256().hex().take(8).uppercase()
    val service get() = "Orbit-" + transport.unbase64().hex().take(20)
    val valid get() = expires in (epochNow() + 1)..(epochNow() + 150) && key.unbase64().size == 32 &&
        transport.unbase64().size == 32 && name.isNotBlank() && name.codePointCount(0, name.length) <= 48
    companion object {
        const val type = "_orbit-join._tcp"
        const val request = "orbit://workspace/join#"
        const val response = "orbit://workspace/accept#"
        val invalid get() = OrbitFailure("链接无效或已过期。请在新设备上重新生成。")
        fun encode(data: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(data)
        fun decode(input: String, prefix: String): ByteArray {
            val value = input.trim()
            if (!value.startsWith(prefix) || value.length >= (if (prefix == request) 2048 else 256 * 1024)) throw invalid
            return try { Base64.getUrlDecoder().decode(value.drop(prefix.length)) } catch (_: Exception) { throw invalid }
        }
        fun parse(string: String): JoinLink = runCatching {
            strictWire.decodeFromString<JoinLink>(decode(string, request).decodeToString()).takeIf { it.valid }
        }.getOrNull() ?: throw invalid
    }
    fun secret(local: X25519PrivateKeyParameters, remote: ByteArray): ByteArray {
        if (remote.size != 32) throw invalid
        val raw = ByteArray(32)
        local.generateSecret(X25519PublicKeyParameters(remote, 0), raw, 0)
        return ByteArray(32).also {
            HKDFBytesGenerator(SHA256Digest()).apply {
                init(HKDFParameters(raw, key.unbase64(), "orbit-join-v1".toByteArray()))
                generateBytes(it, 0, 32)
            }
            raw.fill(0)
        }
    }
    fun seal(envelope: SignedRoster, secret: ByteArray, sender: ByteArray) =
        sender + box(true, json.encodeToString(envelope).toByteArray(), secret)
    fun open(data: ByteArray, local: X25519PrivateKeyParameters): SignedRoster {
        if (data.size !in 61..(180 * 1024)) throw invalid
        val secret = secret(local, data.copyOfRange(0, 32))
        val clear = box(false, data.copyOfRange(32, data.size), secret)
        return json.decodeFromString(clear.decodeToString())
    }
}

class WorkspaceTransfer(private val store: DeviceStore) {
    var request by mutableStateOf<JoinLink?>(null)
        private set
    var link by mutableStateOf("")
        private set
    var reply by mutableStateOf("")
        private set
    var incoming by mutableStateOf<SignedRoster?>(null)
        private set
    var incomingRoster by mutableStateOf<SpaceRoster?>(null)
        private set
    var message by mutableStateOf<String?>(null)
    private var signing: Ed25519PrivateKeyParameters? = null
    private var transport: X25519PrivateKeyParameters? = null
    private var listener: ServerSocket? = null
    private var publication: NsdManager.RegistrationListener? = null
    private val nsd get() = requireNotNull(store.app.getSystemService(NsdManager::class.java))
    private var outgoing: Job? = null
    private val peers = ConcurrentHashMap.newKeySet<Socket>()
    private var expiry: Job? = null
    private val manual = "局域网不可用，请粘贴管理端返回的确认链接。"

    fun start(name: String) {
        stop()
        val signer = Ed25519PrivateKeyParameters(random)
        val ephemeral = X25519PrivateKeyParameters(random)
        val join = JoinLink(signer.generatePublicKey().encoded.base64(), ephemeral.generatePublicKey().encoded.base64(),
            name.trim(), epochNow() + 120, deviceKind = store.workspaceDeviceKind)
        if (!join.valid) fail("请填写 1 到 48 个字符的设备名称。")
        signing = signer
        transport = ephemeral
        request = join
        link = JoinLink.request + JoinLink.encode(json.encodeToString(join).toByteArray())
        expiry = store.scope.launch { delay(120000); stop(); message = "加入链接已过期，请重新生成。" }
        store.scope.launch {
            try {
                val server = withContext(Dispatchers.IO) { ServerSocket(0) }
                if (request != join || incoming != null) { server.close(); return@launch }
                listener = server
                val callback = object : NsdManager.RegistrationListener {
                    override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) {
                        store.scope.launch { if (request == join) message = manual }
                    }
                    override fun onServiceRegistered(info: NsdServiceInfo) = Unit
                    override fun onServiceUnregistered(info: NsdServiceInfo) = Unit
                    override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) = Unit
                }
                publication = callback
                nsd.registerService(NsdServiceInfo().apply {
                    serviceName = join.service
                    serviceType = JoinLink.type
                    port = server.localPort
                }, NsdManager.PROTOCOL_DNS_SD, callback)
                while (request == join && !server.isClosed) {
                    val peer = withContext(Dispatchers.IO) { server.accept() }
                    if (request != join || peers.size >= 4 || LANDiscovery.network(store.app, peer.inetAddress.hostAddress) == null)
                        peer.close()
                    else {
                        peers.add(peer)
                        launch { read(peer, join) }
                    }
                }
            } catch (_: Exception) { if (request == join && incoming == null) { closeListener(); message = manual } }
        }
    }
    private suspend fun read(peer: Socket, join: JoinLink) = coroutineScope {
        val timeout = launch { delay(8000); runCatching { peer.close() } }
        try {
            val packet = withContext(Dispatchers.IO) {
                peer.soTimeout = 8000
                val output = ByteArrayOutputStream()
                val bytes = ByteArray(16384)
                peer.getInputStream().use { input ->
                    while (true) {
                        val n = input.read(bytes)
                        if (n < 0) break
                        if (output.size() + n > 180 * 1024) throw JoinLink.invalid
                        output.write(bytes, 0, n)
                    }
                }
                output.toByteArray()
            }
            if (join == request && peer in peers) open(packet)
        } catch (_: Exception) {
            // Ignore incomplete or unauthenticated discovery traffic.
        } finally {
            timeout.cancel()
            peers.remove(peer)
            runCatching { peer.close() }
        }
    }
    fun open(data: ByteArray) {
        val join = request?.takeIf { it.valid && incoming == null } ?: throw JoinLink.invalid
        val envelope = join.open(data, transport ?: throw JoinLink.invalid)
        val roster = envelope.verified()
        if (roster.clients.none { it.key == join.id }) throw JoinLink.invalid
        incoming = envelope
        incomingRoster = roster
        message = null
        closeListener()
    }
    fun accept() {
        val envelope = incoming ?: throw JoinLink.invalid
        val key = signing ?: throw JoinLink.invalid
        if (request?.valid != true) throw JoinLink.invalid
        store.workspace.join(envelope, key.encoded.base64())
        stop()
    }
    fun approve(join: JoinLink, prompt: Boolean) {
        if (!join.valid) throw JoinLink.invalid
        val ephemeral = X25519PrivateKeyParameters(random)
        val secret = join.secret(ephemeral, join.transport.unbase64())
        val envelope = store.workspace.authorize(join, prompt)
        val packet = join.seal(envelope, secret, ephemeral.generatePublicKey().encoded)
        reply = JoinLink.response + JoinLink.encode(packet)
        message = null
        outgoing?.cancel()
        outgoing = store.scope.launch {
            runCatching {
                withTimeout(10000) {
                    val info = discover(join)
                    val address = info.host ?: return@withTimeout
                    val network = LANDiscovery.network(store.app, address.hostAddress) ?: return@withTimeout
                    withContext(Dispatchers.IO) {
                        network.socketFactory.createSocket().use { socket ->
                            socket.connect(InetSocketAddress(address, info.port), 3500)
                            socket.getOutputStream().write(packet)
                            socket.shutdownOutput()
                        }
                    }
                }
            }
        }
    }
    private suspend fun discover(join: JoinLink): NsdServiceInfo {
        val found = CompletableDeferred<NsdServiceInfo>()
        val callback = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(type: String, code: Int) { found.completeExceptionally(IOException()) }
            override fun onStopDiscoveryFailed(type: String, code: Int) = Unit
            override fun onDiscoveryStarted(type: String) = Unit
            override fun onDiscoveryStopped(type: String) = Unit
            override fun onServiceLost(info: NsdServiceInfo) = Unit
            override fun onServiceFound(info: NsdServiceInfo) {
                if (info.serviceName != join.service || found.isCompleted) return
                runCatching {
                    nsd.resolveService(info, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo, code: Int) = Unit
                        override fun onServiceResolved(info: NsdServiceInfo) { found.complete(info) }
                    })
                }
            }
        }
        nsd.discoverServices(JoinLink.type, NsdManager.PROTOCOL_DNS_SD, callback)
        return try { found.await() } finally { runCatching { nsd.stopServiceDiscovery(callback) } }
    }
    fun clearReply() { reply = ""; outgoing = null }
    private fun closeListener() {
        publication?.let { runCatching { nsd.unregisterService(it) } }
        publication = null
        runCatching { listener?.close() }
        listener = null
        peers.forEach { runCatching { it.close() } }
        peers.clear()
    }
    fun stop() {
        expiry?.cancel()
        closeListener()
        outgoing?.cancel()
        outgoing = null
        request = null
        signing = null
        transport = null
        link = ""
        reply = ""
        incoming = null
        incomingRoster = null
        message = null
    }
}

@Serializable data class SpaceInvite(val root: String, val host: String, val origin: String,
    val policy: ConnectionPolicy, val lan: LANIdentity? = null, val prompt: Boolean, val expires: Long,
    private val seed: String) {
    constructor(root: String, relay: SpaceHost, prompt: Boolean) : this(root, relay.id, relay.origin, relay.policy,
        relay.lan.takeUnless { relay.policy == ConnectionPolicy.tailscaleOnly }, prompt, epochNow() + 120, randomBytes(32).base64())
    val valid get() = expires in (epochNow() + 1)..(epochNow() + 150) && seed.unbase64().size == 32 &&
        root.unbase64().size == 32 && host.isNotEmpty() && validSpaceOrigin(origin) &&
        (policy != ConnectionPolicy.lanOnly || lan != null) &&
        (lan == null || (lan.port in 1..65535 && lan.key.matches(Regex("[a-f0-9]{64}"))))
    val fingerprint get() = root.digest().take(10).uppercase()
    fun url(): String {
        val link = prefix + JoinLink.encode(json.encodeToString(this).toByteArray())
        if (!valid || link.length > 1800) throw invalid
        return link
    }
    companion object {
        const val prefix = "orbit://workspace/invite#"
        val invalid get() = OrbitFailure("邀请无效或已过期，请让管理端重新邀请。")
        fun parse(link: String): SpaceInvite = runCatching {
            if (link.length > 1800) throw invalid
            strictWire.decodeFromString<SpaceInvite>(JoinLink.decode(link, prefix).decodeToString()).takeIf { it.valid }
        }.getOrNull() ?: throw invalid
        fun id(link: String) = link.toByteArray().sha256().base64()
    }
    fun seal(join: JoinLink, id: String) = box(true, json.encodeToString(join).toByteArray(), seed.unbase64(), id.toByteArray())
    fun open(packet: ByteArray, id: String): JoinLink {
        val clear = box(false, packet, seed.unbase64(), id.toByteArray())
        val join = json.decodeFromString<JoinLink>(clear.decodeToString())
        if (!valid || !join.valid || join.expires != expires) throw invalid
        return join
    }
}

// Only the invite exchange can replay the same encrypted request. After a failed
// Wi-Fi race or LAN transfer, give the original HTTPS endpoint one full attempt.
internal fun shouldRetryInvitationViaTailscale(policy: ConnectionPolicy, lastEndpoint: OrbitEndpoint?) =
    policy == ConnectionPolicy.automatic && lastEndpoint?.isLAN != false

class WorkspaceInvitation(private val store: DeviceStore) {
    @Serializable private data class Packet(val request: String? = null, val reply: String? = null)
    var link by mutableStateOf("")
        private set
    var offered by mutableStateOf<SpaceInvite?>(null)
        private set
    var busy by mutableStateOf(false)
        private set
    var notice by mutableStateOf<String?>(null)
        private set
    var failure by mutableStateOf<String?>(null)
        private set
    var joinStep by mutableStateOf("")
        private set
    internal var joinReport by mutableStateOf<ConnectionReport?>(null)
        private set
    private var exchange: Job? = null
    private var offerID = ""
    fun cancel() {
        if (busy && offered != null) joinReport?.record("已停止加入")
        exchange?.cancel()
        exchange = null
        link = ""
        offered = null
        offerID = ""
        busy = false
        notice = null
        failure = null
    }
    fun prepare(url: String) {
        val parsed = SpaceInvite.parse(url)
        cancel()
        joinReport = null
        offered = parsed
        offerID = SpaceInvite.id(url)
    }
    private fun run(work: suspend () -> String) {
        busy = true
        failure = null
        notice = null
        exchange = store.scope.launch(start = CoroutineStart.LAZY) {
            try {
                val result = work()
                ensureActive()
                notice = result
                offered = null
            } catch (e: Exception) {
                ensureActive()
                notice = null
                failure = if (e is CancellationException) "连接已中断，请重新连接。" else e.reason()
            } finally {
                if (isActive) { link = ""; busy = false; exchange = null }
            }
        }.also { it.start() }
    }
    fun invite(prompt: Boolean) {
        if (busy) return
        run {
            val space = store.workspace
            val roster = space.roster?.takeIf { space.owner && it.clients.size < 64 } ?: fail("无法邀请，请检查管理端和客户端数量。")
            val relays = roster.hosts.filter { !it.removed && space.confirmed[it.id] != null }
            var lastError: Exception? = null
            for (relay in relays) {
                val device = store.devices.find {
                    it.record.credentials.origin == relay.origin && it.hostInfo["workspaceHost"] == relay.id &&
                        it.hostInfo["workspaceInvite"] == "1" && it.record.workspaceHost == null
                } ?: continue
                val invitation = SpaceInvite(roster.root, relay, prompt)
                val url = invitation.url()
                val id = SpaceInvite.id(url)
                suspend fun call(action: String, reply: String? = null) = device.request<Packet>("v1/workspace/invite",
                    fields("action" to action, "id" to id, "reply" to reply))
                try { call("open") } catch (e: Exception) {
                    currentCoroutineContext().ensureActive()
                    lastError = e
                    continue
                }
                currentCoroutineContext().ensureActive()
                link = url
                while (invitation.valid) {
                    delay(1000)
                    if (store.backgrounded) continue
                    val packet = try { call("poll").request?.unbase64() ?: continue }
                    catch (_: IOException) { continue }
                    catch (e: CancellationException) { currentCoroutineContext().ensureActive(); if (!device.isPaired) throw e; continue }
                    currentCoroutineContext().ensureActive()
                    val join = invitation.open(packet, id)
                    if (!space.owner || space.roster?.root != invitation.root ||
                        space.roster?.hosts?.any { it.id == relay.id && !it.removed } != true) throw SpaceInvite.invalid
                    val ephemeral = X25519PrivateKeyParameters(random)
                    val key = join.secret(ephemeral, join.transport.unbase64())
                    val signed = space.authorize(join, prompt)
                    val reply = join.seal(signed, key, ephemeral.generatePublicKey().encoded).base64()
                    link = ""
                    // Retry only the already signed reply. Never grant membership twice.
                    while (invitation.valid) {
                        if (store.backgrounded) { delay(1000); continue }
                        try {
                            call("reply", reply)
                            return@run "已授权「${join.name}」"
                        } catch (_: IOException) { delay(1000) }
                        catch (_: CancellationException) { currentCoroutineContext().ensureActive(); if (!device.isPaired) break; delay(1000) }
                        catch (_: Exception) { break }
                    }
                    fail("已授权「${join.name}」，但未确认送达。若加入失败，请移除该客户端后再邀请。")
                }
                fail("邀请已过期，请重新生成。")
            }
            throw lastError ?: OrbitFailure("请至少连接一台支持邀请的新版 Orbit Core，或使用旧版加入方式。")
        }
    }
    fun accept(name: String) {
        val invitation = offered ?: return
        if (busy || store.workspace.hasIdentity) return
        val id = offerID
        run {
            val signing = Ed25519PrivateKeyParameters(random)
            val ephemeral = X25519PrivateKeyParameters(random)
            val join = JoinLink(signing.generatePublicKey().encoded.base64(), ephemeral.generatePublicKey().encoded.base64(),
                name.trim(), invitation.expires, deviceKind = store.workspaceDeviceKind)
            if (!invitation.valid) throw SpaceInvite.invalid
            if (!join.valid) fail("请填写 1 到 48 个字符的设备名称。")
            val body = fields("id" to id, "request" to invitation.seal(join, id).base64())
            val report = ConnectionReport(store.app, invitation.policy, "加入工作空间")
            joinReport = report
            val reply = awaitReply(invitation, body, report)
            currentCoroutineContext().ensureActive()
            if (!invitation.valid) throw SpaceInvite.invalid
            try {
                val envelope = join.open(reply.unbase64(), ephemeral)
                val roster = envelope.verified(invitation.root)
                val member = roster.clients.find { it.key == join.id } ?: throw SpaceInvite.invalid
                if (member.name != join.name || member.prompt != invitation.prompt || member.access != null ||
                    roster.hosts.none { it.id == invitation.host && !it.removed && it.origin == invitation.origin })
                    throw SpaceInvite.invalid
                store.workspace.join(envelope, signing.encoded.base64())
            } catch (e: Exception) {
                report.record("授权验证或本机保存失败")
                throw e
            }
            report.record("已加入工作空间")
            "已加入工作空间"
        }
    }

    private suspend fun awaitReply(invitation: SpaceInvite, body: JsonObject, report: ConnectionReport): String {
        val host = PairedHost(Credentials(invitation.origin, ""), policy = invitation.policy, lan = invitation.lan)
        val router = HostRouter(store.app, store.scope)
        var direct = false
        var waiting = false
        var retries = 0
        joinStep = "正在连接邀请电脑…"
        report.record("开始连接邀请电脑")
        try {
            while (invitation.valid) {
                currentCoroutineContext().ensureActive()
                var endpoint: OrbitEndpoint? = null
                val packet = try {
                    val sessions = router.sessions(if (direct) host.copy(policy = ConnectionPolicy.tailscaleOnly) else host)
                    endpoint = sessions.endpoint
                    val remaining = invitation.expires * 1000 - System.currentTimeMillis()
                    if (remaining <= 0) break
                    if (!waiting) joinStep = "正在通过${endpoint.label}提交申请…"
                    val data = OrbitHTTP.fetch("workspace/invite", body, endpoint.url, null, sessions.transfers,
                        minOf(10000L, remaining), invitation.origin).data
                    json.decodeFromString<Packet>(data.decodeToString())
                } catch (e: IOException) {
                    currentCoroutineContext().ensureActive()
                    router.reset()
                    val path = endpoint?.label ?: if (host.policy == ConnectionPolicy.lanOnly) "局域网探测" else "智能选路"
                    val issue = connectionIssue(e)
                    direct = shouldRetryInvitationViaTailscale(host.policy, endpoint)
                    report.record("$path · $issue")
                    retries++
                    notice = "$path · $issue。" + when {
                        direct -> "正在改用 Tailscale。"
                        host.policy == ConnectionPolicy.lanOnly -> "请检查是否与电脑在同一局域网。"
                        else -> "请检查本机 Tailscale 是否连接，并允许 Orbit 通过。"
                    }
                    joinStep = "正在重连 · 第 ${retries} 次"
                    delay(if (direct) 250L else 2000L)
                    continue
                } catch (e: Exception) {
                    currentCoroutineContext().ensureActive()
                    report.record("${endpoint?.label ?: host.policy.title} · ${connectionIssue(e)}")
                    throw e
                }
                currentCoroutineContext().ensureActive()
                val route = requireNotNull(endpoint).label
                if (packet.reply != null) {
                    report.record("$route · 收到管理端回复")
                    return packet.reply
                }
                if (!waiting || notice != null) report.record("$route · 电脑已收到申请，等待管理端回复")
                waiting = true
                notice = null
                joinStep = "电脑已收到申请，请在管理端邀请页确认"
                delay(1000)
            }
            val detail = if (waiting) "申请已送达，但未收到授权回复" else "未能确认申请送达"
            report.record("邀请过期 · $detail")
            fail("$detail，邀请已过期。请让管理端重新邀请。")
        } finally { router.reset() }
    }
}
