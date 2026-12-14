package com.qmtdlt.orbit

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.PersistableBundle
import androidx.compose.runtime.*
import java.io.File
import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*

internal data class ClipPeer(val key: String, val name: String, val device: WorkspaceDevice, val owner: Boolean = false)
internal data class ClipPreview(val text: String? = null, val image: ByteArray? = null)
private const val suggestionWindowMs = 30_000L

@Serializable internal data class ClipSettings(
    val allowed: Map<String, ClipRoute> = emptyMap(),
    val paused: Map<String, ClipRoute> = emptyMap(),
    val autoShare: Boolean = false
) {
    companion object {
        // Old vault entries were keyed directly by peer public key. Freeze each inherited
        // policy once. Never fall back to a wider network if the old pairing is gone.
        fun decode(data: JsonObject, previousPolicy: (String) -> ConnectionPolicy?): ClipSettings {
            if ("allowed" in data) return strictWire.decodeFromJsonElement<ClipSettings>(data)
            val allowed = mutableMapOf<String, ClipRoute>()
            val paused = mutableMapOf<String, ClipRoute>()
            for ((peer, value) in data) {
                val route = strictWire.decodeFromJsonElement<ClipRoute>(value)
                val id = value.jsonObject["computer"]?.jsonPrimitive?.contentOrNull
                val policy = if (id == null) route.policy else previousPolicy(id)
                if (policy == null) paused[peer] = route
                else allowed[peer] = route.copy(policy = policy)
            }
            return ClipSettings(allowed, paused)
        }
    }
}

/** Clipboard content and previews are never stored in preferences. */
internal class SharedClipboard(private val store: DeviceStore) {
    private val app = store.app
    private val board by lazy { requireNotNull(app.getSystemService(ClipboardManager::class.java)) }
    private val listener = ClipboardManager.OnPrimaryClipChangedListener { capture() }
    private var listening = false
    private var automaticCapture = false
    private var foreground = false
    private var storage by mutableStateOf<String?>(null)
    private var revoked by mutableStateOf(false)
    private var network: ClipNetwork? = null
    private var active = emptyMap<String, ClipRoute>()
    private var source: ClipContent? = null
    private var cachedPreview: ClipPreview? = null
    private var stamp = Long.MIN_VALUE
    private var captureTask: Job? = null
    private val links = mutableStateMapOf<String, ClipLink>()
    private val cache get() = File(app.cacheDir, "clipboard")
    private var settings by mutableStateOf(ClipSettings())
    val routes get() = settings.allowed
    val autoShare get() = settings.autoShare
    val paused get() = settings.paused
    var latest by mutableStateOf<ClipOffer?>(null)
        private set
    var notice by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)
        private set
    var received by mutableLongStateOf(0L)
        private set
    val localKey get() = store.workspace.localKey
    val ready get() = !revoked && storage != null
    val peers: List<ClipPeer> get() {
        val roster = store.workspace.roster?.takeIf { !revoked } ?: return emptyList()
        return buildList {
            if (roster.root != localKey) add(ClipPeer(roster.root, "管理端", WorkspaceDevice.client(roster.ownerDeviceKind), true))
            roster.clients.filter { it.key != localKey }.forEach {
                add(ClipPeer(it.key, it.name, WorkspaceDevice.client(it.deviceKind, it.name)))
            }
        }
    }
    val remote get() = latest?.takeIf { it.source != localKey && it.kind != "clear" && it.source in routes }
    private val suggestions by lazy { app.getSharedPreferences("orbit.clipboard.suggestions", Context.MODE_PRIVATE) }

    // Called on the UI thread. Keep only IDs and deadlines across chats and restarts.
    fun claimSuggestion(offer: ClipOffer): Long {
        val now = System.currentTimeMillis()
        val expires = offer.at + suggestionWindowMs
        if (expires <= now || suggestions.contains(offer.id)) return 0L
        val edit = suggestions.edit()
        suggestions.all.forEach { (id, end) -> if (end !is Long || end <= now) edit.remove(id) }
        edit.putLong(offer.id, expires).apply()
        return (expires - now).coerceAtMost(suggestionWindowMs)
    }

    fun title(key: String) = if (localKey == key) "本机" else peers.find { it.key == key }?.name ?: "来源设备"
    fun path(key: String) = links[key]?.let { if (it.lan) "局域网" else "Tailscale" }
    fun connection(offer: ClipOffer) = if (offer == latest && offer.source in routes) links[offer.source] else null
    fun available(offer: ClipOffer) = connection(offer) != null
    fun previewFor(offer: ClipOffer?) = if (offer != null && offer == remote) cachedPreview else null

    fun workspaceChanged() {
        val roster = store.workspace.roster ?: return
        val key = "orbit.clipboard." + (roster.root + ":" + localKey).digest()
        var migrated = false
        if (key != storage) {
            reset()
            storage = key
            // Workspace keeps its last usable roster for the leave flow. Do not re-enable
            // pairing from that stale roster after an explicit removal or a process restart.
            revoked = store.defaults.getBoolean("$key.revoked", false)
            if (revoked) return
            store.vault.load<JsonObject>(key)?.let { data ->
                settings = runCatching {
                    ClipSettings.decode(data) { id -> store.devices.find { it.record.scopeKey == id }?.policy }
                }.getOrElse {
                    notice = "无法读取剪贴板设置，请重新选择共享设备。"
                    return
                }
                migrated = "allowed" !in data
            }
        }
        val members = peers.map { it.key }.toSet()
        val filtered = settings.copy(allowed = routes.filter { it.key in members && it.value.valid() },
            paused = paused.filter { it.key in members && it.value.valid() && it.key !in routes })
        val removed = filtered != settings
        if (migrated || removed) {
            settings = filtered
            runCatching { store.vault.save(settings, key) }.onFailure {
                // Never restore an obsolete allowlist if a member was removed.
                if (removed) store.vault.remove(key)
                notice = "未能保存剪贴板设置，请重新确认。"
            }
        }
        updateRoutes()
    }

    fun forget(revokedLocally: Boolean = false) {
        storage?.let {
            store.vault.remove(it)
            val prefs = store.defaults.edit()
            if (revokedLocally) prefs.putBoolean("$it.revoked", true) else prefs.remove("$it.revoked")
            prefs.apply()
        }
        reset()
        revoked = true
        if (!revokedLocally) storage = null
    }

    private fun reset() {
        shutdown()
        settings = ClipSettings()
        source = null
        cachedPreview = null
        latest = null
        stamp = Long.MIN_VALUE
        notice = null
    }

    fun configure(peer: String, route: ClipRoute?) {
        val key = storage ?: return
        if (peers.none { it.key == peer }) return
        if (route != null && !route.valid()) fail("请填写局域网私有 IPv4 或 100.64 至 100.127 开头的 Tailscale IPv4。")
        val next = settings.copy(allowed = if (route == null) routes - peer else routes + (peer to route), paused = paused - peer)
        store.vault.save(next, key)
        settings = next
        notice = null
        updateRoutes()
    }

    fun setAutoShare(enabled: Boolean) {
        val key = storage ?: return
        if (!ready || enabled == autoShare) return
        val next = settings.copy(autoShare = enabled)
        store.vault.save(next, key)
        settings = next
        notice = null
        stamp = Long.MIN_VALUE
        if (!enabled && automaticCapture && captureTask?.isActive == true) {
            captureTask?.cancel()
            if (latest?.source == localKey && source == null) clear()
        }
        updateListener()
    }

    private fun updateListener() {
        val listen = autoShare && active.isNotEmpty() && foreground && !store.backgrounded
        if (listen == listening) return
        if (listen) {
            // Enabling sharing must not publish the item that preceded consent.
            if (stamp == Long.MIN_VALUE) stamp = System.currentTimeMillis()
            board.addPrimaryClipChangedListener(listener)
        } else board.removePrimaryClipChangedListener(listener)
        listening = listen
    }

    fun focus() {
        if (store.backgrounded) return
        foreground = true
        updateRoutes()
        if (listening) capture()
    }

    private fun updateRoutes() {
        // Backgrounding already emptied active. Revoking the last peer
        // must still discard its item, preview and the old capture baseline.
        if (routes.isEmpty() || latest?.let { it.source != localKey && it.source !in routes } == true) {
            latest = null
            source = null
            cachedPreview = null
        }
        if (routes.isEmpty()) stamp = Long.MIN_VALUE
        if (routes == active) return
        shutdown()
        if (!foreground || store.backgrounded || routes.isEmpty()) return
        val identity = store.workspace.clipboardIdentity() ?: return
        active = routes
        updateListener()
        startNetwork(identity)
        store.scope.launch(Dispatchers.IO) {
            cache.listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - 86400000L }
                ?.forEach { it.deleteRecursively() }
        }
    }

    private fun startNetwork(identity: ClipIdentity) {
        network = ClipNetwork(app, identity, active, { link ->
            links[link.key] = link
            latest?.takeIf { it.source == localKey && (source != null || it.kind == "clear") }?.let { notify(link, it) }
        }, { link -> if (links[link.key] === link) links.remove(link.key) }, ::process, { notice = it }).also { it.start() }
    }

    private fun stopNetwork() {
        network?.stop()
        network = null
        links.clear()
    }

    fun networkChanged() {
        if (active.isEmpty() || !foreground || store.backgrounded) return
        // Changing routes must not cancel an in-flight local copy whose
        // system timestamp was already consumed.
        stopNetwork()
        val identity = store.workspace.clipboardIdentity() ?: return shutdown()
        startNetwork(identity)
    }
    fun stop() {
        foreground = false
        shutdown()
    }
    private fun shutdown() {
        captureTask?.cancel()
        captureTask = null
        active = emptyMap()
        updateListener()
        stopNetwork()
    }

    fun copyText(text: String) {
        val data = ClipData.newPlainText("Orbit", text)
        // The listener must not re-read or publish this write a second time.
        data.description.extras = PersistableBundle().apply { putBoolean(directCopy, true) }
        board.setPrimaryClip(data)
        if (active.isEmpty() || !foreground || store.backgrounded) return
        val item = ClipContent.fromText(text) ?: return
        captureTask?.cancel()
        val at = clipPublishTime(null, latest?.at, System.currentTimeMillis())
        replace(ClipOffer(localKey, uuid(), at, item.kind, item.name, item.size), item)
        notice = null
    }

    fun capture(manual: Boolean = false, file: Uri? = null) {
        if (!manual && !listening) return
        if (active.isEmpty() || !foreground || store.backgrounded) {
            if (manual) notice = "请先开启一台客户端的共享。"
            return
        }
        val clip = try {
            if (file != null) null else {
                val description = board.primaryClipDescription
                val time = description?.timestamp ?: 0L
                if (!manual) {
                    if (time <= stamp || time <= 0L) return
                    if (description?.extras?.getBoolean(directCopy) == true || time <= (latest?.at ?: 0L)) {
                        stamp = time
                        return
                    }
                }
                if (description?.extras?.getBoolean(ownCopy) == true) {
                    stamp = maxOf(stamp, time)
                    if (manual) notice = "这是从其他设备取用的内容，不会重复共享。"
                    return
                }
                // Without window focus Android may temporarily hide the
                // description. Don't forget the last stamp and republish it.
                if (description == null || description.extras?.getBoolean(clipSensitive) == true) {
                    if (description != null) stamp = maxOf(stamp, time)
                    null
                } else {
                    val data = board.primaryClip ?: run {
                        if (manual) notice = "暂时无法读取剪贴板。"
                        return
                    }
                    // A provider can change between the metadata and payload calls.
                    // Leave the new version for its own notification or the next focus.
                    val actual = data.description.timestamp.takeIf { it > 0L } ?: time
                    if (!manual && actual != time) return
                    stamp = maxOf(stamp, actual)
                    if (data.description.extras?.getBoolean(ownCopy) == true ||
                        (!manual && data.description.extras?.getBoolean(directCopy) == true)) return
                    data
                }
            }
        } catch (_: Exception) { notice = "暂时无法读取剪贴板。"; return }
        captureTask?.cancel()
        automaticCapture = !manual
        // Invalidate old reads even while a slow content provider is supplying metadata.
        source = null
        val copiedAt = if (!manual && clip != null) stamp else null
        val at = clipPublishTime(copiedAt, latest?.at, System.currentTimeMillis())
        val id = uuid()
        captureTask = store.scope.launch {
            val item = try {
                withContext(Dispatchers.IO) {
                    if (file != null) ClipContent.fromUri(app, file, true) else ClipContent.fromClipboard(app, clip)
                }
            } catch (_: Exception) { ensureActive(); null }
            ensureActive()
            if (active.isEmpty() || (!manual && !listening)) return@launch
            val offer = ClipOffer(localKey, id, at, item?.kind ?: "clear", item?.name.orEmpty(), item?.size ?: 0L)
            if (!offer.newerThan(latest)) return@launch
            if (item == null && manual) notice = "请复制单个文件、图片或文字。敏感内容和邀请链接不会共享。"
            else if (item != null) notice = null
            if (item == null && (latest?.source != localKey || latest?.kind == "clear")) return@launch
            replace(offer, item)
        }
    }
    fun clear() {
        if (active.isEmpty()) return
        captureTask?.cancel()
        val at = clipPublishTime(null, latest?.at, System.currentTimeMillis())
        replace(ClipOffer(localKey, uuid(), at, "clear", "", 0L), null)
        notice = null
    }
    private fun replace(offer: ClipOffer, content: ClipContent?) {
        source = content
        cachedPreview = null
        latest = offer
        for (link in links.values.toList()) {
            link.supersede()
            if (offer.source == localKey) notify(link, offer)
        }
    }

    private fun notify(link: ClipLink, offer: ClipOffer) {
        store.scope.launch {
            if (links[link.key] === link && latest == offer)
                runCatching { link.wire.send(offer.packet()) }.onFailure { link.wire.close() }
        }
    }

    private suspend fun process(peer: ClipLink, packet: ClipMessage) {
        if (links[peer.key] !== peer) return
        if (packet.op == "offer") {
            val offer = packet.offerFrom(peer.key) ?: return
            if (offer.newerThan(latest)) replace(offer, null)
            return
        }
        val id = packet.id?.takeIf(::validClipID) ?: return
        if (packet.op != "preview" && packet.op != "get") return
        val request = packet.request?.takeIf(::validClipID) ?: return
        val offset = packet.offset ?: return
        val content = source
        val result = try {
            if (latest?.id != id || latest?.source != localKey || content == null) fail("内容已更新，请重新复制。")
            val encoded = withContext(Dispatchers.IO) {
                content.read(app, packet.op == "preview", offset, peer.cursor).base64()
            }
            if (source !== content || latest?.id != id || links[peer.key] !== peer) fail("剪贴板已更新。")
            ClipMessage("data", id, request = request, offset = offset, data = encoded)
        } catch (e: Exception) {
            currentCoroutineContext().ensureActive()
            ClipMessage("error", id, request = request, offset = offset,
                message = (e as? OrbitFailure)?.message ?: "无法读取来源内容，请重新复制。")
        }
        if (links[peer.key] === peer) peer.wire.send(result)
    }

    private fun peer(offer: ClipOffer): ClipLink {
        if (latest != offer) fail("剪贴板已更新，请重新选择。")
        if (offer.size > clipLimit) fail("内容超过 1 GiB，无法取用。")
        return links[offer.source] ?: fail("来源设备已离线。")
    }

    suspend fun preview(offer: ClipOffer): ClipPreview {
        if (offer.kind == "file") return ClipPreview()
        val link = peer(offer)
        cachedPreview?.let { return it }
        val bytes = link.request("preview", offer.id, 0)
        if (peer(offer) !== link || bytes.size > previewLimit) fail("预览已失效。")
        val result = withContext(Dispatchers.Default) {
            if (offer.kind == "text") ClipPreview(text = decodeClipText(bytes).take(640))
            else {
                require(clipImageInfo(bytes, true) in listOf("image/jpeg", "image/png"))
                ClipPreview(image = bytes)
            }
        }
        if (peer(offer) !== link) fail("预览已失效。")
        cachedPreview = result
        return result
    }

    suspend fun download(offer: ClipOffer): File {
        if (loading) fail("请等待当前传输完成。")
        val link = peer(offer)
        claimSuggestion(offer)
        val directory = File(cache, uuid())
        val file = File(directory, offer.filename)
        var success = false
        loading = true
        received = 0
        try {
            var offset = 0L
            withContext(Dispatchers.IO) {
                if (!directory.mkdirs() || directory.usableSpace < offer.size + (1 shl 20)) fail("本机存储空间不足。")
                file.outputStream().buffered().use { out ->
                    do {
                        val bytes = withContext(Dispatchers.Main.immediate) {
                            if (peer(offer) !== link) fail("来源设备已重新连接。")
                            val part = link.request("get", offer.id, offset)
                            if (peer(offer) !== link || part.size.toLong() != minOf(clipBlock.toLong(), offer.size - offset))
                                fail("接收到的文件长度不正确，请重试。")
                            received = offset + part.size
                            part
                        }
                        out.write(bytes)
                        offset += bytes.size
                    } while (offset < offer.size)
                }
            }
            if (peer(offer) !== link) fail("来源设备已重新连接。")
            success = true
            return file
        } catch (_: IOException) {
            fail("文件传输中断，请检查连接和剩余空间。")
        } finally {
            loading = false
            if (!success) withContext(NonCancellable + Dispatchers.IO) { directory.deleteRecursively() }
        }
    }
}
