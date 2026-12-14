@file:OptIn(androidx.compose.ui.ExperimentalComposeUiApi::class)
package com.qmtdlt.orbit

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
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

internal class ClipPreviewState(initial: ClipPreview?) {
    var item by mutableStateOf(initial)
    var error by mutableStateOf<String?>(null)
}

@Composable internal fun clipPreview(board: SharedClipboard, offer: ClipOffer?, enabled: Boolean): ClipPreviewState {
    val connection = offer?.let { board.connection(it) }
    val state = remember(board, offer) { ClipPreviewState(board.previewFor(offer)) }
    // A replacement link may still say "局域网". Retry an unfinished preview
    // on the actual new link, keeping a successful one for the same offer.
    LaunchedEffect(state, enabled, connection) {
        if (offer != null && enabled && connection != null && offer.kind != "file" &&
            offer.size <= clipLimit && state.item == null) {
            state.error = null
            try { state.item = board.preview(offer) }
            catch (e: Exception) {
                ensureActive()
                if (board.connection(offer) === connection)
                    state.error = (e as? OrbitFailure)?.message ?: "暂时无法读取预览。"
            }
        }
    }
    return state
}

@Composable private fun ClipThumb(offer: ClipOffer, image: ByteArray?, size: Dp, tint: Color = Accent) {
    val radius = size * 0.24f
    val shape = RoundedCornerShape(radius)
    if (image != null) {
        PrivateImage(image, "共享图片缩略图",
            Modifier.size(size).clip(shape).border(.5.dp, Ink.copy(.1f), shape), crop = true)
    } else {
        val icon = when (offer.kind) {
            "image" -> Icons.Rounded.Photo
            "file" -> Icons.Rounded.Description
            else -> Icons.Rounded.ContentPaste
        }
        Box(Modifier.size(size).clip(shape).background(tint.copy(.12f)), contentAlignment = Alignment.Center) {
            Glyph(icon, size = (size.value * 0.48f).toInt(), color = tint)
        }
    }
}

@Composable private fun ClipTileButton(title: String, icon: ImageVector, modifier: Modifier = Modifier,
                                       enabled: Boolean = true, click: () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    val contentColor = if (enabled) Ink else Muted.copy(.5f)
    Row(modifier.clip(shape).background(Group.copy(.65f)).border(.8.dp, Ink.copy(.1f), shape)
        .clickable(enabled = enabled, onClick = click).heightIn(min = 42.dp).padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically) {
        Glyph(icon, size = 18, color = if (enabled) Muted else Muted.copy(.4f))
        Text(title, color = contentColor, fontSize = 14.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable internal fun ClipSuggestionPill(offer: ClipOffer, source: String, preview: ClipPreviewState,
                                            enabled: Boolean, reconnecting: Boolean,
                                            click: () -> Unit, dismiss: () -> Unit) {
    val shape = RoundedCornerShape(16.dp)
    val title = when (offer.kind) {
        "text" -> preview.item?.text?.replace(Regex("\\s+"), " ")?.trim()?.ifEmpty { null }
            ?: if (preview.item != null || preview.error != null || reconnecting) "共享文字" else "正在加载预览…"
        "image" -> offer.name.ifEmpty { "图片" }
        else -> offer.name
    }
    val error = preview.error.takeUnless { reconnecting }
    Row(Modifier.fillMaxWidth().padding(bottom = 6.dp).shadow(4.dp, shape).clip(shape).background(Panel)
        .border(.8.dp, Ink.copy(.13f), shape).padding(start = 6.dp, top = 5.dp, bottom = 5.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(Modifier.weight(1f).clip(RoundedCornerShape(11.dp)).clickable(enabled = enabled, onClick = click)
            .padding(start = 2.dp, top = 2.dp, bottom = 2.dp, end = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            ClipThumb(offer, preview.item?.image, 36.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(title, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.Medium, color = Ink,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(error ?: "来自 $source · ${clipSize(offer.size)}", fontSize = 12.sp, lineHeight = 16.sp,
                    color = if (error != null) Danger else Muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Box(Modifier.clip(CircleShape).background(Accent.copy(.14f)).padding(horizontal = 10.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center) {
                Text(if (reconnecting) "重连中" else if (offer.kind == "text") "插入" else "添加",
                    color = if (enabled) Accent else Muted, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        Box(Modifier.size(34.dp).clip(CircleShape).clickable(onClick = dismiss), contentAlignment = Alignment.Center) {
            Glyph(Icons.Rounded.Close, "收起共享剪贴板", size = 18, color = Muted)
        }
    }
}

@Composable private fun ClipRouteView(board: SharedClipboard, peer: ClipPeer, back: () -> Unit) {
    val active = board.routes[peer.key]
    val paused = board.paused[peer.key]
    var route by remember(peer.key, active, paused) { mutableStateOf(active ?: paused ?: ClipRoute()) }
    var issue by remember { mutableStateOf<String?>(null) }
    val policy = route.policy
    fun save(value: ClipRoute?) {
        try { board.configure(peer.key, value); back() }
        catch (e: Exception) { issue = e.reason() }
    }
    TopBar(peer.name, back)
    Form {
        if (paused != null) Hint("无法恢复原来的连接方式，共享已暂停。请确认后重新开启。", Orange)
        Section("通讯方式", footer = "智能选择优先使用局域网。固定模式只用指定网络。") {
            PickerRow("连接方式", policy, ConnectionPolicy.entries, { it.title }) {
                route = route.copy(policy = it)
            }
        }
        Section("对方地址", footer = "局域网自动发现，也可手填 IPv4。通过 Tailscale 连接时，任意一端填写对方的地址即可。") {
            if (policy != ConnectionPolicy.tailscaleOnly)
                InputRow("局域网", route.lan, "自动发现") { route = route.copy(lan = it.trim()) }
            if (policy == ConnectionPolicy.automatic) Separator()
            if (policy != ConnectionPolicy.lanOnly)
                InputRow("Tailscale", route.tail, "100.x.x.x") { route = route.copy(tail = it.trim()) }
        }
        Hint(issue, Danger)
        ConnectionAction(if (active == null) "允许与此设备共享" else "保存") { save(route) }
        if (active != null) LinkText("停止与此设备共享", Danger) { save(null) }
        if (paused != null) LinkText("清除已保存的设置", Danger) { save(null) }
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
            } catch (_: Exception) { board.notice = "文件未保存，请检查所选位置。" }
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
    val source = board.title(offer.source)
    val title = when (offer.kind) {
        "text" -> "来自 $source 的文字"
        "image" -> offer.name.ifEmpty { "图片" }
        else -> offer.name
    }
    Section("最新内容") {
        Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                ClipThumb(offer, preview.item?.image, 44.dp)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(title, fontSize = 16.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold, color = Ink,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text("$source · ${clipSize(offer.size)}", fontSize = 13.sp, color = Muted,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (!board.loading) {
                    ActionIcon(Icons.Rounded.DeleteOutline, "清空共享剪贴板", color = Muted, size = 20, click = board::clear)
                }
            }
            if (offer.kind == "text") {
                preview.item?.text?.takeIf { it.isNotEmpty() }?.let { snippet ->
                    Text(snippet, Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Group.copy(.7f))
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                        fontSize = 14.sp, lineHeight = 20.sp, color = Ink, maxLines = 5, overflow = TextOverflow.Ellipsis)
                }
            }
            when {
                unavailable != null -> Row(verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Glyph(Icons.Rounded.ErrorOutline, size = 16, color = Orange)
                    Text(unavailable, fontSize = 13.sp, lineHeight = 18.sp, color = Orange)
                }
                board.loading -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    val fraction = if (offer.size > 0) (board.received.toFloat() / offer.size.toFloat()).coerceIn(0f, 1f) else 0f
                    Box(Modifier.fillMaxWidth().height(5.dp).clip(CircleShape).background(Rail)) {
                        Box(Modifier.fillMaxWidth(fraction).fillMaxHeight().background(Accent, CircleShape))
                    }
                    Text("正在传输 · ${clipSize(board.received)} / ${clipSize(offer.size)}", fontSize = 12.sp, color = Muted)
                }
                else -> {
                    preview.error?.let { Hint(it, Muted) }
                    if (add != null && reason != null) Hint("${reason}仍可保存到本机。", Muted)
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (add != null && reason == null) {
                            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Accent)
                                .clickable(onClick = add).heightIn(min = 44.dp).padding(horizontal = 16.dp),
                                horizontalArrangement = Arrangement.Center, verticalAlignment = Alignment.CenterVertically) {
                                Text(if (offer.kind == "text") "插入输入框" else "添加到对话",
                                    color = Paper, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        val textTooBig = offer.kind == "text" && offer.size > clipboardTextBudget
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (!textTooBig) {
                                ClipTileButton("复制到本机", Icons.Rounded.ContentCopy, Modifier.weight(1f)) { transfer(true) }
                            }
                            ClipTileButton(if (textTooBig) "保存为文本文件" else "另存为文件", Icons.Rounded.Download,
                                Modifier.weight(1f)) { transfer(false) }
                        }
                    }
                }
            }
        }
    }
}

@Composable internal fun ClipboardView(store: DeviceStore, close: () -> Unit, reason: String? = null,
                                       add: (() -> Unit)? = null, modal: Boolean = true) {
    val board = store.clipboard
    val focused = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(focused, store.backgrounded) { if (focused && !store.backgrounded) board.focus() }
    var editing by remember { mutableStateOf<String?>(null) }
    val peer = board.peers.find { it.key == editing }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) { board.focus(); board.capture(true, uri) }
    }
    BackHandler(peer != null) { editing = null }
    if (peer != null) { ClipRouteView(board, peer) { editing = null }; return }
    TopBar("共享剪贴板", close, close = modal)
    if (!board.ready) {
        EmptyView("请先加入工作空间", "在「设置 → 设备与授权」中加入工作空间后，即可在可信设备间直连共享剪贴板。", Icons.Rounded.ContentPaste)
        return
    }
    Form {
        val remote = board.remote
        val latest = board.latest
        val onlineCount = board.peers.count { board.path(it.key) != null && it.key in board.routes }
        if (board.routes.isNotEmpty()) {
            if (remote != null) ClipActions(store, remote, add, reason)
            else Section("最新内容") {
                if (latest != null && latest.kind != "clear") {
                    Column(Modifier.fillMaxWidth().padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            ClipThumb(latest, null, 42.dp)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(latest.name.ifEmpty { if (latest.kind == "text") "本机文字" else "本机图片" },
                                    fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = Ink,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(if (latest.size > clipLimit) "超过 1 GiB，无法取用。" else "来自本机 · ${clipSize(latest.size)}",
                                    fontSize = 13.sp, color = if (latest.size > clipLimit) Orange else Muted,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            ActionIcon(Icons.Rounded.DeleteOutline, "清空共享剪贴板", color = Muted, size = 20, click = board::clear)
                        }
                        if (latest.size <= clipLimit) {
                            Text(if (onlineCount == 0) "等待共享设备连接，请确认双方已互选并打开 Orbit。" else "已连接的设备可以预览或取用。",
                                fontSize = 12.sp, color = Muted)
                        }
                    }
                } else {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Glyph(Icons.Rounded.ContentPaste, size = 22, color = Muted)
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text("暂无共享内容", fontSize = 15.sp, fontWeight = FontWeight.Medium, color = Muted)
                            Text("其他设备共享的文字、图片或文件会显示在这里。", fontSize = 12.sp, color = Muted)
                        }
                    }
                }
            }
            Hint(board.notice)
            Section("从本机共享", footer = "Orbit 内的复制按钮会直接共享。关闭自动共享后，可点「本机剪贴板」手动共享其他应用的内容。接收其他设备的内容不受影响。") {
                ToggleRow("自动共享本机剪贴板", board.autoShare, "开启后，回到 Orbit 时也会读取并共享新复制的内容。") {
                    runCatching { board.setAutoShare(it) }.onFailure { board.notice = "未能保存自动共享设置。" }
                }
                Separator()
                Row(Modifier.fillMaxWidth().padding(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ClipTileButton("本机剪贴板", Icons.Rounded.ContentPaste, Modifier.weight(1f)) { board.capture(true) }
                    ClipTileButton("选择文件", Icons.Rounded.AttachFile, Modifier.weight(1f)) {
                        runCatching { picker.launch(arrayOf("*/*")) }.onFailure { board.notice = "无法打开文件选择器。" }
                    }
                }
            }
        } else {
            Hint(board.notice)
        }

        val peersTitle = if (board.routes.isNotEmpty()) {
            if (onlineCount > 0) "共享设备 · $onlineCount 台在线" else "共享设备 · 等待连接"
        } else "共享设备"
        Section(peersTitle, footer = "双方开启对方并打开 Orbit 后互通。点设备可设置通讯方式和地址。仅与可信设备共享，未标记的密码也可能被读取。") {
            if (board.peers.isEmpty()) FormRow("暂无其他客户端", "可在「设备与授权」中邀请新设备。")
            board.peers.forEachIndexed { index, member ->
                val route = board.routes[member.key]
                val paused = member.key in board.paused
                val path = board.path(member.key)
                val dotColor = when {
                    paused -> Orange
                    route == null -> null
                    path != null -> Success
                    else -> Muted.copy(.5f)
                }
                val detail = when {
                    paused -> "已暂停 · 请确认连接方式"
                    route == null -> "未开启"
                    path != null -> "在线 · $path · ${route.policy.title}"
                    else -> "等待连接 · ${route.policy.title}"
                }
                if (index > 0) Separator()
                Row(Modifier.fillMaxWidth().clickable { editing = member.key }
                    .heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    WorkspaceDeviceIcon(member.device, member.owner)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(member.name, fontSize = 16.sp, lineHeight = 20.sp, color = Ink,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            if (dotColor != null) Box(Modifier.size(6.dp).clip(CircleShape).background(dotColor))
                            Text(detail, fontSize = 13.sp, lineHeight = 17.sp,
                                color = if (paused) Orange else Muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    Glyph(Icons.Rounded.ChevronRight, size = 18, color = Muted.copy(.55f))
                    Box(Modifier.clip(CircleShape).semantics {
                        role = Role.Switch
                        contentDescription = "与 ${member.name} 共享剪贴板"
                    }.clickable {
                        if (paused) editing = member.key
                        else try { board.configure(member.key, if (route == null) ClipRoute() else null) }
                        catch (e: Exception) { board.notice = e.reason() }
                    }) {
                        OrbitSwitchStyle.makeBody(route != null)
                    }
                }
            }
        }
    }
}
