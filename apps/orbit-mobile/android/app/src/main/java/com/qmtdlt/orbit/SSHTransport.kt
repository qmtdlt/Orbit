package com.qmtdlt.orbit

import com.jcraft.jsch.ChannelShell
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.Session
import com.jcraft.jsch.SocketFactory
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.URI
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.serialization.Serializable

@Serializable data class SSHProfile(val lanAddress: String, val port: Int, val username: String,
                                    val password: String, val fingerprint: String? = null)
data class SSHDestination(val host: String, val route: Route) {
    enum class Route(val title: String) { lan("局域网"), tailscale("Tailscale") }
    val label get() = route.title
    companion object {
        suspend fun routes(core: Connection, profile: SSHProfile): List<SSHDestination> {
            val routes = mutableListOf<SSHDestination>()
            val context = core.store.app
            val policy = core.policy
            if (policy != ConnectionPolicy.tailscaleOnly && LANDiscovery.hasLAN(context)) {
                val lan = core.record.lan
                val address = profile.lanAddress.ifEmpty { null } ?: core.connectedLANAddress ?: lan?.let {
                    val discovery = HostRouter(context, core.scope)
                    try {
                        val sessions = runCatching { discovery.sessions(core.record.copy(policy = ConnectionPolicy.lanOnly)) }.getOrNull()
                        currentCoroutineContext().ensureActive()
                        sessions?.let { URI(it.endpoint.url).host } ?: if (profile.fingerprint == null) null else
                            lan.candidates.firstOrNull { ip -> LANDiscovery.network(context, ip) != null }
                    } finally { discovery.reset() }
                }
                if (address != null && LANDiscovery.network(context, address) != null) routes += SSHDestination(address, Route.lan)
            }
            if (policy != ConnectionPolicy.lanOnly) routes += SSHDestination(URI(core.record.credentials.origin).host, Route.tailscale)
            return routes
        }
    }
}

class SSHTransport(private val context: android.content.Context, private val profile: SSHProfile,
                   private val destination: SSHDestination, private val output: suspend (ByteArray) -> Unit,
                   private val receive: (Event) -> Unit) {
    sealed interface Event {
        data object Connecting : Event
        data class Verify(val fingerprint: String) : Event
        data object Unreachable : Event
        data object Connected : Event
        data class Closed(val message: String) : Event
    }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val stopped = AtomicBoolean()
    private val lan get() = destination.route == SSHDestination.Route.lan
    private val queue = Channel<() -> Unit>(256)
    @Volatile private var connection: Session? = null
    @Volatile private var socket: Socket? = null
    @Volatile private var shell: ChannelShell? = null
    @Volatile private var verified = false
    @Volatile private var rejected: Event? = null
    private data class Size(val columns: Int, val rows: Int)
    @Volatile private var size = Size(80, 24)
    private var sentSize = size
    private var deadline: Job? = null
    private val main = android.os.Handler(android.os.Looper.getMainLooper())

    private fun notify(event: Event) {
        main.post {
            if (event != Event.Connected || !stopped.get()) receive(event)
        }
    }
    fun start() {
        notify(Event.Connecting)
        deadline = scope.launch {
            delay(if (lan) 8000 else 20000)
            finish(if (verified) Event.Closed("SSH 登录超时。") else Event.Unreachable)
        }
        scope.launch {
            try {
                val session = open()
                if (stopped.get()) { session.disconnect(); return@launch }
                val channel = channelActive(session)
                val input = channel.inputStream
                val writer = channel.outputStream
                try {
                    channel.connect(10000)
                } catch (e: Exception) {
                    channel.disconnect()
                    if (e is SocketTimeoutException || e.cause is SocketTimeoutException) throw e
                    finish(Event.Closed("服务器拒绝打开交互式终端。"))
                    return@launch
                }
                if (!userInboundEventTriggered(channel, writer)) return@launch
                launch {
                    try { for (action in queue) action() }
                    catch (_: Exception) { finish(Event.Closed("发送失败，连接已断开。")) }
                }
                val bytes = ByteArray(16384)
                while (isActive) {
                    val n = input.read(bytes)
                    if (n == -1) break
                    if (n > 0) channelRead(bytes.copyOf(n))
                }
                finish(Event.Closed("终端会话已结束。"))
            } catch (e: Exception) { if (shell == null) errorCaught(e) else shellErrorCaught() }
        }
    }
    private fun open(): Session {
        val jsch = JSch()
        val network = if (lan) LANDiscovery.network(context, destination.host) ?: throw IOException() else null
        val session = jsch.getSession(profile.username, destination.host, profile.port)
        connection = session
        session.setSocketFactory(object : SocketFactory {
            override fun createSocket(host: String, port: Int): Socket {
                val s = network?.socketFactory?.createSocket() ?: Socket()
                socket = s
                if (stopped.get()) { s.close(); throw IOException() }
                s.connect(InetSocketAddress(host, port), if (lan) 3000 else 10000)
                return s
            }
            override fun getInputStream(socket: Socket) = socket.getInputStream()
            override fun getOutputStream(socket: Socket) = socket.getOutputStream()
        })
        session.setConfig("StrictHostKeyChecking", "yes")
        session.setConfig("PreferredAuthentications", "password")
        session.setConfig("MaxAuthTries", "1")
        session.setConfig("xdh", "com.jcraft.jsch.bc.XDH")
        session.setConfig("ssh-ed25519", "com.jcraft.jsch.bc.SignatureEd25519")
        session.setHostKeyRepository(object : HostKeyRepository by jsch.hostKeyRepository {
            override fun check(host: String, key: ByteArray) = validateHostKey(key)
        })
        nextAuthenticationType(session)
        session.connect(if (lan) 8000 else 20000)
        if (!verified || stopped.get()) { session.disconnect(); throw IOException() }
        session.setServerAliveInterval(30000)
        session.setServerAliveCountMax(3)
        return session
    }
    private fun validateHostKey(key: ByteArray): Int {
        val fingerprint = "SHA256:" + key.sha256().base64().trimEnd('=')
        rejected = when {
            stopped.get() || key.isEmpty() -> Event.Closed("无法读取 SSH 主机密钥。")
            profile.fingerprint == null -> Event.Verify(fingerprint)
            fingerprint != profile.fingerprint -> Event.Closed("主机指纹已变更，已阻止连接。请向电脑端核实，确认后再忘记旧配置并重新设置。")
            else -> null
        }
        verified = rejected == null
        return if (verified) HostKeyRepository.OK else HostKeyRepository.NOT_INCLUDED
    }
    private fun nextAuthenticationType(session: Session) {
        // No password is available for the initial fingerprint probe. A new connection
        // with strict host-key checking must match that fingerprint before userauth.
        if (profile.fingerprint != null) session.setPassword(profile.password)
    }
    private fun channelActive(session: Session): ChannelShell {
        val channel = session.openChannel("shell") as ChannelShell
        requestTerminal(channel)
        return channel
    }
    private fun requestTerminal(channel: ChannelShell) = with(channel) {
        setPty(true)
        sentSize = size
        setPtyType("xterm-256color", sentSize.columns, sentSize.rows, 0, 0)
    }
    @Volatile private var stdin: java.io.OutputStream? = null
    // JSch handles the PTY and shell requests in channel.connect(). Only publish
    // stdin once that call completed, and drop late success after a timeout/close.
    private fun userInboundEventTriggered(channel: ChannelShell, writer: java.io.OutputStream): Boolean {
        if (stopped.get() || !channel.isConnected) {
            channel.disconnect()
            shellErrorCaught()
            return false
        }
        ready(channel, writer)
        return true
    }
    private fun ready(channel: ChannelShell, writer: java.io.OutputStream) {
        deadline?.cancel()
        shell = channel
        stdin = writer
        // The initial PTY request already included a size. A window-change can
        // block waiting for a reply, so handle any intervening resize off the login path.
        if (size != sentSize) queue.trySend { sendSize() }
        notify(Event.Connected)
    }
    fun send(bytes: ByteArray) {
        val stream = stdin ?: return
        if (!queue.trySend { stream.write(bytes); stream.flush() }.isSuccess)
            finish(Event.Closed("终端输入过快，已断开以避免丢失输入。"))
    }
    fun resize(columns: Int, rows: Int) {
        if (columns !in 1..4096 || rows !in 1..4096) return
        size = Size(columns, rows)
        if (shell != null) queue.trySend { sendSize() }
    }
    private fun sendSize() {
        val current = size
        if (current == sentSize) return
        shell?.setPtySize(current.columns, current.rows, 0, 0)
        sentSize = current
    }
    private suspend fun channelRead(bytes: ByteArray) = withContext(Dispatchers.Main.immediate) { output(bytes) }
    private fun errorCaught(e: Exception) {
        finish(rejected ?: when {
            !verified -> Event.Unreachable
            e is SocketTimeoutException || e.cause is SocketTimeoutException -> Event.Closed("SSH 登录超时。")
            e is JSchException && e.message?.contains("Auth fail") == true ->
                Event.Closed(if (e.message?.contains("password") == false) "此电脑不接受 SSH 密码登录。" else "登录失败，请检查用户名、密码及电脑的登录权限。")
            else -> Event.Closed("无法打开 SSH 会话，请检查服务器配置。")
        })
    }
    private fun shellErrorCaught() {
        finish(Event.Closed("终端连接已中断。"))
    }
    fun close() = finish(null)
    private fun finish(event: Event?) {
        if (!stopped.compareAndSet(false, true)) return
        deadline?.cancel()
        stdin = null
        queue.close()
        if (event != null) notify(event)
        scope.launch {
            runCatching { socket?.close() }
            runCatching { shell?.disconnect() }
            runCatching { connection?.disconnect() }
            scope.cancel()
        }
    }
}
