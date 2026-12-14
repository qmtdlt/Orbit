@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.outlined.Bolt
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Policy
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import kotlinx.coroutines.*

private enum class OptionsOrigin { toolbar, model, speed, approval }

@Composable fun ChatView(home: HomeState, link: ConversationLink, chat: Chat, covered: Boolean, sidebar: (() -> Unit)?) {
    val store = home.store
    val core = chat.core
    val active = !store.backgrounded
    val focusManager = LocalFocusManager.current
    val requester = remember { FocusRequester() }
    val scope = rememberCoroutineScope()
    fun focus() { scope.launch { withFrameNanos { }; runCatching { requester.requestFocus() } } }
    var recovery by remember(chat) { mutableStateOf<Map<String, String>?>(null) }
    val creationFields = recovery ?: link.creationFields
    var confirmRecovery by remember { mutableStateOf(false) }
    var attempt by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf<String?>(null) }
    var preview by remember { mutableStateOf<ProjectHTML?>(null) }
    var more by remember { mutableStateOf(false) }
    var transcriptGeneration by remember { mutableIntStateOf(0) }
    var options by remember { mutableStateOf<OptionsOrigin?>(null) }
    var attachmentsOpen by remember { mutableStateOf(false) }
    var plugins by remember { mutableStateOf(false) }
    val reader = remember(chat) { ReplyReader(store) }
    val dictation = remember(chat) { ChatDictation(store) }
    val dictating = dictation.phase != ChatDictation.Phase.idle
    DisposableEffect(chat) { onDispose { dictation.cancel(); reader.dispose() } }
    LaunchedEffect(covered, active) {
        if (covered) { focusManager.clearFocus(); attachmentsOpen = false; options = null; dictation.cancel() }
        if (!active) { reader.stop(); dictation.interrupt() }
    }
    val microphone = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted && store.current === chat && !store.backgrounded) dictation.begin(reader::stop) { chat.notice = it }
        else if (!granted) chat.notice = "请在系统设置中允许 Orbit 使用麦克风。"
    }
    fun finishDictation(send: Boolean = false, onDevice: Boolean = false) {
        val original = chat.draft
        val lease = chat.writer.lease
        val mode = store.sendMode
        dictation.finish(core, onDevice) { text ->
            if (store.current === chat) {
                val unchanged = original == chat.draft && lease == chat.writer.lease
                if (chat.draft.lastOrNull()?.isWhitespace() == false) chat.draft += "\n"
                chat.draft += text
                if (send && (!unchanged || store.backgrounded || !chat.send(mode)) && chat.notice == null)
                    chat.notice = "文字已放入草稿，请确认后发送。"
            }
        }
    }
    LaunchedEffect(chat, active) {
        if (!active) return@LaunchedEffect
        if (creationFields == null) store.history.open(core.record.originKey, link.project.id, link.conversation.id)
        if (!core.modern) runCatching { core.refreshHost() }
    }
    LaunchedEffect(chat, active, attempt, creationFields) {
        if (!active || creationFields == null || error != null) return@LaunchedEffect
        try {
            val row = chat.createSession(link.project.id, creationFields)
            val connected = Chat(core, row.id, creationFields)
            if (recovery != null) chat.copyDraft(connected) else connected.draft = chat.draft
            ensureActive()
            home.created(chat, row, connected)
            if (recovery != null && chat.base != connected.base) chat.finishDraftTransfer()
        } catch (e: Exception) { error = e.reason() }
    }
    LaunchedEffect(chat, active, creationFields == null, core.refreshGeneration) {
        if (active && creationFields == null) chat.follow()
    }
    val lease = chat.writer.lease
    LaunchedEffect(chat, lease, chat.openingWriter, active, core.modern, core.refreshGeneration, chat.settingsGeneration) {
        if (active && !chat.openingWriter && core.modern && lease != null) chat.stream(lease)
    }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().height(58.dp).padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (sidebar != null) ActionIcon(Icons.AutoMirrored.Rounded.ViewSidebar, "切换侧边栏", click = sidebar)
            ActionIcon(Icons.Rounded.Close, "关闭对话", circle = true) { home.path = null; home.clearConversation() }
            Column(Modifier.weight(1f).padding(horizontal = 9.dp), horizontalAlignment = if (sidebar == null) Alignment.Start else Alignment.CenterHorizontally) {
                Text(link.title, fontWeight = FontWeight.SemiBold, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${core.name} · ${link.project.name}", color = Muted, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (chat.canOpenSettings || chat.history.isNotEmpty()) Box {
                ActionIcon(Icons.Rounded.MoreHoriz, "更多操作", circle = true) { more = true }
                DropdownMenu(more, { more = false }) {
                    if (chat.canOpenSettings) DropdownMenuItem({ Text("会话设置") }, { more = false; chat.openControls { options = OptionsOrigin.toolbar } })
                    DropdownMenuItem({ Text("重新显示消息") }, { more = false; focusManager.clearFocus(); transcriptGeneration++ })
                }
            }
        }
        val column = Modifier.widthIn(max = 782.dp).fillMaxWidth()
        Box(column.weight(1f)) {
            key(chat, transcriptGeneration) {
                Transcript(chat, reader, dictating, active && !covered, { preview = it }) { focusManager.clearFocus() }
            }
            val hasComposer = chat.writer.state in listOf("opening", "ready", "busy", "available", "occupied") ||
                (chat.writer.state == "loading" && (link.routeID != null || creationFields != null) && !chat.sessionUnavailable)
            if (hasComposer && !attachmentsOpen && !dictating && chat.editingQueueID == null) QuickPromptWheel(store.quickPrompts) { prompt ->
                if (chat.draft.isNotEmpty() && !chat.draft.endsWith('\n')) chat.draft += "\n"
                chat.draft += prompt.text
                focus()
            }
        }
        Column(column.padding(horizontal = 11.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (dictating) {
                ChatDictationBar(dictation, chat.canSubmit, { finishDictation() }, { finishDictation(send = true) }, { finishDictation(onDevice = true) })
            } else {
                val note = chat.streamError ?: chat.syncError ?: if (chat.writer.state == "occupied") "其他设备正在使用此对话，暂时无法发送" else chat.notice
                if (note != null) Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { Hint(note) }
                    if (chat.syncDisconnected || chat.streamDisconnected) LinkText("立即重连", Accent, size = 13) { core.reconnect() }
                }
                chat.permissions.firstOrNull()?.let { InlinePermissionCard(chat, it) }
                when {
                    chat.sessionUnavailable && chat.writer.state == "loading" -> when {
                        error != null -> {
                            LinkText(error.orEmpty() + " · 重试新建", Accent) { attempt++; error = null }
                            LinkText("返回原会话") { recovery = null; error = null }
                        }
                        recovery != null -> Loading("正在创建会话")
                        else -> Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                            LinkText("重新同步") { core.reconnect() }
                            LinkText("新建会话", enabled = !chat.action && !chat.loadingAttachment && core.hostInfo["mode"] == "prompt") { confirmRecovery = true }
                        }
                    }
                    chat.writer.state == "loading" && link.routeID == null && creationFields == null -> {
                        if (chat.syncError == null) Loading("正在同步会话")
                    }
                    chat.writer.state == "readOnly" -> Row { Glyph(Icons.Rounded.Visibility, size = 16); Hint("只读 · 请在管理端的「设备与授权」检查权限") }
                    chat.writer.state in listOf("loading", "opening", "ready", "busy", "available", "occupied") -> {
                        if (error != null) Row {
                            LinkText(error.orEmpty() + " · 重试", Accent) { attempt++; error = null }
                            if (recovery != null) LinkText("返回原会话") { recovery = null; error = null }
                        } else if (creationFields != null || chat.writer.state == "loading") Hint(if (creationFields != null) "正在创建会话" else "正在同步会话")
                        Composer(chat, requester, creationFields != null, attachmentsOpen, { attachmentsOpen = it },
                            { plugins = true }, { options = it }, ::focus, queue = {
                                val compact = WindowInsets.ime.getBottom(LocalDensity.current) > 0 || LocalConfiguration.current.screenHeightDp < 480
                                val showsPendingRow = chat.pending != null && !chat.sending
                                queueView(chat, compact, !showsPendingRow, ::focus)
                                chat.pending?.takeUnless { chat.sending }?.let { pending ->
                                    Row(verticalAlignment = Alignment.CenterVertically) {
                                        Text(pending.text.ifEmpty { pending.files.firstOrNull()?.name ?: "图片" }, Modifier.weight(1f),
                                            fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                        LinkText("重试同一条", Accent, !chat.action && chat.writer.allowsSubmission(core.chatDelivery), 14) { chat.retry(pending.requestId) }
                                        if (chat.rejected) LinkText("移除", Danger, !chat.action, 14) { chat.discardRejected(pending.requestId) }
                                    }
                                }
                            }) {
                            focusManager.clearFocus()
                            attachmentsOpen = false
                            chat.notice = null
                            microphone.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    }
                    else -> Loading("正在连接会话")
                }
            }
        }
    }
    if (confirmRecovery) Alert("在当前项目新建会话？", "会带上本机草稿或尚未确认的首条消息，不会自动发送。请先确认原任务是否已在电脑执行。",
        { confirmRecovery = false }, "新建会话") { recovery = core.newSessionFields(agent = link.project.agent); error = null; attempt++ }
    chat.recoveredEdit?.let { item ->
        AlertDialog(onDismissRequest = { chat.recoveredEdit = null },
            title = { Text("已找回排队消息", fontSize = 19.sp, fontWeight = FontWeight.SemiBold) },
            text = { Text("上次编辑中断，这条消息已移出队列。") },
            dismissButton = { LinkText("放弃这条消息", Danger, click = chat::discardEdit) },
            confirmButton = {
                LinkText(if (chat.hasDraft) "替换草稿" else "放入输入框", Accent) { chat.restore(item); focus() }
            })
    }
    preview?.let { file -> FullScreen({ preview = null }) { HTMLPreview(core, link.project.id, file) { preview = null } } }
    if (plugins) Sheet({ plugins = false }) { ChatPluginsSheet(chat, { plugins = false }, ::focus) }
    CommandPanels(chat, link.project.id, active && !covered)
    options?.let { origin -> optionsPopover(chat, origin, sidebar != null) { options = null } }
}
@Composable fun Loading(title: String) {
    Row(Modifier.heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Spinner(16); Hint(title)
    }
}

@Composable private fun Composer(chat: Chat, requester: FocusRequester, creating: Boolean, show: Boolean, present: (Boolean) -> Unit,
                                 plugins: () -> Unit, options: (OptionsOrigin) -> Unit, focus: () -> Unit,
                                 queue: @Composable () -> Unit = {}, record: () -> Unit) {
    val core = chat.core
    val focusManager = LocalFocusManager.current
    val mode = core.store.sendMode
    val controls = chat.composerOptions
    val model = controls.find { it.id == "model" }?.currentName
    val effort = controls.find { it.id == "reasoning_effort" }?.currentName
    val speed = controls.find { it.id == "fast-mode" }
    val busy = chat.editingQueueID != null
    val stop = chat.stoppableTurn?.takeIf { !chat.hasDraft && !chat.action && !chat.loadingAttachment }
    val enabled = !busy && (chat.canSend || stop != null)
    val hint = chat.commands.hint ?: when {
        chat.pending != null || !chat.hasDraft || !core.chatDelivery -> null
        chat.needsNewTurn -> if (core.hostInfo["queuedSettings"] == "1") "排队发送" else "等待空闲"
        chat.live?.running != true -> null
        chat.queueOnly || mode == ChatSendMode.queued -> "排队发送"
        else -> "补充当前任务"
    }
    var composing by remember(chat) { mutableStateOf(false) }
    var selection by remember(chat) { mutableStateOf(TextFieldValue(chat.draft, TextRange(chat.draft.length))) }
    val editor = if (chat.draft == selection.text) selection else TextFieldValue(chat.draft, TextRange(chat.draft.length))
    SideEffect { if (selection.text != chat.draft) selection = TextFieldValue(chat.draft, TextRange(chat.draft.length)) }
    var alternate by remember { mutableStateOf(false) }
    val compact = LocalConfiguration.current.screenHeightDp < 480 || (composing && chat.visibleQueue.isNotEmpty())
    fun send(requested: ChatSendMode) {
        if (chat.send(requested)) focusManager.clearFocus()
    }
    val openClipboard = ChatClipboard(chat, editor, composing && !show && !creating, { value ->
        selection = value
        chat.draft = value.text
    }, focus)
    queue()
    CommandBadges(chat)
    if (composing && !show && !creating && !busy) SlashMenu(chat, focus)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(Paper)
        .border(.8.dp, Ink.copy(.19f), RoundedCornerShape(22.dp)).padding(vertical = 2.dp)) {
        val agyPlan = chat.sessionID.startsWith("agy-") && "plan" in chat.commands.available &&
            chat.live?.options?.any { it.id == "mode" && it.currentValue == "plan" } == true
        if (chat.live?.planMode == true || agyPlan) Row(Modifier.padding(start = 8.dp, top = 2.dp).clip(CircleShape)
            .background(Accent.copy(.12f)).clickable(if (agyPlan) chat.canSelectSettings else chat.canChangePlan) {
                if (agyPlan) options(OptionsOrigin.approval) else togglePlan(chat)
            }
            .heightIn(min = 34.dp).padding(horizontal = 11.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Glyph(Icons.AutoMirrored.Rounded.FormatListBulleted, size = 15, color = Accent)
            Text("方案模式", fontSize = 13.sp, fontWeight = FontWeight.Medium, color = Accent)
            if (agyPlan) Glyph(Icons.Rounded.ExpandMore, "选择会话模式", size = 14, color = Muted)
            else Glyph(Icons.Rounded.Close, "关闭方案模式", size = 14, color = Muted)
        }
        if (chat.loadingAttachment) Loading("正在读取附件")
        else if (chat.hasAttachments) DraftAttachmentsView(chat, compact)
        val accent = Accent
        BasicTextField(editor, { next ->
            val previous = chat.draft
            selection = next
            chat.draft = next.text
            chat.acceptSuggestionOnSpace(previous, next.text)
        }, Modifier.fillMaxWidth().heightIn(min = 44.dp).testTag("compose").semantics { contentDescription = "消息" }.padding(horizontal = 14.dp, vertical = 8.dp).focusRequester(requester).onFocusChanged { composing = it.isFocused }
            .onPreviewKeyEvent {
                if (it.type == KeyEventType.KeyDown && it.key == Key.Enter && (it.isCtrlPressed || it.isMetaPressed)) {
                    send(mode); true
                } else false
            }, enabled = !busy, maxLines = if (compact) 3 else 6, cursorBrush = SolidColor(accent),
            textStyle = TextStyle(color = Ink, fontSize = 17.sp, lineHeight = 22.sp), decorationBox = { input ->
                Box {
                    if (chat.draft.isEmpty()) {
                        val suggestion = chat.suggestionText
                        Text(if (suggestion == null) "在 ${core.name} 上工作" else "$suggestion  按空格接受",
                            fontSize = 17.sp, color = Muted.copy(if (suggestion == null) .64f else 1f), maxLines = 6)
                    }
                    input()
                }
            })
        Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
            if (core.chatDelivery && !creating) Box {
                ActionIcon(Icons.Rounded.Add, "添加附件", !busy && !chat.loadingAttachment, size = 26, modifier = Modifier.testTag("添加图片")) { present(!show) }
                attachments(chat, show, { present(false) }, focus, plugins, openClipboard)
            }
            Row(Modifier.weight(1f).height(44.dp).clickable(!busy && chat.canOpenSettings) { chat.openControls { options(OptionsOrigin.model) } }
                .padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (model != null) Text(model, Modifier.weight(1f, false), maxLines = 1, fontWeight = FontWeight.Medium, fontSize = 15.sp,
                    overflow = TextOverflow.Ellipsis)
                if (effort != null) Text(effort, color = Muted, fontSize = 15.sp, maxLines = 1)
                if (model == null && effort == null && chat.canOpenSettings && core.modern) Text("会话设置", color = Muted, fontSize = 15.sp, maxLines = 1)
            }
            if (hint != null) Text(hint, color = Muted, fontSize = 12.sp, maxLines = 1)
            ActionIcon(Icons.Outlined.Mic, "开始录音", !busy && !chat.loadingAttachment && !creating, click = record)
            if (speed != null) ActionIcon(if (speed.currentValue == "on") Icons.Rounded.Bolt else Icons.Outlined.Bolt, "调整速度", !busy, size = 23) {
                options(OptionsOrigin.speed)
            }
            if (chat.canOpenSettings) ActionIcon(Icons.Outlined.Policy, "操作批准设置", !busy,
                color = if (isSystemInDarkTheme()) Color(0xffff9e6b) else Accent) {
                focusManager.clearFocus()
                chat.openControls { options(OptionsOrigin.approval) }
            }
            Box(Modifier.size(44.dp).clip(CircleShape).combinedClickable(enabled = enabled, onClick = {
                if (stop != null) { focusManager.clearFocus(); core.scope.launch { chat.perform("stop", fields("turn" to stop)) } }
                else send(mode)
            }, onLongClick = if (core.chatDelivery && !chat.queueOnly && chat.canSend) ({ alternate = true }) else null),
                contentAlignment = Alignment.Center) {
                Box(Modifier.size(28.dp).background(if (enabled) Accent else Rail, CircleShape), contentAlignment = Alignment.Center) {
                    if (chat.sending || chat.restoringSettings || chat.openingWriter) Spinner(17)
                    else Glyph(if (stop == null) Icons.Rounded.ArrowUpward else Icons.Rounded.Stop, if (stop == null) "发送" else "停止回复",
                        20, if (enabled) Paper else Muted)
                }
                DropdownMenu(alternate, { alternate = false }) {
                    DropdownMenuItem({ Text(mode.alternate.title) }, { alternate = false; send(mode.alternate) })
                }
            }
        }
    }
}

@Composable private fun optionsPopover(chat: Chat, origin: OptionsOrigin, tablet: Boolean, close: () -> Unit) {
    val approval = origin == OptionsOrigin.approval
    val content: @Composable () -> Unit = {
        Column(Modifier.fillMaxWidth().background(Group)) {
            TopBar(if (approval) "操作批准" else "会话设置") { LinkText("完成", Accent, click = close) }
            Form {
                val controls = chat.composerOptions
                val visible = controls.filter { (it.id == "mode") == approval }
                if (!approval && visible.isEmpty()) Hint("电脑尚未提供可切换的模型设置。")
                visible.forEach { option ->
                    Section(option.label) {
                        option.options.forEachIndexed { index, choice ->
                            if (index > 0) Separator()
                            val detail = if (!approval) choice.description else when (choice.value) {
                                "read-only" -> "修改文件或联网前询问"
                                "workspace-write" -> "写入工作区外的文件或联网前询问"
                                "agent" -> "由 Codex 审查，可能有风险时询问"
                                "agent-full-access" -> "可访问电脑上的文件和网络，风险较高"
                                else -> choice.description
                            }
                            FormRow(option.display(choice), detail, if (choice.value == "agent-full-access") Orange else Ink,
                                click = if (chat.canSelectSettings) ({ chat.core.scope.launch { chat.selectSetting(option.id, choice.value) } }) else null) {
                                if (option.currentValue == choice.value) Glyph(Icons.Rounded.Check, color = Accent)
                            }
                        }
                    }
                }
                if (approval) {
                    if (visible.isNotEmpty()) Text("此选择会用于这台电脑上同一助手的所有项目，包括新建和重新打开的对话。",
                        Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
                    else Text(if (chat.sessionID.startsWith("agy-")) "当前对话遵循 Antigravity 在电脑上的权限规则。" else "电脑尚未提供可切换的批准模式。",
                        Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
                }
                chat.settingsHint?.takeIf { it.isNotBlank() }?.let {
                    Text(it, Modifier.padding(horizontal = 14.dp), color = Muted, fontSize = 13.sp, lineHeight = 18.sp)
                }
                chat.notice?.takeIf { it.isNotBlank() }?.let {
                    Section { Text(it, Modifier.padding(horizontal = 16.dp, vertical = 12.dp), color = Danger, fontSize = 14.sp, lineHeight = 19.sp) }
                }
            }
        }
    }
    if (tablet) Popup(Alignment.Center, onDismissRequest = close, properties = PopupProperties(focusable = true)) {
        Surface(Modifier.width(360.dp).heightIn(max = 550.dp), shape = RoundedCornerShape(24.dp), shadowElevation = 12.dp) { content() }
    } else Sheet(close) { content() }
}
