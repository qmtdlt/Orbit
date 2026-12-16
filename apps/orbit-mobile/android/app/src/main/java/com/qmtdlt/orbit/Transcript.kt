@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.content.Intent
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.*
import java.text.DateFormat
import java.util.Date
import kotlinx.coroutines.*

class ReplyNarration {
    private val spoken = mutableMapOf<String, String>()
    val pending = mutableStateListOf<Message>()
    fun observe(rows: List<Message>, baseline: Boolean = false) {
        for (row in rows.filter { it.canReadAloud }) {
            val previous = spoken[row.id].orEmpty()
            if (row.text == previous || !row.text.startsWith(previous)) continue
            val index = pending.indexOfFirst { it.id == row.id }
            if (index >= 0) {
                if (!pending[index].text.startsWith(row.text)) pending[index] = row
            } else if (baseline) spoken[row.id] = row.text else pending.add(row)
        }
    }
    fun pop(): Message? {
        if (pending.isEmpty()) return null
        val reply = pending.removeAt(0)
        val prefix = spoken.put(reply.id, reply.text).orEmpty()
        return reply.copy(text = reply.text.drop(prefix.length))
    }
}

class TranscriptPages(count: Int) {
    val historyCount = maxOf(0, count / 6 - 1)
    val tail = historyCount * 6 until count
    fun history(page: Int) = page * 6 until (page + 1) * 6
}

private data class TranscriptScrollMetrics(val awayFromBottom: Boolean, val needsAlignment: Boolean)

// Both iOS scroll APIs report the same two decisions. Compose can derive them
// from the measured tail item without reading or composing the history pages.
private fun reduce(info: LazyListLayoutInfo, followDistance: Int, tolerance: Int): TranscriptScrollMetrics {
    val tail = info.visibleItemsInfo.lastOrNull() ?: return TranscriptScrollMetrics(false, false)
    if (tail.index + 1 < info.totalItemsCount) return TranscriptScrollMetrics(true, true)
    val remaining = tail.offset + tail.size + info.afterContentPadding - info.viewportEndOffset
    return TranscriptScrollMetrics(remaining >= followDistance, remaining > tolerance)
}

private suspend fun jumpToEnd(state: LazyListState) {
    val count = state.layoutInfo.totalItemsCount
    if (count > 0) state.scrollToItem(count - 1, 1_000_000)
}

@Composable private fun LatestMessageButton(action: () -> Unit) {
    Box(Modifier.padding(16.dp)) {
        Box(Modifier.size(44.dp).shadow(6.dp, CircleShape, ambientColor = Color.Black.copy(.14f), spotColor = Color.Black.copy(.14f))
            .clip(CircleShape).background(Panel).border(.75.dp, Ink.copy(.14f), CircleShape)
            .clickable(onClick = action), contentAlignment = Alignment.Center) {
            Glyph(Icons.Rounded.ArrowDownward, "回到最新消息", 22, Ink)
        }
    }
}

@Composable private fun BoxScope.FollowChatEdge(state: LazyListState, showingTools: Boolean, dismissKeyboard: () -> Unit,
                                               resumeLive: (() -> Unit)?) {
    val scope = rememberCoroutineScope()
    val dragged by state.interactionSource.collectIsDraggedAsState()
    var following by remember { mutableStateOf(true) }
    var userScrolling by remember { mutableStateOf(false) }
    val distance = with(LocalDensity.current) { 80.dp.roundToPx() }
    val tolerance = with(LocalDensity.current) { 12.dp.roundToPx() }
    val metrics by remember(state, distance, tolerance) {
        derivedStateOf { reduce(state.layoutInfo, distance, tolerance) }
    }
    LaunchedEffect(dragged, state.isScrollInProgress) {
        if (dragged) {
            userScrolling = true
            dismissKeyboard()
        }
        if (!state.isScrollInProgress && userScrolling) {
            userScrolling = false
            following = !metrics.awayFromBottom
        }
    }
    val pin = following && !userScrolling && !dragged && !showingTools
    // A layout change (keyboard, image decode, stream) must never opt out of following.
    val align = pin && !state.isScrollInProgress && metrics.needsAlignment
    LaunchedEffect(align) {
        if (!align) return@LaunchedEffect
        withFrameNanos { }
        if (!state.isScrollInProgress && metrics.needsAlignment) jumpToEnd(state)
    }
    // A long command can put new output offscreen without a drag.
    FollowChatOverlay((!following || resumeLive != null) && !userScrolling && metrics.awayFromBottom) {
        resumeLive?.invoke()
        following = true
        scope.launch { jumpToEnd(state) }
    }
}

// Shared equivalent of the legacy bottom preference and jump overlay.
@Composable private fun BoxScope.FollowChatOverlay(away: Boolean, jump: () -> Unit) {
    if (away) Box(Modifier.align(Alignment.BottomCenter)) { LatestMessageButton(jump) }
}

@Composable fun Transcript(chat: Chat, reader: ReplyReader, dictating: Boolean, active: Boolean,
                           preview: (ProjectHTML) -> Unit, dismissKeyboard: () -> Unit) {
    val autoRead = chat.core.store.autoRead
    var narration by remember { mutableStateOf(ReplyNarration()) }
    val messages = chat.messages
    val progress = chat.progress
    val codex = progress as? CodexProgress
    val summary = codex?.details ?: (progress as? ChatProgress)
    val groups = codex?.groupedSteps(messages).orEmpty()
    val turn = chat.live?.let { it.turn ?: it.promptMessageId }
    // The result starts folded even when the user was inspecting the same turn's live steps.
    var expanded by remember(chat, turn, summary?.live, summary?.hasDetails) { mutableStateOf(false) }
    var selected by remember(chat, turn, codex != null) { mutableStateOf<String?>(null) }
    val expandedStep = selected?.takeIf { id -> codex?.steps?.any { it.id == id } == true }
    val renderSteps: @Composable (List<Live.Activity>) -> Unit = { steps ->
        CodexSteps(steps, active, expandedStep) { selected = it }
    }
    val pages = TranscriptPages(messages.size)
    val state = rememberLazyListState(initialFirstVisibleItemIndex = pages.historyCount, initialFirstVisibleItemScrollOffset = 1_000_000)
    fun resetSpeech() {
        reader.stop()
        narration = ReplyNarration().apply { observe(chat.messages, true) }
    }
    LaunchedEffect(active, autoRead, chat) {
        resetSpeech()
        if (active && autoRead) chat.replyUpdates.collect { (baseline, rows) -> narration.observe(rows, baseline) }
    }
    LaunchedEffect(reader.active, dictating, narration.pending.firstOrNull(), active, autoRead, reader.error) {
        if (!active || !autoRead || reader.active != null || reader.error != null || dictating) return@LaunchedEffect
        val first = narration.pending.firstOrNull() ?: return@LaunchedEffect
        if (first.text.lastOrNull() !in "。！？.!?，,；;：:".toList()) delay(350)
        if (reader.active == null) narration.pop()?.let { reader.toggle(it.id, it.text, chat.core) }
    }
    Box(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize().testTag("chat-transcript").clickable(onClick = dismissKeyboard), state, contentPadding = PaddingValues(
            start = 21.dp, end = 21.dp, top = 12.dp, bottom = 35.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
            items(pages.historyCount, key = { "page-$it" }) { page ->
                rows(messages, pages.history(page), chat, reader, dictating, preview, groups, renderSteps)
            }
            item("tail") {
                Column(verticalArrangement = Arrangement.spacedBy(22.dp)) {
                    if (!pages.tail.isEmpty()) rows(messages, pages.tail, chat, reader, dictating, preview, groups, renderSteps)
                    key(turn) {
                        groups[null]?.let { renderSteps(it) }
                        if (summary != null) ChatProgressView(summary, expanded, active, chat.agent) { expanded = it }
                        codex?.phase?.let { CodexPhase(it, active) }
                    }
                }
            }
        }
        val showingTools = expanded || expandedStep != null
        val resumeLive: (() -> Unit)? = if (codex != null && showingTools) {
            {
                selected = null
                expanded = false
            }
        } else null
        FollowChatEdge(state, showingTools, dismissKeyboard, resumeLive)
    }
    reader.error?.let { Alert("无法朗读", it, { reader.error = null }) }
}

@Composable private fun messageImages(chat: Chat, message: Message) {
    message.images.forEachIndexed { index, image ->
        val local = chat.pending?.takeIf { message.id == "sending/" + it.requestId }?.images?.getOrNull(index)?.data
        ConversationImage(chat.core, chat.base + "images/" + image, local = local, user = message.role == "user")
    }
}
@Composable private fun rows(messages: List<Message>, range: IntRange, chat: Chat, reader: ReplyReader,
                             dictating: Boolean, preview: (ProjectHTML) -> Unit,
                             groups: Map<String?, List<Live.Activity>>,
                             renderSteps: @Composable (List<Live.Activity>) -> Unit) {
    val clipboard = chat.core.store.clipboard
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        for (i in range) {
            val message = messages[i]
            key(message.id) {
                if (message.role == "assistant") groups[message.id]?.let { renderSteps(it) }
                if (message.role == "user") {
                    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.TopEnd) {
                        Column(Modifier.fillMaxWidth(.88f), verticalArrangement = Arrangement.spacedBy(6.dp),
                            horizontalAlignment = Alignment.End) {
                            messageImages(chat, message)
                            message.files.forEach { name ->
                                Row(Modifier.background(Rail, RoundedCornerShape(14.dp)).padding(horizontal = 12.dp, vertical = 8.dp)) {
                                    Glyph(Icons.Rounded.AttachFile, size = 17)
                                    Text(name, fontSize = 15.sp)
                                }
                            }
                            if (message.text.isNotEmpty()) Box {
                                var menu by remember { mutableStateOf(false) }
                                Text(message.text, Modifier.clip(RoundedCornerShape(22.dp)).background(Orange.copy(.18f))
                                    .combinedClickable(onLongClick = { menu = true }, onClick = {})
                                    .padding(horizontal = 15.dp, vertical = 10.dp), fontSize = 17.sp, lineHeight = 23.sp)
                                DropdownMenu(menu, { menu = false }) {
                                    DropdownMenuItem({ Text("复制") }, { clipboard.copyText(message.text); menu = false })
                                }
                            }
                        }
                    }
                } else Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    messageImages(chat, message)
                    if (message.text.isNotEmpty()) AnswerText(message, chat, preview)
                    if (message.canReadAloud) ReplyActions(message, chat.finishedAt[message.id], reader, chat.core, dictating)
                }
            }
        }
    }
}
@Composable private fun ReplyActions(message: Message, finished: Long?, reader: ReplyReader, core: Connection, dictating: Boolean) {
    val clipboard = core.store.clipboard
    val context = LocalContext.current
    var copied by remember { mutableStateOf(false) }
    val reading = reader.active == message.id
    LaunchedEffect(copied) { if (copied) { delay(2000); copied = false } }
    Row(verticalAlignment = Alignment.CenterVertically) {
        ActionIcon(if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy, "复制回复", color = Muted, size = 17) {
            clipboard.copyText(message.text); copied = true
        }
        ActionIcon(if (reading) Icons.Rounded.Stop else Icons.AutoMirrored.Rounded.VolumeUp, if (reading) "停止朗读" else "朗读回复", !dictating, Muted, 18) {
            reader.toggle(message.id, message.text, core)
        }
        ActionIcon(Icons.Rounded.IosShare, "分享回复", color = Muted, size = 18) {
            context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, message.text), "分享回复"))
        }
        if (finished != null) Text(DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(finished)),
            Modifier.padding(start = 4.dp), fontSize = 12.sp, color = Muted)
    }
}
