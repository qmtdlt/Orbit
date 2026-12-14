package com.qmtdlt.orbit

import androidx.compose.runtime.*
import java.io.IOException
import java.net.URI
import java.security.SecureRandom
import kotlinx.coroutines.*
import kotlinx.serialization.*
import kotlinx.serialization.json.*
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer

internal val DeviceStore.workspaceDeviceKind: String
    get() = if (app.resources.configuration.smallestScreenWidthDp >= 600) "androidTablet" else "android"

@Serializable enum class HostAccess(val title: String) {
    inherit("跟随默认权限"), prompt("允许提问"), read("仅允许读取"), deny("禁止访问")
}
@Serializable data class SpaceMember(val key: String, val name: String, val prompt: Boolean,
                                     val access: Map<String, HostAccess>? = null, val deviceKind: String? = null) {
    fun mode(host: String) = access?.get(host) ?: HostAccess.inherit
    fun effective(host: String) = mode(host).takeUnless { it == HostAccess.inherit } ?:
        if (prompt) HostAccess.prompt else HostAccess.read
}
@Serializable data class AccessEntry(val id: String, val name: String, val prompt: Boolean,
    val workspace: Boolean, val canAllow: Boolean, val current: Boolean, @SerialName("protected") val protectedEntry: Boolean,
    val memberKey: String? = null, val limit: String? = null)

@Serializable data class SpaceSSH(val username: String, val port: Int)
// Explicit allowlist. Never serialize a paired ticket, a local IP history or an SSH credential.
@Serializable data class SpaceHost(val id: String, val origin: String, val name: String? = null,
    val nickname: String? = null, val os: String? = null, val policy: ConnectionPolicy,
    val lan: LANIdentity? = null, val ssh: SpaceSSH? = null, val removed: Boolean = false) {
    val title get() = nickname ?: name ?: URI(origin).host ?: "电脑"
    fun record(ticket: String) = PairedHost(Credentials(origin, ticket), name, nickname, os, policy, lan, id)
}
@Serializable data class SpaceRoster(val root: String, val revision: Long,
    val hosts: List<SpaceHost>, val clients: List<SpaceMember>, val ownerDeviceKind: String? = null) {
    val fingerprint get() = root.digest().take(10).uppercase()
}
internal fun validSpaceOrigin(value: String) = runCatching {
    URI(value).let { it.scheme == "https" && !it.host.isNullOrEmpty() && it.userInfo == null &&
        it.query == null && it.fragment == null && it.rawPath.isEmpty() && (it.port == -1 || it.port in 1..65535) }
}.getOrDefault(false)
private fun signingKey(secret: String) = Ed25519PrivateKeyParameters(secret.unbase64(), 0)
private fun sign(secret: String, bytes: ByteArray) = Ed25519Signer().run {
    init(true, signingKey(secret))
    update(bytes, 0, bytes.size)
    generateSignature().base64()
}
@Serializable data class SignedRoster(val payload: String, val signature: String) {
    companion object {
        fun signed(roster: SpaceRoster, secret: String): SignedRoster {
            val bytes = json.encodeToString(roster).toByteArray()
            if (bytes.size > 96 * 1024) fail("工作空间配置过大。")
            return SignedRoster(bytes.base64(), sign(secret, bytes))
        }
    }
    fun verified(root: String? = null): SpaceRoster {
        // The payload is the original signed byte sequence, including Swift's escaping and field order.
        val bytes = payload.unbase64()
        if (bytes.size > 96 * 1024) fail("工作空间配置过大。")
        val r = strictWire.decodeFromString<SpaceRoster>(bytes.decodeToString(throwOnInvalidSequence = true))
        val pub = r.root.unbase64()
        val ids = r.hosts.map { it.id }.toSet()
        if ((root != null && r.root != root) || pub.size != 32 || r.revision < 1 ||
            !Ed25519Signer().run {
                init(false, Ed25519PublicKeyParameters(pub, 0))
                update(bytes, 0, bytes.size)
                verifySignature(signature.unbase64())
            } || r.hosts.size > 64 || r.clients.size > 64 || ids.size != r.hosts.size ||
            r.clients.distinctBy { it.key }.size != r.clients.size ||
            r.clients.any { it.access?.keys?.any { id -> id !in ids } == true } ||
            r.hosts.any { it.id.isEmpty() || !validSpaceOrigin(it.origin) }) fail("工作空间签名或电脑配置无效。")
        return r
    }
}
internal val strictWire = Json(json) { coerceInputValues = false }
@Serializable data class WorkspaceName(val host: String, val version: Long, val nickname: String,
                                       val pending: String? = null) {
    fun title(computer: SpaceHost) = (pending ?: nickname).ifEmpty { computer.name ?: URI(computer.origin).host ?: "电脑" }
    fun receiving(remote: WorkspaceName, sent: String?) = remote.copy(pending = pending?.takeUnless { it == sent })
}
@Serializable data class WorkspaceOrder(val version: Long, val hosts: List<String>, val pending: Boolean? = null)
@Serializable private data class SpaceIdentity(val secret: String, val envelope: SignedRoster,
    val disconnected: Set<String> = emptySet(), val usedLinks: Map<String, Long> = emptyMap(),
    val names: Map<String, WorkspaceName> = emptyMap(), val order: WorkspaceOrder? = null)
@Serializable private data class SpaceRevision(val root: String, val revision: Long,
    val computerName: WorkspaceName? = null, val hostOrder: WorkspaceOrder? = null,
    val quickPromptRequest: QuickPromptRequest? = null)
@Serializable private data class SpaceResponse(val pending: Boolean? = null, val envelope: SignedRoster? = null,
    val ticket: String? = null, val bound: Boolean? = null, val computerName: WorkspaceName? = null,
    val hostOrder: WorkspaceOrder? = null, val renewedFrom: String? = null,
    val quickPromptRequest: QuickPromptRequest? = null)
@Serializable private data class Challenge(val nonce: String, val host: String, val renewal: String? = null)

class Workspace(private val store: DeviceStore) {
    val transfer = WorkspaceTransfer(store)
    val invitation = WorkspaceInvitation(store)
    var routedLink by mutableStateOf<String?>(null)
    private val vaultKey = "orbit.workspace.v1"
    private var identity by mutableStateOf<SpaceIdentity?>(null)
    private var unavailable = false
    var roster by mutableStateOf<SpaceRoster?>(null)
        private set
    var localKey by mutableStateOf("")
        private set
    var syncing by mutableStateOf(false)
        private set
    val status = mutableStateMapOf<String, String>()
    val confirmed = mutableStateMapOf<String, Long>()
    val permissions = mutableStateMapOf<String, List<AccessEntry>>()
    val upgraded = mutableStateListOf<String>()
    var error by mutableStateOf<String?>(null)
    private var scheduled: Job? = null
    private var repeatSync = false
    private var requestEnrollment = false
    val owner get() = roster?.root == localKey
    internal val localDeviceKind get() = store.workspaceDeviceKind
    val hasIdentity get() = identity != null
    internal fun clipboardIdentity(): ClipIdentity? {
        val root = roster?.root ?: return null
        val secret = identity?.secret ?: return null
        return ClipIdentity(root, localKey) { bytes -> sign(secret, bytes) }
    }
    val serviceReady get() = roster?.hosts?.any { !it.removed && confirmed[it.id] != null } == true

    fun restore() {
        unavailable = true
        store.vault.read<SpaceIdentity>(vaultKey)?.let { install(it, false) }
        unavailable = false
    }
    private fun install(next: SpaceIdentity, persist: Boolean = true) {
        val r = next.envelope.verified()
        val pub = signingKey(next.secret).generatePublicKey().encoded.base64()
        val member = r.clients.find { it.key == pub }
        if (pub != r.root && member == null) fail("此客户端已被移除。")
        val installed = next.copy(names = next.names.filterKeys { id ->
            r.hosts.any { it.id == id && !it.removed } && (pub == r.root || member?.effective(id) != HostAccess.deny)
        })
        if (persist) store.vault.save(installed, vaultKey)
        localKey = pub
        identity = installed
        roster = r
        store.clipboard.workspaceChanged()
    }
    fun create() {
        if (unavailable) restore()
        if (!store.loaded || hasIdentity || store.devices.isEmpty()) return
        val key = Ed25519PrivateKeyParameters(SecureRandom())
        val secret = key.encoded.base64()
        val r = SpaceRoster(key.generatePublicKey().encoded.base64(), 1, emptyList(), emptyList(),
            ownerDeviceKind = localDeviceKind)
        install(SpaceIdentity(secret, SignedRoster.signed(r, secret)))
        schedule(enroll = true)
    }
    fun join(envelope: SignedRoster, secret: String) {
        if (unavailable) restore()
        if (!store.loaded || hasIdentity) fail("请先退出已有工作空间。")
        install(SpaceIdentity(secret, envelope))
        schedule()
    }
    fun stop() {
        scheduled?.cancel()
        transfer.stop()
        invitation.cancel()
    }
    fun leave() {
        if (syncing) fail("请等待本次同步完成。")
        stop()
        store.devices.filter { it.record.workspaceHost != null }.forEach {
            store.remove(it, "已退出工作空间")
            if (it.isPaired) fail("无法移除本机配对，请重试。")
        }
        store.forgetSuspended { true }
        store.vault.delete(vaultKey)
        store.quickPromptTransfer.clear()
        store.clipboard.forget()
        identity = null
        roster = null
        localKey = ""
        confirmed.clear()
        status.clear()
        permissions.clear()
        upgraded.clear()
        error = null
    }
    private fun edit(consume: JoinLink? = null, order: WorkspaceOrder? = null,
                     change: (SpaceRoster) -> SpaceRoster): SignedRoster {
        val r = roster?.takeIf { owner } ?: fail("需要管理端授权。")
        var next = identity ?: fail("需要管理端授权。")
        if (consume != null) {
            val used = next.usedLinks.filterValues { it > epochNow() }
            if (!consume.valid || consume.id in used) throw JoinLink.invalid
            next = next.copy(usedLinks = used + (consume.id to consume.expires))
        }
        val updated = change(r).copy(revision = r.revision + 1, ownerDeviceKind = localDeviceKind)
        val signed = SignedRoster.signed(updated, next.secret)
        install(next.copy(envelope = signed, order = order ?: next.order))
        return signed
    }
    fun authorize(link: JoinLink, prompt: Boolean): SignedRoster {
        val member = SpaceMember(link.id, link.name, prompt, deviceKind = WorkspaceDevice.reported(link.deviceKind)?.kind)
        val result = edit(consume = link) { r ->
            if (r.clients.size >= 64 || r.clients.any { it.key == member.key } || member.key == r.root)
                fail("设备已存在或客户端数量已达上限。")
            r.copy(clients = r.clients + member)
        }
        schedule()
        return result
    }
    fun revoke(member: SpaceMember) {
        edit { it.copy(clients = it.clients.filterNot { c -> c.key == member.key }) }
        schedule()
    }
    fun setPrompt(member: SpaceMember, allowed: Boolean) {
        edit { r ->
            if (r.clients.none { it.key == member.key }) fail("该客户端已移除。")
            r.copy(clients = r.clients.map { if (it.key == member.key) it.copy(prompt = allowed) else it })
        }
        schedule()
    }
    fun setAccess(value: HostAccess, member: SpaceMember, host: SpaceHost) {
        if (host.id !in upgraded) fail("请先连接新版 Orbit Core。")
        edit { r ->
            if (r.hosts.none { it.id == host.id && !it.removed } || r.clients.none { it.key == member.key })
                fail("设备已移除或已停止共享。")
            r.copy(clients = r.clients.map { c ->
                if (c.key != member.key) c else {
                    val access = c.access.orEmpty()
                    c.copy(access = if (value == HostAccess.inherit && access[host.id] == HostAccess.inherit)
                        access - host.id else access + (host.id to value))
                }
            })
        }
        schedule()
    }
    fun entry(member: SpaceMember, host: SpaceHost) = permissions[host.id]?.find { it.memberKey == member.key }
    fun setShared(host: SpaceHost, shared: Boolean) {
        edit { r -> r.copy(hosts = r.hosts.map { if (it.id == host.id) it.copy(removed = !shared) else it }) }
        schedule(enroll = shared)
    }
    fun pause(id: String, paused: Boolean) {
        val state = identity ?: return
        install(state.copy(disconnected = if (paused) state.disconnected + id else state.disconnected - id))
        if (paused) store.forgetSuspended { it.workspaceHost == id } else schedule()
    }
    fun paused(id: String) = identity?.disconnected?.contains(id) == true
    fun computer(device: Connection): SpaceHost? {
        val id = device.record.workspaceHost ?: device.hostInfo["workspaceHost"]
        val r = roster ?: return null
        val host = r.hosts.find {
            it.origin == device.record.credentials.origin && !it.removed &&
                (it.id == id || (id == null && (owner || identity?.names?.get(it.id) != null)))
        } ?: return null
        if (owner) return host
        return host.takeIf { r.clients.any { it.key == localKey && it.effective(host.id) != HostAccess.deny } &&
            (device.record.workspaceHost == host.id || confirmed[host.id] != null || identity?.names?.get(host.id) != null) }
    }
    fun title(host: SpaceHost) = identity?.names?.get(host.id)?.title(host) ?: host.title
    fun namePending(host: SpaceHost) = identity?.names?.get(host.id)?.pending != null
    private fun saveName(value: WorkspaceName) {
        val state = identity ?: return
        if (state.names[value.host] == value) return
        val next = state.copy(names = state.names + (value.host to value))
        store.vault.save(next, vaultKey)
        identity = next
    }
    fun rename(device: Connection, draft: String) {
        val value = draft.trim()
        if (value.codePointCount(0, value.length) > 50 || value.any { it.isISOControl() })
            fail("电脑名称最多 50 个字符，不能包含控制字符。")
        val host = computer(device) ?: return store.update(device, device.record.copy(nickname = value.ifEmpty { null }))
        if (value == title(host)) return
        val label = identity?.names?.get(host.id) ?: WorkspaceName(host.id, 0, host.nickname.orEmpty())
        saveName(label.copy(pending = value))
        schedule()
    }
    private fun receiveName(remote: WorkspaceName?, host: SpaceHost, sent: String?) {
        val r = roster ?: return
        if (remote == null || remote.host != host.id || remote.version < 0 || host.removed ||
            r.hosts.none { it.id == host.id && it.origin == host.origin && !it.removed } ||
            (!owner && r.clients.none { it.key == localKey && it.effective(host.id) != HostAccess.deny })) return
        val previous = identity?.names?.get(host.id)
        val next = (previous ?: remote).receiving(remote, sent)
        saveName(next)
        if (sent != null && previous?.pending == sent && sent != remote.nickname)
            store.notice = "另一端已更新电脑名称，已同步为「${next.title(host)}」。如需更改，请重新编辑。"
        if (owner && previous?.nickname != next.nickname && host.nickname.orEmpty() != next.nickname) repeatSync = true
    }
    private fun effectiveOrderIDs(r: SpaceRoster, order: WorkspaceOrder?): List<String> {
        val active = r.hosts.filterNot { it.removed }.map { it.id }
        return (order?.takeIf { it.version > 0 }?.hosts.orEmpty().filter { it in active } + active).distinct()
    }
    fun applyOrder() {
        roster?.let { store.applyWorkspaceOrder(effectiveOrderIDs(it, identity?.order), it) }
    }
    private fun saveOrder(value: WorkspaceOrder) {
        val state = identity ?: return
        if (state.order == value) return
        val next = state.copy(order = value)
        store.vault.save(next, vaultKey)
        identity = next
    }
    private fun receiveOrder(remote: WorkspaceOrder?, sent: Long?) {
        if (remote == null || remote.version < 0) return
        val state = identity ?: return
        val local = state.order
        if (remote.version > (local?.version ?: 0) ||
            (local?.pending == true && local.version == sent && remote.version == sent)) {
            saveOrder(remote.copy(pending = null))
            applyOrder()
        }
    }
    fun reorder(ids: List<String>) {
        store.reorder(ids)
        val r = roster ?: return
        val state = identity ?: return
        val previous = effectiveOrderIDs(r, state.order)
        val order = (store.devices.mapNotNull { computer(it)?.id } + previous).distinct()
        if (order.isEmpty() || order == previous) return
        val next = WorkspaceOrder((state.order?.version ?: 0) + 1, order, true)
        if (owner) {
            val rank = order.withIndex().associate { it.value to it.index }
            edit(order = next) { draft -> draft.copy(hosts = draft.hosts.sortedBy { rank[it.id] ?: Int.MAX_VALUE }) }
        } else saveOrder(next)
        schedule()
    }

    fun schedule(enroll: Boolean = false) {
        if (!hasIdentity && store.devices.isEmpty()) return
        requestEnrollment = requestEnrollment || enroll
        if (syncing) { repeatSync = true; return }
        scheduled?.cancel()
        scheduled = store.scope.launch { delay(350); sync() }
    }
    private suspend fun <T> together(values: List<T>, block: suspend (T) -> Unit) = coroutineScope {
        values.forEach { value -> launch { block(value) } }
    }
    suspend fun sync() {
        if (!store.loaded || store.backgrounded || syncing) return
        syncing = true
        val enroll = requestEnrollment
        requestEnrollment = false
        try {
            if (!hasIdentity) {
                if (unavailable || store.devices.isEmpty()) return
                together(store.devices.filter { it.record.workspaceHost == null }) { runCatching { it.refreshHost() } }
                currentCoroutineContext().ensureActive()
                if (hasIdentity || store.backgrounded || store.devices.none { it.hostInfo["workspaceEnroll"] == "1" }) return
                try { create() } catch (e: Exception) { error = e.reason() }
            }
            if (owner) together(store.devices.filter { it.record.workspaceHost == null }) { device ->
                val key = device.record.originKey
                try {
                    val info = device.refreshHost()
                    val id = info["workspaceHost"]
                    if (id == null) { status[key] = "请升级 Orbit Core"; return@together }
                    if (info["unifiedAccess"] == "1") {
                        if (id !in upgraded) upgraded.add(id)
                    } else upgraded.remove(id)
                    if (info["workspaceEnroll"] != "1" && info["workspaceOwner"] != "1" &&
                        roster?.hosts?.none { it.id == id } == true) {
                        status[key] = "仅本机连接"
                        return@together
                    }
                    capture(device, id)
                    status.remove(key)
                } catch (e: Exception) { status[key] = e.reason() }
            }
            val r = roster
            val state = identity
            if (r == null || state == null || store.backgrounded || !currentCoroutineContext().isActive) {
                requestEnrollment = requestEnrollment || enroll
                return
            }
            together(r.hosts) { host ->
                try {
                    exchange(host, state, enroll)
                    if (owner && host.id in upgraded && host.id in confirmed) {
                        val core = store.devices.find { it.record.credentials.origin == host.origin } ?: return@together
                        runCatching { core.request<List<AccessEntry>>("v1/access/policy") }
                            .onSuccess { permissions[host.id] = it }.onFailure { permissions.remove(host.id) }
                    }
                } catch (e: Exception) {
                    if (e is CancellationException) throw e
                    confirmed.remove(host.id)
                    permissions.remove(host.id)
                    if (e is OrbitFailure && e.code == "workspace_denied" && !owner) {
                        status[host.id] = "禁止访问"
                        try { store.forgetSuspended { it.workspaceHost == host.id } } catch (failure: Exception) { error = failure.reason() }
                        store.devices.find { it.record.workspaceHost == host.id }?.let { store.remove(it, "此电脑已禁止访问") }
                    } else status[host.id] = e.reason()
                }
            }
        } finally {
            syncing = false
            if (repeatSync) { repeatSync = false; schedule() }
        }
    }
    private fun capture(device: Connection, id: String) {
        if (!device.isPaired) return
        val r = roster ?: return
        val rec = device.record
        val ssh = store.vault.load<SSHProfile>(rec.sshKey)?.let { SpaceSSH(it.username, it.port) }
        val label = identity?.names?.get(id)
        val nickname = if (label == null) rec.nickname else label.nickname.ifEmpty { null }
        val host = SpaceHost(id, rec.credentials.origin, rec.name, nickname, rec.os, rec.policy,
            rec.lan?.copy(lastAddress = null), ssh)
        val old = r.hosts.find { it.id == id }
        if (old?.removed == true || (old == host && r.ownerDeviceKind != null)) return
        edit { draft ->
            if (old == null && draft.hosts.size >= 64) fail("电脑数量已达上限。")
            draft.copy(hosts = if (old == null) draft.hosts + host else draft.hosts.map { if (it.id == id) host else it })
        }
    }
    private fun accept(envelope: SignedRoster): SpaceRoster {
        val next = identity ?: throw CancellationException()
        val current = roster ?: throw CancellationException()
        val r = envelope.verified(current.root)
        if (r.revision > current.revision) {
            val member = r.clients.find { it.key == localKey }
            if (!owner && member == null) {
                store.quickPromptTransfer.clear()
                store.clipboard.forget(revokedLocally = true)
                store.forgetSuspended { true }
                store.devices.filter { it.record.workspaceHost != null }.forEach { store.remove(it, "此客户端已被移除。") }
                fail("此客户端已被移除。")
            }
            install(next.copy(envelope = envelope))
            repeatSync = true
            val identity = PairedHost.Renewal(r.root, localKey)
            store.forgetSuspended { record ->
                val host = r.hosts.find { it.id == record.workspaceHost }
                host == null || !record.matches(host, identity) || member?.effective(host.id) != HostAccess.prompt
            }
            for (device in store.devices) {
                val id = device.record.workspaceHost ?: continue
                val host = r.hosts.find { it.id == id && !it.removed }
                if (host == null || host.origin != device.record.credentials.origin || member?.effective(id) == HostAccess.deny) {
                    store.remove(device, "已取消共享这台电脑。")
                    continue
                }
                val previous = current.hosts.find { it.id == id }
                if (previous != host) {
                    val rec = device.record
                    store.update(device, rec.copy(name = host.name ?: rec.name, os = host.os ?: rec.os,
                        nickname = host.nickname, lan = host.lan ?: rec.lan))
                    if (previous?.policy != host.policy) device.setPolicy(host.policy)
                }
                // A signed downgrade may arrive through another computer while this one is offline.
                if (member?.effective(id) == HostAccess.read)
                    store.update(device, device.record.withWriteScope("read"))
            }
            applyOrder()
        }
        return r
    }
    private fun pairingProof(host: SpaceHost, device: Connection, state: SpaceIdentity, adopt: Boolean = false): String {
        val hash = device.record.credentials.ticket.digest()
        val value = if (adopt) "orbit-adopt-v1:${host.id}:${roster?.root.orEmpty()}:$hash" else "orbit-rebind-v1:${host.id}:$hash"
        return sign(state.secret, value.toByteArray())
    }
    private suspend fun exchange(host: SpaceHost, state: SpaceIdentity, enroll: Boolean) {
        currentCoroutineContext().ensureActive()
        if (store.backgrounded) throw CancellationException()
        if (!owner && (host.removed || paused(host.id))) return
        val device = store.devices.find { it.record.credentials.origin == host.origin }
        val label = state.names[host.id]
        val localOrder = state.order
        var sentName: String? = null
        var sentOrder: Long? = null
        val body = mutableMapOf<String, JsonElement>("envelope" to state.envelope.wire())
        if (device != null && !host.removed &&
            (label?.pending != null || (localOrder?.pending == true && device.hostInfo["workspaceOrder"] == null))) {
            val info = device.refreshHost()
            if (info["workspaceHost"] != host.id) fail("电脑身份不匹配。")
            if (label?.pending != null && info["workspaceNames"] == "1") {
                sentName = label.pending
                body["rename"] = fields("host" to host.id, "version" to label.version, "nickname" to sentName)
            }
        }
        val canOrder = device != null && !host.removed && device.hostInfo["workspaceOrder"] == "1" &&
            (localOrder?.version ?: 0) > 0
        val before = roster
        if (label?.pending == null && device != null && before != null && !enroll && confirmed[host.id] == before.revision &&
            (if (owner) device.hostInfo["workspaceHost"] == host.id else device.record.workspaceHost == host.id)) {
            val remote = device.request<SpaceRevision>("v1/workspace")
            val needsOrderPush = canOrder && (localOrder?.version ?: 0) > (remote.hostOrder?.version ?: 0)
            if (remote.root == before.root && remote.revision == before.revision && !needsOrderPush) {
                store.quickPromptTransfer.observe(device, remote.root, remote.quickPromptRequest)
                receiveName(remote.computerName, host, null)
                receiveOrder(remote.hostOrder, null)
                return
            }
        }
        if (canOrder && localOrder != null) {
            sentOrder = localOrder.version
            body["order"] = fields("version" to localOrder.version, "hosts" to localOrder.hosts)
        }
        val result: SpaceResponse
        if (owner) {
            if (device == null || device.hostInfo["workspaceHost"] != host.id) {
                confirmed.remove(host.id)
                status[host.id] = status[host.record("").originKey] ?: "等待管理端连接电脑"
                return
            }
            val bind = !host.removed && (enroll || device.hostInfo["workspaceEnroll"] == "1")
            body["enroll"] = bind.wire()
            if (bind) body["ownerProof"] = pairingProof(host, device, state).wire()
            result = device.request("v1/workspace", JsonObject(body))
        } else if (device != null) {
            var adopt = false
            if (device.record.workspaceHost == null) {
                val info = device.refreshHost()
                if (info["workspaceHost"] != host.id) fail("电脑身份不匹配。")
                adopt = info["unifiedAccess"] == "1" && info["manageAccess"] == null
                if (adopt) body["adopt"] = true.wire()
                body["memberKey"] = localKey.wire()
                body["memberProof"] = pairingProof(host, device, state, adopt).wire()
            } else if (device.record.workspaceHost != host.id) fail("电脑身份不匹配。")
            try {
                result = device.request("v1/workspace", JsonObject(body))
            } catch (e: OrbitFailure) {
                if (e.code == "workspace_denied" && adopt && device.isPaired) store.remove(device, "此电脑已禁止访问")
                throw e
            }
        } else result = claim(host, state, store.previousPairing(host))
        if (result.pending == true) {
            confirmed.remove(host.id)
            status[host.id] = "配对时未授权共享，请在电脑管理页确认"
            return
        }
        val previous = roster?.revision
        val remote = accept(result.envelope ?: fail("未收到工作空间配置。"))
        val current = roster?.hosts?.find { it.id == host.id } ?: return
        if (!owner && result.bound == true && device != null && device.record.workspaceHost == null) {
            store.update(device, device.record.copy(workspaceHost = host.id))
            runCatching { device.refreshHost(true) }
        } else if (!owner && device != null && device.record.workspaceHost == host.id &&
            (previous != remote.revision || confirmed[host.id] != remote.revision)) {
            runCatching { device.refreshHost(true) }
        }
        if (result.ticket != null && !current.removed && !paused(host.id) && current.origin == host.origin &&
            roster?.clients?.find { it.key == localKey }?.effective(host.id) in listOf(HostAccess.read, HostAccess.prompt) &&
            store.devices.none { it.record.originKey == current.record("").originKey })
            store.add(current.record(result.ticket), result.renewedFrom)
        confirmed[host.id] = remote.revision
        if (device != null) store.quickPromptTransfer.observe(device, remote.root, result.quickPromptRequest)
        receiveName(result.computerName, current, sentName)
        receiveOrder(result.hostOrder, sentOrder)
        applyOrder()
        status[host.id] = when {
            namePending(current) -> if (result.computerName == null) "名称待同步，请升级 Orbit Core" else "名称待同步"
            current.removed -> "已停止共享"
            !owner && device != null && device.record.workspaceHost == null -> "已同步 · 保留独立配对"
            else -> "已同步"
        }
    }
    private suspend fun claim(host: SpaceHost, state: SpaceIdentity, previous: PairedHost?): SpaceResponse {
        val router = HostRouter(store.app, store.scope)
        try {
            val record = host.record("").let { if (previous == null) it else it.withRouteFrom(previous) }
            // No claim has been sent yet. A slow Tailscale connection may have
            // exceeded the initial Wi-Fi discovery deadline after joining.
            val sessions = try { router.sessions(record) } catch (e: IOException) {
                currentCoroutineContext().ensureActive()
                if (record.policy != ConnectionPolicy.automatic) throw e
                router.reset()
                router.sessions(record.copy(policy = ConnectionPolicy.tailscaleOnly))
            }
            suspend fun post(body: JsonObject) = OrbitHTTP.fetch("workspace/claim", body, sessions.endpoint.url,
                null, sessions.transfers, 10000, host.origin).data.decodeToString()
            val challenge = json.decodeFromString<Challenge>(post(fields("key" to localKey)))
            val root = roster?.root
            if (challenge.host != host.id || root == null) fail("电脑身份已改变，请在管理端核对。")
            val proof = sign(state.secret, "orbit-claim-v1:${host.id}:$root:${challenge.nonce}".toByteArray())
            val binding = if (challenge.renewal == "1" && previous != null && previous == store.previousPairing(host))
                previous.credentials.ticket.digest() else null
            val result = json.decodeFromString<SpaceResponse>(post(fields("key" to localKey, "nonce" to challenge.nonce,
                "proof" to proof, "envelope" to state.envelope.wire(), "previousBinding" to binding)))
            return result.copy(renewedFrom = result.renewedFrom?.takeIf { it == binding })
        } finally { router.reset() }
    }
}
