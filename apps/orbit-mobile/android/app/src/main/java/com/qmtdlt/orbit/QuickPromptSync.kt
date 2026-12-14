package com.qmtdlt.orbit

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.*

@Composable internal fun QuickPromptShareDialog(store: DeviceStore) {
    val transfer = store.quickPromptTransfer
    transfer.error?.let {
        Alert("未能分享快捷提示词", it, { transfer.error = null })
        return
    }
    val request = transfer.waiting ?: return
    val peer = transfer.peers.find { it.key == request.peer } ?: return
    val count = store.quickPrompts.items.size
    fun reject() = transfer.respond(request, false)
    AlertDialog(onDismissRequest = ::reject, title = { Text("允许拉取快捷提示词？") },
        text = { Text("「${peer.title}」请求通过工作空间电脑获取本机全部 $count 条快捷提示词，包括标题和正文。仅本次有效。") },
        dismissButton = { LinkText("拒绝", click = ::reject) },
        confirmButton = { LinkText("允许一次", Blue) { transfer.respond(request, true) } })
}

@Composable internal fun QuickPromptSync(store: DeviceStore, editing: Boolean) {
    val list = store.quickPrompts
    val transfer = store.quickPromptTransfer
    val space = store.workspace
    var choosing by remember { mutableStateOf(false) }
    var restoring by remember { mutableStateOf(false) }
    var exchange by remember { mutableStateOf<PromptExchange?>(null) }
    var received by remember { mutableStateOf<List<QuickPrompt>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var status by remember { mutableStateOf<String?>(null) }
    fun clearPull() { exchange = null; received = null }
    fun replace(items: List<QuickPrompt>? = null) {
        try {
            if (items != null) list.replace(items) else list.restoreBackup()
            status = if (items != null) "已拉取 ${items.size} 条快捷提示词。" else "已恢复备份，本机共 ${list.items.size} 条。"
        } catch (_: Exception) {
            error = "无法备份或保存，请检查存储空间后重试。本机提示词未替换。"
        }
    }
    fun start(action: () -> Unit) {
        status = null
        if (editing) error = "请先保存或取消正在编辑的快捷提示词。" else action()
    }
    val backup = list.backup
    Section("单次拉取", footer = status ?: "替换前会自动备份本机列表。之后各设备可以独立编辑。") {
        NavRow("从其他设备拉取", "本机共 ${list.items.size} 条", Icons.Rounded.Download) {
            start { choosing = true }
        }
        if (backup != null) {
            Separator()
            FormRow("恢复上次备份", "共 ${backup.size} 条", icon = Icons.Rounded.Restore,
                click = { start { restoring = true } })
        }
    }
    if (choosing) Sheet({ choosing = false }) {
        TopBar("选择来源设备") { LinkText("取消") { choosing = false } }
        val peers = transfer.peers
        val roster = space.roster
        if (roster == null || peers.isEmpty()) EmptyView("暂无来源设备", "请先通过「设置 → 设备与授权」将另一台设备加入同一工作空间。")
        else Form {
            Section(footer = "选择提示词最完整的设备，并在那台设备上打开 Orbit 允许本次拉取。") {
                peers.forEachIndexed { index, peer ->
                    if (index > 0) Separator()
                    FormRow(peer.name, peer.device.title, leading = { WorkspaceDeviceIcon(peer.device, peer.owner) },
                        click = {
                            choosing = false
                            exchange = PromptExchange(roster.root, space.localKey, peer.key, uuid())
                        }) { Glyph(Icons.Rounded.ChevronRight, size = 18, color = Muted) }
                }
            }
        }
    }
    exchange?.let { request ->
        val available = transfer.available(request)
        val backgrounded = store.backgrounded
        val peer = transfer.peers.find { it.key == request.peer }
        LaunchedEffect(request, available, backgrounded) {
            if (backgrounded || !available) {
                error = if (backgrounded) "已取消拉取，请保持 Orbit 在前台并重试。"
                    else "请确认两台设备都能连接同一台已授权的工作空间电脑。"
                clearPull()
                return@LaunchedEffect
            }
            try {
                val items = transfer.pull(request)
                ensureActive()
                if (exchange == request) received = items
            } catch (e: Exception) {
                ensureActive()
                if (exchange == request) {
                    error = e.reason()
                    clearPull()
                }
            }
        }
        val items = received
        if (peer != null && available && !backgrounded) {
            if (items == null) AlertDialog(onDismissRequest = ::clearPull,
                title = { Text("等待「${peer.title}」允许") },
                text = { Text("请在来源设备上打开 Orbit 并允许本次拉取。两端保持前台，最多等待 90 秒。") },
                confirmButton = { LinkText("取消拉取", click = ::clearPull) })
            else Alert("替换本机快捷提示词？",
                "将备份本机 ${list.items.size} 条，并替换为「${peer.title}」的 ${items.size} 条，保留来源顺序。",
                ::clearPull, "备份并替换", danger = true) {
                if (transfer.available(request)) replace(items) else error = "工作空间已变化，请重新拉取。"
            }
        }
    }
    if (restoring && backup != null) Alert("恢复上次备份？",
        "将本机 ${list.items.size} 条替换为备份中的 ${backup.size} 条，当前列表会成为新的备份。",
        { restoring = false }, "恢复备份", danger = true) { replace() }
    error?.let { Alert("快捷提示词", it, { error = null }) }
}
