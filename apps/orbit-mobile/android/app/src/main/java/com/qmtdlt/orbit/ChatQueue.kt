@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

enum class QueueAction { sendNow, retry, remove, edit;
    val command get() = if (this == edit) "remove" else name
}
@Serializable data class QueuedMessage(val id: String, val mode: String, val text: String = "",
    val image: String? = null, val images: List<String>? = null, val files: List<FileRef> = emptyList(),
    val failed: Boolean = false, val sendNow: Boolean = false, val settings: Map<String, String>? = null,
    val settingsFailed: Boolean = false) {
    @Serializable data class FileRef(val name: String, val id: String? = null)
    val imageIDs get() = images ?: listOfNotNull(image)
    val summary get() = if (text.isNotEmpty()) text.lines().joinToString(" ") else files.firstOrNull()?.name ?: "${imageIDs.size} 张图片"
}
class QueuedAttachments(val images: List<DraftImage>, val files: List<DraftFile>) {
    val byteCount get() = images.sumOf { it.size } + files.sumOf { it.size }
    companion object {
        suspend fun load(item: QueuedMessage, core: Connection, base: String, lease: String): QueuedAttachments {
            if (item.files.isNotEmpty() && core.hostInfo["outboxFile"] != "1" && core.refreshHost(true)["outboxFile"] != "1")
                fail("请更新电脑端 Orbit Core 后再编辑带文件的消息。")
            var total = 0
            suspend fun check(data: ByteArray, id: String?) = withContext(Dispatchers.Default) {
                total += data.size
                if (total > 20 shl 20 || data.sha256().hex() != id) fail("排队消息的附件不完整，请重试。")
            }
            val images = item.imageIDs.map { id ->
                val data = core.fetch(base + "images/" + id).data
                check(data, id)
                withContext(Dispatchers.Default) { DraftImage.queued(data) }
            }
            val files = item.files.mapIndexed { index, ref ->
                val data = core.fetch(base + "outbox/file", fields("lease" to lease, "id" to item.id, "index" to index)).data
                check(data, ref.id)
                withContext(Dispatchers.Default) { DraftFile(ref.name, data.base64()) }
            }
            return QueuedAttachments(images, files)
        }
    }
}

@Composable fun queueView(chat: Chat, compact: Boolean, attachedToComposer: Boolean = true, focus: () -> Unit) {
    val items = chat.visibleQueue
    if (items.isEmpty()) return
    val scope = rememberCoroutineScope()
    var replacement by remember { mutableStateOf<QueuedMessage?>(null) }
    fun applyQueueAction(action: QueueAction, item: QueuedMessage) {
        scope.launch { if (chat.updateQueue(action, item.id) && action == QueueAction.edit) focus() }
    }
    val limit = if (compact || LocalDensity.current.fontScale > 1.4f) 1 else if (chat.hasAttachments) 2 else 4
    ChatQueueView(chat, items, limit, attachedToComposer) { action, item ->
        if (action == QueueAction.edit && chat.hasDraft) replacement = item else applyQueueAction(action, item)
    }
    replacement?.let { item ->
        Alert("替换当前草稿？", "取回排队消息后，输入框中原有的文字和附件会被替换。", { replacement = null }, "替换草稿", true) {
            applyQueueAction(QueueAction.edit, item)
        }
    }
}
@Composable private fun ChatQueueView(chat: Chat, items: List<QueuedMessage>, limit: Int, attachedToComposer: Boolean,
                                      select: (QueueAction, QueuedMessage) -> Unit) {
    val state = rememberLazyListState(initialFirstVisibleItemIndex = (items.size - limit).coerceAtLeast(0))
    val rowHeight = 44.dp * LocalDensity.current.fontScale.coerceAtLeast(1f)
    LaunchedEffect(items.size, limit) { state.scrollToItem(items.lastIndex) }
    LaunchedEffect(chat) { if (!chat.core.outboxSendNow) runCatching { chat.core.refreshHost() } }
    val background = if (isSystemInDarkTheme()) Panel else Group
    // When directly above the composer, extend 26 dp behind its rounded top corners.
    val extraBottom = if (attachedToComposer) 26.dp else 0.dp
    LazyColumn(Modifier.testTag("chat-queue").padding(horizontal = 7.dp).fillMaxWidth().drawBehind {
        drawRoundRect(background, size = Size(size.width, size.height + extraBottom.toPx()), cornerRadius = CornerRadius(18.dp.toPx()))
    }.padding(top = 3.dp, bottom = if (attachedToComposer) 0.dp else 3.dp).height(rowHeight * minOf(limit, items.size)), state = state) {
        items(items, key = { it.id }) { item ->
            row(chat, item, rowHeight) { action -> select(action, item) }
        }
    }
}

@Composable private fun row(chat: Chat, item: QueuedMessage, rowHeight: Dp, select: (QueueAction) -> Unit) {
    val sending = item.id == chat.writer.delivering
    val enabled = !sending && !chat.action && chat.pending == null && !chat.loadingAttachment
    Row(Modifier.fillMaxWidth().testTag("queue-row-" + item.id).height(rowHeight).padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Glyph(if (item.failed) Icons.Rounded.Warning else Icons.AutoMirrored.Rounded.PlaylistAdd, size = 16, color = if (item.failed) Orange else Muted)
        Spacer(Modifier.width(6.dp))
        item.imageIDs.firstOrNull()?.let { id ->
            Box(Modifier.size(32.dp), contentAlignment = Alignment.BottomEnd) {
                ConversationImage(chat.core, chat.base + "images/" + id, local = chat.queuedPreview(item), compact = true)
                if (item.imageIDs.size > 1 && (item.text.isNotEmpty() || item.files.isNotEmpty()))
                    Text(item.imageIDs.size.toString(), Modifier.background(Color.Black.copy(.65f), RoundedCornerShape(4.dp))
                        .padding(horizontal = 3.dp), color = Color.White, fontSize = 11.sp, lineHeight = 13.sp, fontWeight = FontWeight.Bold)
            }
            Spacer(Modifier.width(5.dp))
        }
        if (item.files.isNotEmpty()) Glyph(Icons.Rounded.AttachFile, size = 15, color = Muted)
        Column(Modifier.weight(1f)) {
            if (item.settingsFailed) Text("设置未生效，请编辑重发", fontSize = 12.sp, lineHeight = 15.sp, color = Orange, maxLines = 1)
            Text(item.summary, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        when {
            sending || chat.editingQueueID == item.id -> Spinner(16)
            item.failed -> LinkText("重试", Muted, enabled, 14) { select(QueueAction.retry) }
            item.mode == "steer" || item.sendNow -> Hint("等待插队")
            chat.core.outboxSendNow && !chat.writer.serialDelivery && item.settings == null && !ChatSendMode.requiresIdle(item.text) ->
                LinkText("↳ 引导", Muted, enabled, 14) { select(QueueAction.sendNow) }
        }
        ActionIcon(Icons.Rounded.DeleteOutline, "删除排队消息", enabled, Danger.copy(.85f), 18) { select(QueueAction.remove) }
        ActionIcon(Icons.Rounded.Edit, "编辑排队消息", enabled, Muted, 18) { select(QueueAction.edit) }
    }
}
