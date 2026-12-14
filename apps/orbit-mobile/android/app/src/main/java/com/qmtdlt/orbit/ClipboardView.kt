@file:OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
package com.qmtdlt.orbit

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import java.io.File
import kotlinx.coroutines.*

internal fun clipSize(bytes: Long) = when {
    bytes >= (1L shl 30) -> "%.2f GiB".format(bytes.toDouble() / (1L shl 30))
    bytes >= (1L shl 20) -> "%.2f MiB".format(bytes.toDouble() / (1L shl 20))
    bytes >= 1024 -> "%.1f KiB".format(bytes.toDouble() / 1024)
    else -> "$bytes B"
}

internal fun ClipOffer.unavailable(board: SharedClipboard) = when {
    size > clipLimit -> "超过 1 GiB，无法取用。"
    !board.available(this) -> "来源设备已离线，请在来源设备打开 Orbit。"
    else -> null
}

internal class ClipPreviewState {
    var item by mutableStateOf<ClipPreview?>(null)
    var error by mutableStateOf<String?>(null)
}

@Composable internal fun clipPreview(board: SharedClipboard, offer: ClipOffer?, enabled: Boolean): ClipPreviewState {
    val connection = offer?.let { board.path(it.source) }
    val state = remember(offer, enabled, connection) { ClipPreviewState() }
    LaunchedEffect(state) {
        if (offer != null && enabled && connection != null && offer.kind != "file" && offer.size <= clipLimit) {
            try { state.item = board.preview(offer) }
            catch (e: Exception) { ensureActive(); state.error = (e as? OrbitFailure)?.message ?: "暂时无法读取预览。" }
        }
    }
    return state
}

@Composable internal fun ClipLabel(offer: ClipOffer, source: String, preview: ClipPreviewState, problem: String?,
    compact: Boolean = false, ghost: Boolean = false, click: (() -> Unit)? = null,
    dismiss: (() -> Unit)? = null, open: (() -> Unit)? = null) {
    val icon = when (offer.kind) {
        "image" -> Icons.Rounded.Photo
        "file" -> Icons.Rounded.Description
        else -> Icons.Rounded.ContentPaste
    }
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(if (compact) Rail else Panel)
        .then(if (click == null) Modifier else Modifier.clickable(onClick = click))
        .heightIn(min = 48.dp).padding(horizontal = if (compact) 10.dp else 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        val image = preview.item?.image
        if (image != null) PrivateImage(image, "共享图片缩略图",
            Modifier.size(if (compact) 40.dp else 72.dp).clip(RoundedCornerShape(9.dp)))
        else Glyph(icon, size = 20, color = Muted)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            val text = when (offer.kind) {
                "text" -> if (ghost) "共享文字" else preview.item?.text ?: "文字"
                "image" -> offer.name.ifEmpty { "图片" }
                else -> offer.name
            }
            Text(text, fontSize = 15.sp, lineHeight = 19.sp, color = if (compact) Muted else Ink,
                maxLines = if (compact) 1 else 4, overflow = TextOverflow.Ellipsis)
            Text("$source · ${clipSize(offer.size)}", fontSize = 12.sp, color = Muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            (problem ?: preview.error)?.let { Hint(it, Danger) }
        }
        if (click != null) Text(if (offer.kind == "text") "插入" else "添加", color = Blue, fontSize = 14.sp)
        if (open != null) LinkText("另存", Blue, click = open)
        if (dismiss != null) ActionIcon(Icons.Rounded.Close, "收起共享剪贴板", true, click = dismiss)
    }
}

@Composable private fun ClipRouteView(store: DeviceStore, peer: ClipPeer, back: () -> Unit) {
    val board = store.clipboard
    val active = board.routes[peer.key]
    var route by remember(peer.key, active) { mutableStateOf(active ?: ClipRoute()) }
    var issue by remember { mutableStateOf<String?>(null) }
    val policy = board.effective(route)?.policy
    val machines = store.devices
    val choices = listOf<String?>(null) + machines.map { it.record.scopeKey }
    fun save(value: ClipRoute?) {
        try { board.configure(peer.key, value); back() }
        catch (e: Exception) { issue = e.reason() }
    }
    TopBar(peer.name, back)
    Form {
        Section("通讯方式", footer = "关联电脑后跟随这台电脑的通讯方式。剪贴板只连接对方客户端，不通过电脑服务中转。") {
            PickerRow("关联电脑", route.computer, choices, { id ->
                if (id == null) "不关联" else machines.find { it.record.scopeKey == id }?.name ?: "电脑已断开"
            }) { route = route.copy(computer = it) }
            Separator()
            if (route.computer == null) PickerRow("通讯方式", route.policy, ConnectionPolicy.entries, { it.title }) {
                route = route.copy(policy = it)
            } else ValueRow("通讯方式", policy?.title ?: "请重新关联")
        }
        if (policy != null) Section("对方地址", footer = "局域网自动发现，也可手填 IPv4。通过 Tailscale 连接时，任意一端填写对方的地址即可。") {
            if (policy != ConnectionPolicy.tailscaleOnly)
                InputRow("局域网", route.lan, "自动发现") { route = route.copy(lan = it.trim()) }
            if (policy == ConnectionPolicy.automatic) Separator()
            if (policy != ConnectionPolicy.lanOnly)
                InputRow("Tailscale", route.tail, "100.x.x.x") { route = route.copy(tail = it.trim()) }
        }
        Hint(issue, Danger)
        ConnectionAction(if (active == null) "允许与此设备共享" else "保存", enabled = policy != null) { save(route) }
        if (active != null) LinkText("停止与此设备共享", Danger) { save(null) }
    }
}

@Composable private fun ClipActions(store: DeviceStore, offer: ClipOffer, add: (() -> Unit)?, reason: String?) {
    val board = store.clipboard
    val scope = rememberCoroutineScope()
    val app = store.app
    val unavailable = offer.unavailable(board)
    val preview = clipPreview(board, offer, unavailable == null)
    var saving by rememberSaveable { mutableStateOf<String?>(null) }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        val path = saving
        saving = null
        if (path != null) store.scope.launch {
            try {
                if (uri != null) {
                    withContext(Dispatchers.IO) {
                        val file = File(path)
                        app.contentResolver.openOutputStream(uri, "w")?.use { output ->
                            file.inputStream().use { input -> input.copyTo(output) }
                        } ?: fail("无法写入所选位置。")
                    }
                    board.notice = "文件已保存。"
                }
            } catch (_: Exception) { board.notice = "文件未保存，请检查所选位置。"}
            finally { File(path).delete() }
        }
    }
    fun transfer(copy: Boolean) {
        board.notice = null
        scope.launch {
            var downloaded: File? = null
            try {
                val file = board.download(offer)
                downloaded = file
                if (copy) {
                    offer.writeSystemClipboard(app, file)
                    if (offer.kind != "text") downloaded = null
                    board.notice = "已复制到本机剪贴板。"
                } else {
                    saving = file.path
                    save.launch(offer.filename)
                    downloaded = null
                }
            } catch (e: Exception) {
                ensureActive()
                board.notice = (e as? OrbitFailure)?.message ?: "无法取用，请检查连接及可用空间。"
            } finally { downloaded?.delete() }
        }
    }
    Section("最新内容") {
        ClipLabel(offer, board.title(offer.source), preview, unavailable)
        if (unavailable == null) {
            Separator()
            if (board.loading) FormRow("正在传输", "${clipSize(board.received)} / ${clipSize(offer.size)}") { Spinner() }
            else {
                if (add != null) {
                    FormRow(if (offer.kind == "text") "插入输入框" else "添加到对话", reason, color = if (reason == null) Blue else Muted,
                        click = add.takeIf { reason == null })
                    Separator()
                }
                val textTooBig = offer.kind == "text" && offer.size > clipboardTextBudget
                if (!textTooBig) {
                    FormRow("复制到本机剪贴板", color = Blue, icon = Icons.Rounded.ContentCopy, click = { transfer(true) })
                    Separator()
                }
                FormRow("另存为文件", if (textTooBig) "文字较长，请保存为文本文件。" else null,
                    color = Blue, icon = Icons.Rounded.Download, click = { transfer(false) })
            }
        }
    }
}

@Composable internal fun ClipboardView(store: DeviceStore, close: () -> Unit, reason: String? = null, add: (() -> Unit)? = null) {
    val board = store.clipboard
    val focused = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(focused, store.backgrounded) { if (focused && !store.backgrounded) board.focus() }
    var editing by remember { mutableStateOf<String?>(null) }
    val peer = board.peers.find { it.key == editing }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) { board.focus(); board.capture(true, uri) }
    }
    BackHandler(peer != null) { editing = null }
    if (peer != null) { ClipRouteView(store, peer) { editing = null }; return }
    TopBar("共享剪贴板", close, close = true)
    if (!board.ready) {
        EmptyView("请先加入工作空间", "在「设置」的「设备与授权」中添加客户端，再分别允许双方共享。", Icons.Rounded.ContentPaste)
        return
    }
    Form {
        val remote = board.remote
        val latest = board.latest
        if (remote != null) ClipActions(store, remote, add, reason)
        else Section("最新内容") {
            if (latest != null && latest.kind != "clear")
                FormRow(latest.name.ifEmpty { if (latest.kind == "text") "本机文字" else "本机图片" },
                    if (latest.size > clipLimit) "超过 1 GiB，无法取用。" else "来自本机 · ${clipSize(latest.size)}")
            else FormRow("暂无内容", "只保留最新一条。打开来源设备上的 Orbit 后再试。")
        }
        Hint(board.notice)
        if (board.routes.isNotEmpty()) Section("从本机共享", footer = "Orbit 在前台时检测剪贴板。复制只通知类型、名称和大小，取用时保持双方在线。") {
            FormRow("共享本机剪贴板", icon = Icons.Rounded.ContentPaste, color = Blue, click = { board.capture(true) })
            Separator()
            FormRow("选择文件", icon = Icons.Rounded.AttachFile, color = Blue, click = {
                runCatching { picker.launch(arrayOf("*/*")) }.onFailure { board.notice = "无法打开文件选择器。" }
            })
            if (latest != null && latest.kind != "clear") {
                Separator()
                FormRow("清空共享剪贴板", "不改变本机系统剪贴板。", color = Danger, click = board::clear)
            }
        }
        Section("允许共享的客户端", footer = "双方都需要允许。仅与可信设备共享，未标记的密码也可能被读取。点设备名称设置通讯方式。") {
            if (board.peers.isEmpty()) FormRow("暂无其他客户端", "可在「设备与授权」中邀请新设备。")
            board.peers.forEachIndexed { index, member ->
                val route = board.routes[member.key]
                val detail = when {
                    route == null -> "未开启"
                    board.effective(route) == null -> "关联电脑已断开"
                    else -> board.path(member.key)?.let { "在线 · $it" } ?: "等待连接"
                }
                if (index > 0) Separator()
                FormRow(member.name, detail, leading = { WorkspaceDeviceIcon(member.device, member.owner) },
                    click = { editing = member.key }) {
                    Switch(checked = route != null, onCheckedChange = { enabled ->
                        try { board.configure(member.key, if (enabled) ClipRoute() else null) }
                        catch (e: Exception) { board.notice = e.reason() }
                    })
                }
            }
        }
    }
}
