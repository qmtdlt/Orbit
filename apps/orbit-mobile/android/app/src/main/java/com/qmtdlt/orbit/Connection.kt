package com.qmtdlt.orbit

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.SystemClock
import androidx.compose.runtime.*
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.io.IOException
import java.io.InterruptedIOException
import java.net.URI
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

@Serializable data class Credentials(val origin: String, val ticket: String)
@Serializable data class PairedHost(
    val credentials: Credentials, val name: String? = null, val nickname: String? = null,
    val os: String? = null, val policy: ConnectionPolicy = ConnectionPolicy.automatic,
    val lan: LANIdentity? = null, val workspaceHost: String? = null,
    // Local encrypted vault only. HTTP always uses credentials.ticket.
    val originalScope: String? = null, val promptScope: String? = null, val writeScope: String? = null,
    val renewal: Renewal? = null
) {
    @Serializable data class Renewal(val root: String, val member: String)
    val originKey get() = URI(credentials.origin).let { it.host.lowercase() + ":" + it.port.takeIf { p -> p > 0 }.orDefault(443) }
    private val dataKey get() = originalScope ?: credentials.ticket
    val promptKey get() = promptScope ?: dataKey
    val scopeKey get() = (originKey + "/" + dataKey).digest()
    val approvalKey get() = (originKey + "/" + promptKey).digest()
    val sshKey get() = "ssh.$scopeKey"
    fun matches(host: SpaceHost, identity: Renewal) = renewal == identity && workspaceHost == host.id &&
        !host.removed && credentials.origin == host.origin
    fun withRouteFrom(previous: PairedHost) = copy(policy = previous.policy,
        lan = if (lan != null && lan.key == previous.lan?.key) lan.copy(lastAddress = previous.lan.lastAddress) else lan)
    fun renewed(previous: PairedHost, renewedFrom: String?): PairedHost? {
        if (workspaceHost == null || previous.workspaceHost != workspaceHost || credentials.origin != previous.credentials.origin ||
            renewedFrom != previous.credentials.ticket.digest()) return null
        return withRouteFrom(previous).copy(originalScope = previous.dataKey, promptScope = previous.promptScope,
            writeScope = previous.writeScope, nickname = previous.nickname ?: nickname)
    }
    fun withWriteScope(value: String?): PairedHost {
        if (value == null || value == writeScope) return this
        val changed = writeScope != null || value == "read"
        return copy(writeScope = value, promptScope = if (changed) uuid() else promptScope)
    }
    private fun Int?.orDefault(value: Int) = this ?: value
}

class SessionPreferences(core: Connection, private val agent: ProjectAgent) {
    private val prefix = if (agent == ProjectAgent.antigravity) "orbit.last.agy." else "orbit.last."
    private val modeKey = prefix + "mode." + core.record.approvalKey
    private val store = core.store
    private val prefs = store.defaults

    // A previous conversation's config response can arrive after the user has selected another combination.
    fun pendingChoice(values: Map<String, String>): () -> Unit {
        val token = Any()
        store.latestChoice[agent] = token
        return {
            if (store.latestChoice[agent] === token) {
                val editor = prefs.edit()
                newSessionKeys.forEach { editor.putString(prefix + it, values[it]) }
                editor.apply()
                store.latestChoice.remove(agent)
            }
        }
    }
    fun rememberApproval(value: String) { prefs.edit().putString(modeKey, value).apply() }
    fun discardApproval() { prefs.edit().remove(modeKey).apply() }
    val creationFields get() = newSessionKeys.mapNotNull { k ->
        prefs.getString(prefix + k, null)?.let { k to it }
    }.toMap()
    val approval get() = prefs.getString(modeKey, null)?.let { mapOf("mode" to it) }.orEmpty()
}

class DeviceStore(val app: Application) : AndroidViewModel(app) {
    val scope get() = viewModelScope
    val defaults = app.getSharedPreferences("orbit", Context.MODE_PRIVATE)
    internal val latestChoice = mutableMapOf<ProjectAgent, Any>()
    var sendMode by mutableStateOf(ChatSendMode.entries.find { it.value == defaults.getString(ChatSendMode.preferenceKey, null) } ?: ChatSendMode.immediate)
    var autoRead by mutableStateOf(defaults.getBoolean("orbit.autoRead", false))

    val vault = Vault(app)
    val history = RecentHistory(vault)
    val home: HomeState by lazy { HomeState(this) }
    val workspace = Workspace(this)
    internal val clipboard = SharedClipboard(this)
    val notifications = CompletionNotifications(this)
    val quickPrompts = QuickPromptStore(vault)
    internal val quickPromptTransfer = QuickPromptTransfer(this)
    var devices by mutableStateOf<List<Connection>>(emptyList())
        private set
    private var suspended = emptyList<PairedHost>()
    var loaded by mutableStateOf(false)
    var notice by mutableStateOf<String?>(null)
    private var inBackground by mutableStateOf(false)
    val backgrounded get() = inBackground
    var current by mutableStateOf<Chat?>(null)
    private val connectivity = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private var recovery: Job? = null
    private val monitor = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) { scope.launch { scheduleRecovery() } }
        override fun onLost(network: Network) {
            scope.launch {
                if (connectivity.activeNetwork != null) scheduleRecovery() else {
                    recovery?.cancel()
                    devices.forEach { it.suspendRouting() }
                }
            }
        }
    }
    init {
        restore()
        connectivity.registerDefaultNetworkCallback(monitor)
    }
    override fun onCleared() {
        clipboard.stop()
        connectivity.unregisterNetworkCallback(monitor)
        devices.forEach { it.suspendRouting() }
        workspace.stop()
        notifications.stop()
    }
    fun setBackgrounded(background: Boolean) {
        if (background) clipboard.stop()
        notifications.backgrounded(background)
        if (!background && !backgrounded) {
            devices.forEach { it.retryLANDiscovery() }
            return
        }
        inBackground = background
        if (background) {
            recovery?.cancel()
            devices.forEach { it.suspendRouting() }
        } else {
            devices.forEach { it.refreshHostAfterSync() }
            workspace.schedule()
        }
    }
    private fun scheduleRecovery() {
        if (backgrounded) return
        recovery?.cancel()
        recovery = scope.launch {
            delay(350)
            devices.forEach { it.recoverConnection() }
            clipboard.networkChanged()
            workspace.schedule()
        }
    }
    fun restore() {
        if (loaded) return
        try {
            val records = vault.read<List<PairedHost>>("paired-hosts").orEmpty()
            suspended = records.filter { it.renewal != null }
            devices = records.filter { it.renewal == null }.map { Connection(it, this) }
            loaded = true
            notice = null
            try {
                workspace.restore()
                workspace.applyOrder()
            } catch (e: Exception) { workspace.error = e.reason() }
        } catch (_: Exception) { notice = "无法读取本机设备列表，请解锁后重试。" }
    }
    private fun persist(next: List<Connection>, waiting: List<PairedHost> = suspended) {
        if (!loaded) fail("请先解锁并重新读取设备列表。")
        vault.save(next.map { it.record } + waiting, "paired-hosts")
        suspended = waiting
        devices = next
    }
    fun suspendForRenewal(device: Connection) {
        if (!device.isPaired) return
        val host = workspace.computer(device)
        val root = workspace.roster?.root
        if (host == null || root == null || workspace.owner || workspace.localKey.isEmpty() ||
            device.record.workspaceHost != host.id || workspace.paused(host.id)) {
            remove(device, "这台电脑需要重新配对。")
            return
        }
        val retired = device.record.copy(renewal = PairedHost.Renewal(root, workspace.localKey))
        persist(devices - device, suspended + retired)
        device.detach()
        notice = "正在重新确认电脑访问权限。"
        workspace.schedule()
    }
    fun previousPairing(host: SpaceHost): PairedHost? {
        val roster = workspace.roster ?: return null
        if (workspace.paused(host.id) || roster.clients.find { it.key == workspace.localKey }?.effective(host.id) != HostAccess.prompt)
            return null
        val identity = PairedHost.Renewal(roster.root, workspace.localKey)
        return suspended.find { it.matches(host, identity) }
    }
    fun forgetSuspended(remove: (PairedHost) -> Boolean) {
        val (removed, waiting) = suspended.partition(remove)
        if (removed.isEmpty()) return
        persist(devices, waiting)
        for (record in removed) {
            Connection(record, this).discardCache()
            history.forget(record.originKey)
        }
    }
    fun add(record: PairedHost, renewedFrom: String? = null) {
        val old = devices.find { it.record.originKey == record.originKey }
        if (old?.record?.credentials == record.credentials) {
            update(old, old.record.copy(name = record.name ?: old.record.name, os = record.os ?: old.record.os,
                lan = record.lan ?: old.record.lan, workspaceHost = record.workspaceHost ?: old.record.workspaceHost))
            return
        }
        val previous = suspended.find { it.originKey == record.originKey }
        val host = workspace.roster?.hosts?.find { it.id == record.workspaceHost }
        val inherited = if (previous != null && host != null && previousPairing(host) == previous)
            record.renewed(previous, renewedFrom) else null
        val next = devices.toMutableList()
        if (old == null) next.add(Connection(inherited ?: record, this)) else {
            val policy = if (record.lan == null && old.policy == ConnectionPolicy.lanOnly) record.policy else old.policy
            next[next.indexOf(old)] = Connection(record.copy(nickname = old.record.nickname, policy = policy), this)
        }
        persist(next, suspended.filterNot { it == previous })
        if (previous != null && inherited == null) {
            Connection(previous, this).discardCache()
            history.forget(previous.originKey)
        }
        old?.unregisterPushAfterRemoval()
        old?.discardCache()
        notice = null
        workspace.schedule(enroll = workspace.owner)
    }
    fun remove(device: Connection, reason: String? = null) {
        if (!device.isPaired) return
        try {
            if (reason == null) device.record.workspaceHost?.let { workspace.pause(it, true) }
            persist(devices - device)
            device.discardCache()
            history.forget(device.record.originKey)
            device.unregisterPushAfterRemoval()
            notice = reason
        } catch (e: Exception) { notice = e.reason() }
    }
    fun update(device: Connection, record: PairedHost) {
        if (!device.isPaired) throw CancellationException()
        val old = device.record
        if (record == old) return
        if (record.promptKey != old.promptKey) {
            // A reissued grant can use the same ticket. Stop all work bound to the old grant.
            persist(devices.map { if (it === device) Connection(record, this) else it })
            device.invalidatePrompts()
            device.detach()
            return
        }
        vault.save(devices.map { if (it === device) record else it.record } + suspended, "paired-hosts")
        device.record = record
        if (workspace.owner && (old.nickname != record.nickname || old.policy != record.policy)) workspace.schedule()
    }
    fun reorder(orderedIDs: List<String>) {
        val byID = devices.associateBy { it.id }
        val next = (orderedIDs.mapNotNull { byID[it] } + devices).distinct()
        if (next != devices) persist(next)
    }
    fun applyWorkspaceOrder(orderedHostIDs: List<String>, roster: SpaceRoster) {
        if (!loaded || orderedHostIDs.isEmpty()) return
        val rank = orderedHostIDs.withIndex().associate { it.value to it.index }
        val next = devices.sortedBy { d ->
            val id = d.record.workspaceHost ?: d.hostInfo["workspaceHost"] ?:
                roster.hosts.find { !it.removed && it.origin == d.record.credentials.origin }?.id
            rank[id] ?: Int.MAX_VALUE
        }
        if (next != devices) try { persist(next) } catch (e: Exception) { notice = e.reason() }
    }
}

class Connection(initial: PairedHost, val store: DeviceStore) {
    val id = uuid()
    var record by mutableStateOf(initial)
        internal set
    val name: String get() = store.workspace.computer(this)?.let { store.workspace.title(it) }
        ?: record.nickname?.ifBlank { null } ?: record.name?.ifBlank { null } ?: URI(record.credentials.origin).host
    val scope get() = store.scope
    val cache = OfflineCache(this)
    val unconfirmed = UnconfirmedFiles(this)
    val activity = ConversationActivity(this)
    val chatImages = ChatImageStore()
    var cachedLibrary by mutableStateOf<HostLibrary?>(null)
    var libraryUpdated = 0L
    var libraryRevision = 0
    var restoredLibrary = false
    var libraryRequest: Deferred<HostLibrary>? = null
    var hostInfo by mutableStateOf<Map<String, String>>(emptyMap())
        private set
    private var hostUpdated = 0L
    private var hostRequest: Deferred<Map<String, String>>? = null
    val queueEditsInFlight = mutableStateListOf<String>()
    val pendingRequestIDs = mutableStateMapOf<String, String>()
    val unsavedPrompts = mutableMapOf<String, Pending>()
    val closingChats = mutableMapOf<String, Job>()
    val nextTurnSettings = mutableStateMapOf<String, Pair<String, Map<String, String>>>()
    val router = HostRouter(store.app, scope)
    val policy get() = record.policy
    val lanReady get() = record.lan != null
    val workspaceSSH get() = store.workspace.computer(this)?.ssh
    val routeLabel get() = router.label
    val connectedLANAddress get() = router.active?.endpoint?.takeIf { it.isLAN && routeLabel != null }?.let { URI(it.url).host }
    var readGeneration by mutableIntStateOf(0)
    var refreshGeneration by mutableIntStateOf(0)
    var agents by mutableStateOf<List<ProjectAgent>?>(null)
    val modern get() = hostInfo["mobileProtocol"] == "2"
    val multiImage get() = hostInfo["multiImage"] == "1"
    val chatFiles get() = hostInfo["chatFiles"] == "1"
    val chatDelivery get() = hostInfo["chatDelivery"] == "1"
    val outboxSendNow get() = hostInfo["outboxSendNow"] == "1"
    val htmlPreview get() = hostInfo["htmlPreview"] == "1"
    val isPaired get() = this in store.devices
    val refreshInFlight get() = hostRequest != null || libraryRequest != null

    fun discardCache() {
        store.vault.remove(record.sshKey)
        invalidatePrompts()
        activity.discard()
        detach()
        scope.launch { cache.invalidate() }
    }
    fun invalidatePrompts() {
        ProjectAgent.entries.forEach { SessionPreferences(this, it).discardApproval() }
        unconfirmed.discard()
        queueEditsInFlight.clear()
        pendingRequestIDs.clear()
        unsavedPrompts.clear()
        nextTurnSettings.clear()
    }
    fun detach() {
        store.quickPromptTransfer.forget(this)
        chatImages.invalidate()
        libraryRequest?.cancel()
        hostRequest?.cancel()
        router.reset()
        cachedLibrary = null
    }
    fun setPolicy(value: ConnectionPolicy) {
        if (policy == value) return
        if (value == ConnectionPolicy.lanOnly && !lanReady) fail("请先通过 Tailscale 连接已更新的 Orbit Core。")
        store.update(this, record.copy(policy = value))
        reconnect()
        refreshHostAfterSync()
    }
    fun reconnect() {
        if (!isPaired) return
        refreshGeneration++
        libraryRequest?.cancel()
        libraryRequest = null
        hostRequest?.cancel()
        hostRequest = null
        replaceSessions()
    }
    fun recoverConnection() { if (isPaired) { replaceSessions(); refreshHostAfterSync() } }
    fun suspendRouting() = replaceSessions()
    fun retryLANDiscovery() {
        if (!lanReady || policy == ConnectionPolicy.tailscaleOnly) return
        if (router.active == null) recoverConnection() else router.considerLAN(record, true)
    }
    private fun replaceSessions() {
        readGeneration++
        hostUpdated = 0
        libraryUpdated = 0
        router.reset()
    }
    fun restoreAgents(names: List<String>?) {
        if (agents == null && names != null) agents = ProjectAgent.entries.filter { it.title in names }
    }
    fun refreshHostAfterSync() {
        if (hostUpdated == 0L && hostRequest == null && isPaired) scope.launch { runCatching { refreshHost() } }
    }
    suspend fun refreshHost(force: Boolean = false): Map<String, String> {
        hostRequest?.let { return it.await() }
        if (!force && hostUpdated > 0 && SystemClock.elapsedRealtime() - hostUpdated < 30000) return hostInfo
        val task = scope.async(start = CoroutineStart.LAZY) { loadHost() }
        hostRequest = task
        task.invokeOnCompletion { scope.launch { if (hostRequest === task) hostRequest = null } }
        return task.await()
    }
    private suspend fun loadHost(): Map<String, String> {
        val info = request<Map<String, String>>("v1/host")
        val reported = info["agent"].orEmpty().split('·').map { it.trim() }
        agents = ProjectAgent.entries.filter { it.title in reported }.ifEmpty { listOf(ProjectAgent.codex) }
        val lan = LANIdentity.from(info, record.lan)
        val changed = lan != null && lan != record.lan
        store.update(this, record.copy(name = info["name"]?.ifEmpty { null } ?: record.name,
            os = info["os"]?.ifEmpty { null } ?: record.os, lan = lan ?: record.lan).withWriteScope(info["writeScope"]))
        if (!isPaired) throw CancellationException()
        router.considerLAN(record, changed)
        hostInfo = info
        hostUpdated = SystemClock.elapsedRealtime()
        return info
    }
    fun newSessionFields(id: String = uuid(), agent: ProjectAgent = ProjectAgent.codex) =
        SessionPreferences(this, agent).creationFields + ("requestId" to id)

    fun registerPush(showDetails: Boolean) = store.notifications.register(this, showDetails)
    fun unregisterPushAfterRemoval() = store.notifications.unregister(this)

    suspend inline fun <reified T> request(path: String, body: JsonObject? = null): T {
        val bytes = fetch(path, body).data
        return withContext(Dispatchers.Default) { json.decodeFromString<T>(bytes.decodeToString()) }
    }
    suspend fun speech(text: String, voice: String): ByteArray {
        if (hostInfo["speech"] != "1" && refreshHost(true)["speech"] != "1")
            fail("这台电脑未启用 OpenAI 朗读。请更新 Orbit Core、配置 API 密钥并允许此设备提问。")
        val result = fetch("v1/speech", fields("text" to text, "voice" to voice))
        if (result.mime != "audio/wav" || result.data.isEmpty()) fail("电脑未返回有效的朗读音频。")
        return result.data
    }
    suspend fun transcribe(audio: ByteArray) = json.decodeFromString<Map<String, String>>(
        fetch("v1/transcriptions", audio = audio).data.decodeToString())["text"].orEmpty()

    private fun monitorRead(path: String, sessions: HostSessions): Job? {
        if (policy != ConnectionPolicy.automatic || !lanReady ||
            !(path == "v1/host" || path == "v1/conversations" || path.endsWith("/updates") || path.endsWith("/writer")) ||
            (!sessions.endpoint.isLAN && !LANDiscovery.hasLAN(store.app))) return null
        return scope.launch {
            delay(1500)
            if (!sessions.endpoint.isLAN && router.active?.endpoint?.isLAN == true) {
                try { sessions.checkReady(2000) } catch (_: Exception) { if (isActive) sessions.cancelReads() }
            } else router.checkAfterStall(sessions) { router.failed(sessions, true); readGeneration++ }
        }
    }
    suspend fun fetch(path: String, body: JsonObject? = null, audio: ByteArray? = null): OrbitHTTP.Reply {
        val read = if (audio == null) OrbitHTTP.readTimeout(path, body) else null
        val channel = HostSessions.Channel.forPath(path)
        var timeout = read ?: if (path in listOf("v1/workspace", "v1/workspace/invite", "v1/workspace/quick-prompts",
                "v1/access", "v1/access/policy")) 10000L else 105000L
        var retry = false
        var reselected = false
        while (true) {
            currentCoroutineContext().ensureActive()
            if (!isPaired || store.backgrounded) throw CancellationException()
            val generation = router.generation
            val current = try {
                router.sessions(record).also { if (generation != router.generation) throw IOException() }
            } catch (e: IOException) {
                if (generation == router.generation || reselected) throw e
                reselected = true
                continue
            }
            if (!isPaired) throw CancellationException()
            val reader = read?.let { current.reader(channel) }
            val monitor = reader?.let { monitorRead(path, current) }
            try {
                val result = OrbitHTTP.fetch(path, if (retry) OrbitHTTP.retryBody(path, body) else body,
                    current.endpoint.url, record.credentials.ticket, reader ?: current.transfers, timeout,
                    record.credentials.origin, audio)
                if (!isPaired) throw CancellationException()
                if (read != null && generation != router.generation) throw IOException()
                router.connected(current)
                val lan = record.lan
                if (lan != null && current.endpoint.key == lan.key && router.active === current) {
                    val address = URI(current.endpoint.url).host
                    if (lan.lastAddress != address) runCatching { store.update(this, record.copy(lan = lan.copy(lastAddress = address))) }
                }
                return result
            } catch (e: OrbitFailure) {
                if (read != null && generation != router.generation) {
                    if (retry) throw IOException()
                    retry = true
                    continue
                }
                if (e.status == 401) {
                    if (record.workspaceHost != null) store.suspendForRenewal(this)
                    else store.remove(this, "这台电脑需要重新配对。")
                }
                throw e
            } catch (e: IOException) {
                currentCoroutineContext().ensureActive()
                if (!isPaired) throw CancellationException()
                val stillCurrent = router.active === current
                if (stillCurrent) {
                    val invalidate = current.endpoint.isLAN || (policy == ConnectionPolicy.automatic && lanReady)
                    router.failed(current, invalidate)
                    if (!invalidate && reader != null) current.retire(channel, reader)
                    if (invalidate || channel == HostSessions.Channel.live) readGeneration++
                }
                if (reader == null || retry) throw e
                retry = true
                if (e is InterruptedIOException && path.endsWith("/updates")) { refreshHost(); timeout = 105000 }
                if (stillCurrent && router.active != null) delay(350)
            } finally { monitor?.cancel() }
        }
    }
}
