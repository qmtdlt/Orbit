package com.qmtdlt.orbit

import android.os.SystemClock
import androidx.compose.runtime.*
import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.serialization.Serializable

private const val transferPath = "v1/workspace/quick-prompts"

@Serializable internal data class QuickPromptRequest(val id: String, val peer: String)
@Serializable internal data class SharedPrompt(val title: String, val text: String)
@Serializable private data class PullResult(val state: String, val items: List<SharedPrompt>? = null)

internal fun List<SharedPrompt>.validated(): List<SharedPrompt> {
    var size = 0L
    for (item in this) {
        if (item.title.isBlank() || item.text.isBlank()) fail("快捷提示词的标题和正文不能为空。")
        size += item.title.toByteArray().size.toLong() + item.text.toByteArray().size
        if (size > 512 * 1024 || this.size > 1000) fail("快捷提示词最多 1000 条，标题和正文合计不能超过 512 KiB。")
    }
    return this
}

internal fun List<SharedPrompt>.localPrompts(): List<QuickPrompt> {
    if (isEmpty()) fail("来源设备没有快捷提示词，本机内容已保留。")
    return validated().map { QuickPrompt(title = it.title, text = it.text) }
}

internal data class PromptPeer(val key: String, val name: String, val device: WorkspaceDevice, val owner: Boolean = false) {
    val title get() = if (device.title == name) name else "$name · ${device.title}"
}

internal fun SpaceRoster.promptPeers(local: String): List<PromptPeer> = buildList {
    if (local != root && clients.none { it.key == local }) return@buildList
    if (root != local) add(PromptPeer(root, "管理端", WorkspaceDevice.client(ownerDeviceKind), owner = true))
    for (client in clients) if (client.key != local && client.key != root) {
        add(PromptPeer(client.key, client.name, WorkspaceDevice.client(client.deviceKind, client.name)))
    }
}

internal data class PromptExchange(val root: String, val local: String, val peer: String, val id: String) {
    fun permits(roster: SpaceRoster?, host: String): Boolean {
        if (roster == null || root != roster.root || peer == local || roster.hosts.none { it.id == host && !it.removed }) return false
        fun allowed(key: String) = key == root || roster.clients.any { it.key == key && it.effective(host) != HostAccess.deny }
        return allowed(local) && allowed(peer)
    }
}

// Only transfer a user-approved copy. Connections keep their own LAN/Tailscale policy and authentication.
internal class QuickPromptTransfer(private val store: DeviceStore) {
    private val space get() = store.workspace
    val peers get() = space.roster?.promptPeers(space.localKey).orEmpty()
    private val incoming = mutableStateMapOf<Connection, PromptExchange>()
    private val answered = mutableMapOf<PromptExchange, Long>()
    var error by mutableStateOf<String?>(null)
    val waiting get() = incoming.entries.firstOrNull { (core, request) -> connected(core, request) }?.value

    private fun connected(core: Connection, exchange: PromptExchange): Boolean {
        if (!core.isPaired || exchange.local != space.localKey) return false
        val host = space.computer(core) ?: return false
        return !space.paused(host.id) && exchange.permits(space.roster, host.id) &&
            (core.hostInfo["workspaceHost"] ?: host.id) == host.id
    }
    fun available(exchange: PromptExchange) = store.devices.any { connected(it, exchange) }

    fun observe(core: Connection, root: String, request: QuickPromptRequest?) {
        val now = SystemClock.elapsedRealtime()
        answered.entries.removeAll { it.value <= now }
        if (request == null || !request.id.matches(Regex("[a-zA-Z0-9_-]{16,80}"))) {
            incoming.remove(core)
            return
        }
        val exchange = PromptExchange(root, space.localKey, request.peer, request.id)
        if (exchange in answered || !connected(core, exchange)) {
            incoming.remove(core)
            return
        }
        if (!incoming.containsValue(exchange)) store.scope.launch {
            delay(90_000)
            if (incoming.containsValue(exchange)) retire(exchange)
        }
        incoming[core] = exchange
    }

    private fun retire(exchange: PromptExchange) {
        incoming.filterValues { it == exchange }.keys.forEach { incoming.remove(it) }
        answered[exchange] = SystemClock.elapsedRealtime() + 120_000
    }

    fun forget(core: Connection) { incoming.remove(core) }

    fun clear() {
        incoming.clear()
        answered.clear()
        error = null
    }

    fun respond(exchange: PromptExchange, allow: Boolean) {
        val targets = incoming.filterValues { it == exchange }.keys.toList()
        if (targets.isEmpty() || store.backgrounded) return
        val items = if (allow) try {
            store.quickPrompts.shareable()
        } catch (e: OrbitFailure) {
            error = e.message
            null
        } else null
        retire(exchange)
        store.scope.launch {
            val body = fields("action" to if (items != null) "reply" else "reject", "root" to exchange.root,
                "id" to exchange.id, "peer" to exchange.peer, "items" to items?.wire())
            for (core in targets) {
                ensureActive()
                if (store.backgrounded || !connected(core, exchange)) continue
                // One common Core suffices. Only try another if this request has expired or the route failed.
                val sent = runCatching { withTimeoutOrNull(10_000) { core.request<PullResult>(transferPath, body) } }.getOrNull()
                if (sent?.state == (if (items == null) "rejected" else "ready")) return@launch
            }
            if (allow && items != null && space.roster?.root == exchange.root)
                error = "请求已失效或电脑无法连接，请让对方重新拉取。"
        }
    }

    private suspend fun poll(core: Connection, exchange: PromptExchange): PullResult {
        val info = core.refreshHost(true)
        if (info["quickPromptPull"] != "1") fail("请更新工作空间电脑上的 Orbit Core 后重试。")
        if (!connected(core, exchange) || info["workspaceHost"] != space.computer(core)?.id)
            fail("工作空间已变化，请重新选择设备。")
        try {
            var result = core.request<PullResult>(transferPath, fields("action" to "request",
                "id" to exchange.id, "root" to exchange.root, "peer" to exchange.peer))
            while (connected(core, exchange)) {
                when (result.state) {
                    "ready", "rejected" -> return result
                    "pending" -> delay(2_000)
                    else -> fail("拉取请求已失效，请重试。")
                }
                if (!connected(core, exchange)) break
                try {
                    result = core.request(transferPath, fields("action" to "poll", "id" to exchange.id, "root" to exchange.root))
                } catch (_: IOException) { currentCoroutineContext().ensureActive() }
            }
            fail("工作空间已变化，请重新选择设备。")
        } finally {
            // Retire pending requests even when the settings sheet closes or another Core replies first.
            store.scope.launch {
                if (core.isPaired && space.roster?.root == exchange.root && space.localKey == exchange.local)
                    runCatching { core.fetch(transferPath, fields("action" to "cancel", "root" to exchange.root, "id" to exchange.id)) }
            }
        }
    }

    suspend fun pull(exchange: PromptExchange): List<QuickPrompt> {
        val targets = store.devices.filter { connected(it, exchange) }
        if (targets.isEmpty()) fail("两台设备需要连接同一台已授权的工作空间电脑。")
        val result: PullResult = withTimeoutOrNull(90_000) {
            val responses = Channel<Result<PullResult>>(targets.size)
            val jobs = targets.map { core ->
                launch { responses.trySend(runCatching { poll(core, exchange) }) }
            }
            var message: String? = null
            try {
                repeat(targets.size) {
                    val reply = responses.receive()
                    reply.getOrNull()?.let { return@withTimeoutOrNull it }
                    val cause = reply.exceptionOrNull()
                    if (cause != null && cause !is CancellationException && (cause is OrbitFailure || message == null))
                        message = cause.reason()
                }
                fail(message ?: "没有可用的工作空间电脑，请检查连接后重试。")
            } finally { jobs.forEach { it.cancel() } }
        } ?: fail("等待超时。请在来源设备上打开新版 Orbit，再重新拉取。")
        if (!available(exchange)) fail("工作空间已变化，请重新选择设备。")
        return when (result.state) {
            "ready" -> result.items.orEmpty().localPrompts()
            "rejected" -> fail("对方拒绝了本次拉取。")
            else -> fail("拉取请求已失效，请重试。")
        }
    }
}
