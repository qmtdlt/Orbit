package com.qmtdlt.orbit

import androidx.compose.runtime.*
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import kotlinx.coroutines.*

private fun Connection.clipLimit(name: String, local: Int) =
    hostInfo[name]?.toIntOrNull()?.takeIf { it in 1..local } ?: local

private fun Chat.clipIssue(offer: ClipOffer, editor: TextFieldValue, bytes: Long = offer.size): String? {
    if (offer.kind == "text") {
        val max = core.clipLimit("chatTextBytes", 32 shl 10)
        val rest = editor.text.removeRange(editor.selection.min, editor.selection.max)
        return if (bytes + rest.encodeToByteArray().size > max) "插入后文字超过 ${clipSize(max.toLong())}。" else null
    }
    val count = core.clipLimit("chatAttachmentCount", if (core.multiImage) 9 else 1)
    val total = core.clipLimit("chatAttachmentBytes", 20 shl 20)
    val image = core.clipLimit("chatImageBytes", 8 shl 20)
    return when {
        !core.chatDelivery -> "这台电脑不支持发送附件。"
        offer.kind == "file" && !core.chatFiles -> "这台电脑不支持文件附件。"
        images.size + files.size >= count -> "每条消息最多 $count 个附件。"
        offer.kind == "image" && bytes > image -> "图片不能超过 ${clipSize(image.toLong())}。"
        bytes + images.sumOf { it.size } + files.sumOf { it.size } > total -> "附件合计不能超过 ${clipSize(total.toLong())}。"
        else -> null
    }
}

internal class ClipboardActions(val ghost: String?, val insert: () -> Unit, val open: () -> Unit)

@Composable internal fun ChatClipboard(chat: Chat, editor: TextFieldValue, focused: Boolean,
    update: (TextFieldValue) -> Unit, focus: () -> Unit): ClipboardActions {
    val store = chat.core.store
    val board = store.clipboard
    var panel by remember(chat) { mutableStateOf(false) }
    var dismissed by remember(chat) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val offer = board.remote
    val show = focused && !panel && !store.backgrounded && !chat.action && chat.pending == null &&
        !chat.loadingAttachment && chat.editingQueueID == null && !board.loading && offer != null && offer.id != dismissed
    val issue = offer?.let { it.unavailable(board) ?: chat.clipIssue(it, editor) }
    val preview = clipPreview(board, offer, show && issue == null)
    val current by rememberUpdatedState(editor)
    fun insert() {
        if (issue != null || offer == null || board.loading || chat.loadingAttachment || chat.action) return
        panel = false
        chat.notice = null
        chat.loadingAttachment = true
        scope.launch {
            try {
                val file = board.download(offer)
                try {
                    val result = withContext(Dispatchers.IO) {
                        val data = file.readBytes()
                        when (offer.kind) {
                            "text" -> decodeClipText(data)
                            "image" -> if (clipImageInfo(data) in listOf("image/png", "image/gif", "image/jpeg"))
                                DraftImage.queued(data) else DraftImage.fromBytes(data)
                            else -> DraftFile(offer.filename, data.base64())
                        }
                    }
                    if (store.current !== chat || chat.action || store.backgrounded || chat.pending != null ||
                        !board.available(offer)) fail("对话或剪贴板已变化，请重新添加。")
                    if (offer.kind == "text" && (chat.draft != editor.text || current.selection != editor.selection))
                        fail("输入内容或光标位置已变化，请重新插入。")
                    chat.clipIssue(offer, current, (result as? DraftImage)?.size?.toLong() ?: offer.size)?.let { fail(it) }
                    when (result) {
                        is String -> {
                            val range = editor.selection
                            val next = editor.text.replaceRange(range.min, range.max, result)
                            update(TextFieldValue(next, TextRange(range.min + result.length)))
                        }
                        is DraftImage -> chat.images = chat.images + result
                        is DraftFile -> chat.files = chat.files + result
                    }
                    dismissed = offer.id
                    focus()
                } finally { file.delete() }
            } catch (e: Exception) {
                ensureActive()
                chat.notice = (e as? OrbitFailure)?.message ?: "无法添加共享内容，请重试。"
            } finally { chat.loadingAttachment = false }
        }
    }

    val ghost = if (show && issue == null && offer != null && offer.kind == "text" && editor.text.isEmpty() &&
        chat.suggestionText == null && !chat.hasAttachments) preview.item?.text?.takeIf { it.isNotBlank() }
        ?.let { if (it.encodeToByteArray().size < offer.size) "$it…" else it } else null
    if (show && offer != null) {
        ClipLabel(offer, board.title(offer.source), preview, issue, compact = true, ghost = ghost != null,
            click = if (issue == null) ::insert else null, dismiss = { dismissed = offer.id },
            open = if (issue != null && offer.unavailable(board) == null) ({ panel = true }) else null)
    }
    if (panel) Sheet({ panel = false }) { ClipboardView(store, { panel = false }, issue, ::insert) }
    return ClipboardActions(ghost, ::insert) { panel = true }
}
