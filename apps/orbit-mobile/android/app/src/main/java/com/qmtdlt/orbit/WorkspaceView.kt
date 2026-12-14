@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.ClipData
import android.content.ClipboardManager
import android.graphics.Bitmap
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.os.PersistableBundle
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import java.net.URI
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.serialization.json.JsonObject

@Suppress("DEPRECATION")
suspend fun authenticate(context: android.content.Context, reason: String) = suspendCancellableCoroutine<Unit> { wait ->
    val cancel = CancellationSignal()
    wait.invokeOnCancellation { cancel.cancel() }
    BiometricPrompt.Builder(context).setTitle(reason).setDeviceCredentialAllowed(true).build()
        .authenticate(cancel, context.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                if (wait.isActive) wait.resume(Unit)
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                if (wait.isActive) wait.resumeWithException(OrbitFailure(errString.toString()))
            }
        })
}
@Composable fun ValueRow(title: String, value: String, mono: Boolean = false) {
    FormRow(title) { Text(value, Modifier.weight(1.5f, false), color = Muted, fontSize = 15.sp,
        textAlign = TextAlign.End, fontFamily = if (mono) FontFamily.Monospace else null) }
}
@Composable private fun qr(text: String, size: Int = 240) {
    val bitmap by produceState<Bitmap?>(null, text) {
        value = withContext(Dispatchers.Default) {
            runCatching {
                val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 900, 900)
                val pixels = IntArray(900 * 900) { if (matrix[it % 900, it / 900]) 0xff000000.toInt() else -1 }
                Bitmap.createBitmap(pixels, 900, 900, Bitmap.Config.ARGB_8888)
            }.getOrNull()
        }
    }
    Box(Modifier.fillMaxWidth().padding(vertical = 12.dp, horizontal = 14.dp), contentAlignment = Alignment.Center) {
        bitmap?.let {
            val shape = RoundedCornerShape(14.dp)
            Box(Modifier.clip(shape).background(Color.White).border(.5.dp, Ink.copy(.08f), shape).padding(14.dp)) {
                Image(it.asImageBitmap(), "工作空间邀请二维码", Modifier.size(size.dp),
                    filterQuality = androidx.compose.ui.graphics.FilterQuality.None)
            }
        }
    }
}
@Composable private fun copyButton(store: DeviceStore, title: String, value: String) {
    var copied by remember(value) { mutableStateOf(false) }
    FormRow(if (copied) "已复制" else title, color = Blue, icon = if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy,
        click = {
            val board = requireNotNull(store.app.getSystemService(ClipboardManager::class.java))
            val data = ClipData.newPlainText("Orbit", value)
            val token = uuid()
            val marker = "com.qmtdlt.orbit.invite"
            data.description.extras = PersistableBundle().apply {
                putBoolean(clipSensitive, true)
                putString(marker, token)
            }
            board.setPrimaryClip(data)
            copied = true
            store.scope.launch {
                delay(120000)
                runCatching {
                    if (board.primaryClipDescription?.extras?.getString(marker) == token) board.clearPrimaryClip()
                }
            }
        })
}
@Composable private fun linkField(title: String, parse: (String) -> Unit) {
    var input by remember(title) { mutableStateOf("") }
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Field(input, title, Modifier.weight(1f)) { input = it }
        LinkText("继续", Blue, input.isNotBlank()) { parse(input); input = "" }
    }
}
private fun Workspace.hostStatus(host: SpaceHost, revision: Long) = when {
    paused(host.id) -> "本机已断开"
    confirmed[host.id]?.let { it < revision } == true -> "等待同步"
    host.removed -> "已停止共享"
    roster?.clients?.find { it.key == localKey }?.effective(host.id) == HostAccess.deny -> "禁止访问"
    status[host.id] == "已同步" -> "已连接"
    else -> status[host.id] ?: "等待连接"
}
@Composable private fun computerRow(name: String, os: String?, status: String, open: () -> Unit) {
    FormRow(name, leading = { WorkspaceDeviceIcon(WorkspaceDevice.computer(os, name)) }, click = open) {
        Text(status, Modifier.weight(1f, false), fontSize = 14.sp, color = Muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Glyph(Icons.Rounded.ChevronRight, color = Muted, size = 18)
    }
}
@Composable private fun computers(store: DeviceStore, roster: SpaceRoster?, open: (String) -> Unit) {
    val space = store.workspace
    val hosts = roster?.hosts.orEmpty().filter { space.owner || !it.removed }
    val extra = store.devices.filter { d -> hosts.none { it.origin == d.record.credentials.origin } }
    Section("我的电脑") {
        hosts.forEachIndexed { index, host ->
            if (index > 0) Separator()
            val os = host.os?.takeIf { it.isNotBlank() }
                ?: store.devices.find { it.record.credentials.origin == host.origin }?.record?.os
            computerRow(space.title(host), os, space.hostStatus(host, roster?.revision ?: 0)) { open(host.origin) }
        }
        extra.forEachIndexed { index, device ->
            if (hosts.isNotEmpty() || index > 0) Separator()
            computerRow(device.name, device.record.os, space.status[device.record.originKey] ?: device.routeLabel ?: "未连接") {
                open(device.record.credentials.origin)
            }
        }
    }
}
@Composable private fun clientRow(space: Workspace, member: SpaceMember, open: () -> Unit) {
    val customized = space.roster?.hosts?.any { !it.removed &&
        (member.mode(it.id) != HostAccess.inherit || space.entry(member, it)?.limit != null) } == true
    val local = member.key == space.localKey
    val device = WorkspaceDevice.client(if (local) space.localDeviceKind else member.deviceKind, member.name)
    FormRow(member.name + if (local) " · 本机" else "",
        leading = { WorkspaceDeviceIcon(device) },
        click = open.takeIf { space.owner }) {
        Text(if (customized) "单独设置" else if (member.prompt) "可提问" else "只读", color = Muted, fontSize = 15.sp)
        if (space.owner) Glyph(Icons.Rounded.ChevronRight, color = Muted, size = 18)
    }
}
@Composable private fun clients(space: Workspace, r: SpaceRoster, open: (String) -> Unit, generateInvite: (Boolean) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Section("我的客户端", footer = if (space.owner && !space.serviceReady) "连接一台共享电脑后即可邀请。" else null) {
        val manager = WorkspaceDevice.client(if (space.owner) space.localDeviceKind else r.ownerDeviceKind)
        FormRow(if (space.owner) "管理端 · 本机" else "管理端", leading = { WorkspaceDeviceIcon(manager, owner = true) })
        for (member in r.clients) { Separator(); clientRow(space, member) { open(member.key) } }
        if (space.owner) {
            Separator()
            Box {
                FormRow("邀请客户端", color = if (space.serviceReady) Blue else Muted, icon = Icons.Rounded.PersonAddAlt,
                    click = { if (space.serviceReady) menu = true })
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("仅允许读取") }, { menu = false; generateInvite(false) })
                    DropdownMenuItem({ Text("允许提问和执行任务") }, { menu = false; generateInvite(true) })
                }
            }
        }
    }
}
@Composable private fun advanced(content: @Composable ColumnScope.() -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Section {
        FormRow("高级设置", click = { expanded = !expanded }) {
            Glyph(if (expanded) Icons.Rounded.ExpandMore else Icons.Rounded.ChevronRight, color = Muted)
        }
        if (expanded) { Separator(); content() }
    }
}
@Composable fun WorkspaceView(store: DeviceStore, close: () -> Unit) {
    val space = store.workspace
    val transfer = space.transfer
    val invitation = space.invitation
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf(Build.MODEL) }
    var applicant by remember { mutableStateOf<JoinLink?>(null) }
    var prompt by remember { mutableStateOf(false) }
    var approving by remember { mutableStateOf(false) }
    var leave by remember { mutableStateOf(false) }
    var computer by remember { mutableStateOf<String?>(null) }
    var client by remember { mutableStateOf<String?>(null) }
    fun perform(action: () -> Unit) {
        transfer.message = null
        space.error = null
        try { action() } catch (e: Exception) { transfer.message = e.reason() }
    }
    fun parse(value: String) = perform {
        val clean = value.trim()
        if (invitation.busy) fail("请先完成当前邀请。")
        if (clean.startsWith(SpaceInvite.prefix)) {
            if (space.hasIdentity) fail("本机已加入工作空间。")
            invitation.prepare(clean)
            transfer.stop()
        } else if (space.owner) {
            if (!space.serviceReady) fail("请先同步并让一台电脑信任工作空间。")
            invitation.cancel()
            applicant = JoinLink.parse(clean)
            prompt = false
        } else transfer.open(JoinLink.decode(clean, JoinLink.response))
    }
    fun handleURL() {
        val value = space.routedLink ?: return
        if (value.startsWith(JoinLink.request) && space.owner && !space.serviceReady) {
            transfer.message = "请先同步工作空间，连接成功后会自动读取加入链接。"
            space.schedule()
            return
        }
        space.routedLink = null
        computer = null
        client = null
        if (value.isNotBlank()) parse(value)
    }
    fun authorize(reason: String, action: () -> Unit) {
        if (approving) return
        approving = true
        transfer.message = null
        scope.launch {
            try { authenticate(context, reason); if (space.owner) perform(action) }
            catch (e: Exception) { transfer.message = e.reason() }
            finally { approving = false }
        }
    }
    fun generateInvite(allow: Boolean) {
        prompt = allow
        authorize("邀请新设备访问工作空间") { invitation.invite(allow) }
    }
    fun approve(join: JoinLink) = authorize("授权新设备访问工作空间") {
        if (applicant == join) { transfer.approve(join, prompt); applicant = null }
    }
    val scan = Scanner(::parse) { transfer.message = "相机不可用，请粘贴链接。" }
    @Composable fun scanButton() = FormRow("扫描二维码", color = Blue, icon = Icons.Rounded.QrCodeScanner, click = scan)
    DisposableEffect(space) {
        space.schedule()
        onDispose {
            if ((context as? android.app.Activity)?.isChangingConfigurations != true) {
                space.routedLink = null
                invitation.cancel()
                transfer.clearReply()
                transfer.stop()
            }
        }
    }
    LaunchedEffect(space.routedLink, space.serviceReady) { handleURL() }
    BackHandler(computer != null || client != null) { computer = null; client = null }
    val roster = space.roster
    val offer = invitation.offered
    val join = applicant
    val incoming = transfer.incomingRoster
    val request = transfer.request
    if (computer != null) ComputerAccessView(store, computer.orEmpty()) { computer = null }
    else if (client != null) ClientPermissionsView(space, client.orEmpty()) { client = null }
    else {
        TopBar("设备与授权", close) { if (approving || space.syncing) Spinner() }
        if (!store.loaded) EmptyView("无法读取设备", store.notice.orEmpty()) { LinkText("重新读取设备") { store.restore() } }
        else Form {
            val notice = invitation.notice?.takeIf { it.isNotBlank() }
            val failure = (invitation.failure ?: transfer.message ?: space.error)?.takeIf { it.isNotBlank() }
            if (notice != null || failure != null) Section {
                if (notice != null) Text(notice, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Muted, fontSize = 14.sp, lineHeight = 19.sp)
                if (notice != null && failure != null) Separator()
                if (failure != null) Text(failure, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp)
            }
            when {
                roster != null && space.owner && join != null -> {
                    Section("请与新设备核对确认码", footer = "新设备可以读取所有当前和今后共享的电脑。允许提问后，可在已许可的电脑上执行任务。") {
                        ValueRow("新设备", join.name)
                        ValueRow("确认码", join.code, true)
                        ToggleRow("允许提问", prompt) { prompt = it }
                        FormRow("确认码一致，批准加入", color = Blue, click = { approve(join) })
                        FormRow("取消", click = { applicant = null })
                    }
                }
                roster != null && space.owner && transfer.reply.isNotEmpty() -> {
                    Section("已授权，请在新设备核对指纹", footer = "新设备未自动收到配置时，复制确认链接给它。若未完成加入，请在客户端列表移除该授权。") {
                        copyButton(store, "复制确认链接", transfer.reply)
                        FormRow("完成", click = transfer::clearReply)
                    }
                }
                roster != null && space.owner && invitation.busy -> {
                    Section(if (prompt) "邀请客户端 · 可提问" else "邀请客户端 · 只读",
                        footer = "分享后请回到此页。新设备扫码或打开链接，点「加入工作空间」即可。邀请只限一台设备，2 分钟内有效，请勿转发给他人。") {
                        if (invitation.link.isNotEmpty()) {
                            qr(invitation.link)
                            copyButton(store, "复制邀请链接", invitation.link)
                            FormRow("取消邀请", click = invitation::cancel)
                        } else FormRow("正在处理邀请…") { Spinner() }
                    }
                }
                roster != null -> {
                    computers(store, roster) { computer = it }
                    clients(space, roster, { client = it }, ::generateInvite)
                    advanced {
                        ValueRow("工作空间指纹", roster.fingerprint, true)
                        FormRow("立即同步", color = Blue, icon = Icons.Rounded.Sync, click = { if (!space.syncing) space.schedule(space.owner) })
                        if (space.owner && space.serviceReady) {
                            var legacy by remember { mutableStateOf(false) }
                            FormRow("接收旧版加入申请", click = { legacy = !legacy }) { Glyph(Icons.Rounded.ExpandMore) }
                            if (legacy) { linkField("粘贴新设备的加入链接", ::parse); scanButton() }
                        }
                        FormRow("退出工作空间", color = Danger, click = { leave = true })
                    }
                }
                offer != null -> Section("工作空间邀请", footer = "加入后自动同步共享的电脑。请只接受来自自己管理端的邀请。") {
                    val remaining by produceState(offer.expires - epochNow(), offer.expires) {
                        while (true) {
                            value = (offer.expires - epochNow()).coerceAtLeast(0L)
                            if (value == 0L) break
                            delay(1000)
                        }
                    }
                    ValueRow("来自", URI(offer.origin).host)
                    ValueRow("工作空间指纹", offer.fingerprint, true)
                    ValueRow("权限", if (offer.prompt) "读取和提问（限获准电脑）" else "只读")
                    if (remaining <= 0) {
                        if (invitation.failure == null) FormRow("邀请已过期，请让管理端重新邀请", color = Muted)
                    } else if (invitation.busy) {
                        FormRow(invitation.joinStep, "邀请剩余 $remaining 秒") { Spinner() }
                    } else {
                        InputRow("本机名称", name, "本机名称") { name = it }
                        FormRow("加入工作空间", "邀请剩余 $remaining 秒", color = Blue, click = { invitation.accept(name) })
                    }
                    FormRow("取消", click = invitation::cancel)
                }
                incoming != null -> Section("核对管理端的工作空间指纹") {
                    Text(incoming.fingerprint, Modifier.padding(16.dp), fontSize = 22.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold)
                    incoming.hosts.filterNot { it.removed }.forEach { ValueRow(it.title, URI(it.origin).host) }
                    FormRow("指纹一致，加入工作空间", color = Blue, click = { perform(transfer::accept) })
                    FormRow("取消", click = transfer::stop)
                }
                request != null -> {
                    Section("请用管理端扫码或粘贴链接", footer = "链接有效期 2 分钟。请保留此页面，核对确认码后在管理端批准。") {
                        qr(transfer.link, 222)
                        ValueRow("确认码", request.code, true)
                        copyButton(store, "复制加入链接", transfer.link)
                        FormRow("重新生成", click = { perform { transfer.start(name) } })
                    }
                    Section("没有自动收到确认？", footer = "不在同一局域网或网络限制设备互访时，可用确认链接完成加入。") {
                        linkField("粘贴管理端返回的确认链接", ::parse)
                    }
                    LinkText("取消申请", click = transfer::stop)
                }
                else -> {
                    if (store.devices.isNotEmpty()) {
                        computers(store, null) { computer = it }
                        if (space.syncing) Section { FormRow("正在同步授权…") { Spinner() } }
                        else Text("用本机邀请其他客户端，需要在配对时勾选「管理这台电脑的授权」。已有配对可在电脑管理页开启远程管理。",
                            Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
                    }
                    Section("接受邀请") { scanButton(); Separator(); linkField("粘贴管理端的邀请链接", ::parse) }
                    advanced {
                        InputRow("本机名称", name, "本机名称") { name = it }
                        FormRow("生成旧版加入申请", color = Blue, click = { perform { transfer.start(name) } })
                    }
                }
            }
            invitation.joinReport?.let { report ->
                var expanded by remember(report) { mutableStateOf(false) }
                Section {
                    FormRow("加入诊断", click = { expanded = !expanded }) {
                        Glyph(if (expanded) Icons.Rounded.ExpandMore else Icons.Rounded.ChevronRight, color = Muted)
                    }
                    if (expanded) DiagnosticRows(report, store.clipboard)
                }
            }
        }
    }
    if (leave) Alert("退出工作空间？", if (space.owner) "本机会删除管理密钥，无法继续管理此工作空间。请先在各电脑管理页解除信任，否则已有客户端仍可访问。独立配对不受影响。"
        else "本机将删除工作空间密钥和关联的电脑配对。下次需要重新加入。", { leave = false }, "退出", true) { perform(space::leave) }
}

@Composable private fun ClientPermissionsView(space: Workspace, key: String, close: () -> Unit) {
    val member = space.roster?.clients?.find { it.key == key }
    var removing by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    fun save(action: () -> Unit) {
        try { action(); error = null } catch (e: Exception) { error = e.reason() }
    }
    TopBar(member?.name ?: "客户端", close)
    if (member == null || !space.owner) return
    Form {
        Section("默认权限", footer = "关闭后仍可读取项目和对话。单独设置过的电脑保留各自的权限。") {
            ToggleRow("允许提问", member.prompt) { save { space.setPrompt(member, it) } }
        }
        Section("电脑访问权限", footer = "选择「跟随默认权限」可清除单独设置。离线电脑收到更新后生效。") {
            val hosts = space.roster?.hosts.orEmpty().filterNot { it.removed }
            hosts.forEachIndexed { index, host ->
                if (index > 0) Separator()
                accessRow(space, member, host) { save { space.setAccess(it, member, host) } }
            }
        }
        error?.takeIf { it.isNotBlank() }?.let { message ->
            Section { Text(message, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp) }
        }
        Section { FormRow("移除客户端", color = Danger, click = { removing = true }) }
    }
    if (removing) Alert("移除「${member.name}」？", "移除后将失去已纳入管理的电脑访问权。尚未合并的独立配对不受影响。",
        { removing = false }, "移除客户端", true) { save { space.revoke(member); close() } }
}
@Composable private fun accessRow(space: Workspace, member: SpaceMember, host: SpaceHost, change: (HostAccess) -> Unit) {
    val entry = space.entry(member, host)
    val pending = space.confirmed[host.id] != space.roster?.revision
    val supported = host.id in space.upgraded
    val blocked = entry?.limit == "blocked"
    val selected = if (entry?.limit == "remote" && !pending) HostAccess.read else member.mode(host.id)
    val status = when {
        !supported -> "需连接新版 Orbit Core 才能单独设置"
        pending -> "等待电脑同步"
        blocked -> "电脑本机已撤销访问"
        member.effective(host.id) == HostAccess.deny -> "已禁止通过共享访问"
        entry?.limit == "local" -> "电脑本机限制为只读"
        entry?.id?.isEmpty() == true -> "等待客户端连接。已有独立配对将在新版客户端同步时合并。"
        entry == null -> "暂时无法确认实际权限"
        entry.prompt -> "当前可提问"
        else -> "当前只读"
    }
    if (supported && !blocked) PickerRow(space.title(host), selected, HostAccess.entries, { it.title }, change = change)
    else ValueRow(space.title(host), selected.title)
    Text(status, Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp), color = Muted, fontSize = 12.sp)
}
@Composable private fun ComputerAccessView(store: DeviceStore, origin: String, close: () -> Unit) {
    val space = store.workspace
    val core = store.devices.find { it.record.credentials.origin == origin }
    val current = space.roster?.hosts?.find { it.origin == origin }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var entries by remember { mutableStateOf<List<AccessEntry>>(emptyList()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var removing by remember { mutableStateOf<AccessEntry?>(null) }
    var stopSharing by remember { mutableStateOf(false) }
    fun setShared(host: SpaceHost, value: Boolean) {
        try { space.setShared(host, value) } catch (e: Exception) { error = e.reason() }
    }
    suspend fun update(body: JsonObject? = null) {
        if (busy || core == null) return
        busy = true
        try {
            if (body == null) {
                val info = core.refreshHost(true)
                error = null
                if (info["manageAccess"] != "1") { entries = emptyList(); return }
            } else authenticate(context, "修改「${core.name}」的设备授权")
            val result = core.request<List<AccessEntry>>("v1/access", body)
            entries = result.filter { !it.current && (!it.workspace || !space.owner || current == null) }.sortedBy { it.name }
            error = null
        } catch (e: Exception) {
            entries = emptyList()
            error = e.reason()
        } finally { busy = false }
    }
    LaunchedEffect(core) { update() }
    TopBar(core?.name ?: current?.let { space.title(it) } ?: "电脑", close)
    RefreshArea({ update() }) {
        Form {
            if (current != null) Section {
                if (space.owner) {
                    ToggleRow("共享给客户端", !current.removed) {
                        if (it) setShared(current, true) else stopSharing = true
                    }
                    Separator()
                } else if (space.paused(current.id)) {
                    FormRow("重新连接", color = Blue, click = {
                        try { space.pause(current.id, false) } catch (e: Exception) { error = e.reason() }
                    })
                    Separator()
                }
                ValueRow("同步状态", space.status[current.id] ?: "等待同步")
            }
            if (core != null) {
                Section("本机") {
                    ValueRow("通讯方式", core.policy.title)
                    core.hostInfo["mode"]?.let {
                        Separator()
                        ValueRow("访问权限", if (it == "prompt") "可提问" else "只读")
                    }
                }
                if (busy) Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.Center) { Spinner() }
                if (entries.isNotEmpty()) Section("其他设备", footer = "开关只控制这台电脑的提问权限。已加入的普通客户端连接后会自动合并，其他独立设备可通过邀请加入。") {
                    entries.forEachIndexed { index, entry ->
                        if (index > 0) Separator()
                        FormRow(entry.name, detail = if (entry.protectedEntry) null else if (entry.prompt) "允许提问" else "只读") {
                            if (entry.protectedEntry) Hint("管理端")
                            else {
                                val canToggle = !busy && (entry.prompt || entry.canAllow)
                                Box(Modifier.alpha(if (canToggle) 1f else .45f)
                                    .semantics { contentDescription = "允许${entry.name}提问" }
                                    .clickable(enabled = canToggle) {
                                        scope.launch { update(fields("id" to entry.id, "allow" to !entry.prompt)) }
                                    }) { OrbitSwitchStyle.makeBody(entry.prompt) }
                                Spacer(Modifier.width(4.dp))
                                LinkText("撤销", Danger, !busy, size = 15) { removing = entry }
                            }
                        }
                    }
                }
                if (!busy && current == null && core.hostInfo["manageAccess"] == null)
                    Text("仅本机连接。如需管理普通配对，请在电脑上为本机开启远程管理。",
                        Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
            }
            error?.takeIf { it.isNotBlank() }?.let { message ->
                Section {
                    Text(message, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp)
                    Separator()
                    FormRow("重新读取", color = Blue, click = { scope.launch { update() } })
                }
            }
        }
    }
    if (stopSharing && current != null) Alert("停止共享「${space.title(current)}」？",
        "已纳入管理的客户端将在同步后断开，保留管理端连接。", { stopSharing = false }, "停止共享", true) { setShared(current, false) }
    removing?.let { entry -> Alert("撤销访问？", "撤销「${entry.name}」的访问", { removing = null }, "撤销", true) {
        scope.launch { update(fields("id" to entry.id, "revoke" to true)) }
    } }
}
