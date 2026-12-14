package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties

@Composable internal fun SlashMenu(chat: Chat, focus: () -> Unit) {
    val choices = SlashInput.matching(chat.draft, chat.commands.available)
    var dismissed by remember(chat, chat.draft) { mutableStateOf(false) }
    if (choices.isEmpty() || dismissed) return
    val density = LocalDensity.current
    val position = remember(density) { ComposerBounds(with(density) { 8.dp.roundToPx() }) }
    val config = LocalConfiguration.current
    val height = minOf((config.screenHeightDp * .32f).dp, 290.dp)
    // A non-focusable popup leaves the keyboard and cursor in the main field.
    Box(Modifier.fillMaxWidth()) {
        Popup(position, { dismissed = true }, PopupProperties(focusable = false)) {
            Surface(Modifier.width(minOf(340.dp, config.screenWidthDp.dp - 24.dp)).heightIn(max = height)
                .testTag("slash-menu"), shape = RoundedCornerShape(18.dp), color = Panel, shadowElevation = 10.dp,
                border = BorderStroke(.6.dp, Rail)) {
                Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 5.dp)) {
                    choices.forEach { name ->
                        Row(Modifier.fillMaxWidth().clickable {
                            chat.draft = "/$name "
                            focus()
                        }.heightIn(min = 46.dp).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Text("/$name", Modifier.width(96.dp), color = Accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                            Text(SlashInput.titles.getValue(name), Modifier.weight(1f), color = Ink, fontSize = 15.sp)
                            Glyph(Icons.Rounded.NorthWest, size = 15, color = Muted)
                        }
                    }
                }
            }
        }
    }
}

private val Live.Goal.label get() = when (status) {
    "active" -> "目标进行中"
    "paused" -> "目标已暂停"
    "blocked" -> "目标受阻"
    "limited" -> "目标受限"
    "complete", "completed" -> "目标已完成"
    else -> "当前目标"
}

@Composable internal fun CommandBadges(chat: Chat) {
    if (chat.writer.lease == null) return
    val commands = chat.commands
    val goal = chat.live?.goal
    val hasStatus = chat.live?.commandStatus != null
    val side = commands.side
    val hasSide = side.running || side.messages.isNotEmpty() || commands.posting ||
        commands.sideDraft.isNotBlank() || commands.sideError != null || side.error != null
    if (!hasSide && goal == null && !hasStatus) return
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (goal != null) Row(Modifier.weight(1f).clip(CircleShape).background(Rail)
            .clickable { commands.showGoal = true }.heightIn(min = 38.dp).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (commands.updatingGoal) Spinner(15) else Glyph(Icons.Rounded.GpsFixed, size = 16, color = Accent)
            Text(goal.label, fontSize = 13.sp, color = Accent)
            Text(goal.objective, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 13.sp)
            Glyph(Icons.Rounded.ExpandMore, "目标详情", size = 16, color = Muted)
        }
        if (hasSide) Row(Modifier.clip(CircleShape).background(Accent.copy(.10f))
            .clickable { commands.expanded = true }.heightIn(min = 38.dp).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (side.running || commands.posting) Spinner(15) else Glyph(Icons.Rounded.QuestionAnswer, size = 16, color = Accent)
            Text(if (side.running) "旁问中" else "旁问", fontSize = 13.sp, color = Accent)
        }
        if (hasStatus) Row(Modifier.clip(CircleShape).background(Rail)
            .clickable { commands.showStatus = true }.heightIn(min = 38.dp).padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Glyph(Icons.Rounded.Info, "查看上次会话状态", size = 16, color = Accent)
            if (goal == null || !hasSide) Text("会话状态", fontSize = 13.sp, color = Accent)
        }
    }
}

@Composable internal fun CommandPanels(chat: Chat, projectID: String, active: Boolean) {
    val commands = chat.commands
    val lease = chat.writer.lease ?: return
    if (!active) return
    val watching = commands.expanded || commands.side.running
    LaunchedEffect(chat, lease, watching, commands.revision, commands.posting, chat.core.refreshGeneration) {
        if (watching && !commands.posting) commands.follow(lease)
    }
    if (commands.expanded) Sheet({ commands.expanded = false }) { SidePanel(chat, projectID) }
    if (commands.showStatus) {
        // /status is a snapshot outside the transcript, scoped to this lease.
        val status = chat.live?.commandStatus
        if (status == null) SideEffect { commands.showStatus = false }
        else key(status.messageId) {
            AlertDialog(onDismissRequest = { commands.showStatus = false },
                title = { Text("上次 /status 结果", fontWeight = FontWeight.SemiBold, fontSize = 19.sp) },
                text = {
                    Box(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState())) {
                        AnswerText(Message("status/" + status.messageId, "assistant", status.text), chat) {}
                    }
                },
                confirmButton = { LinkText("关闭") { commands.showStatus = false } })
        }
    }
    if (commands.showGoal) {
        val goal = chat.live?.goal
        if (goal == null) SideEffect { commands.showGoal = false }
        else GoalPanel(commands, goal, chat.live?.goalActions.orEmpty())
    }
    commands.clearingGoal?.let { target ->
        Alert("清除当前目标？", "对话记录会保留。", { commands.clearingGoal = null }, "清除", true) {
            commands.updateGoal("clear", target.original, target)
        }
    }
}

@Composable private fun GoalPanel(commands: ChatCommands, goal: Live.Goal, actions: List<String>) {
    fun close() { commands.showGoal = false }
    fun submit(action: String) { close(); commands.updateGoal(action) }
    val control = if (goal.status == "active") "pause" else "resume"
    AlertDialog(onDismissRequest = ::close, title = { Text(goal.label, fontWeight = FontWeight.SemiBold, fontSize = 19.sp) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                SelectionContainer { Text(goal.objective, Modifier.heightIn(max = 240.dp).verticalScroll(rememberScrollState())) }
                Hint(listOfNotNull(goal.timeUsedSeconds?.let { "用时 $it 秒" },
                    goal.tokensUsed?.let { "已用 $it Token" }).joinToString(" · "))
                if (goal.status == "active" && "pause" in actions) Hint("暂停目标后，当前回复会继续。")
            }
        },
        dismissButton = {
            if ("clear" in actions) LinkText("清除目标", Danger, !commands.updatingGoal) { submit("clear") }
        },
        confirmButton = {
            Row {
                LinkText("关闭", click = ::close)
                if (control in actions && goal.status in listOf("active", "blocked", "paused", "limited"))
                    LinkText(if (control == "pause") "暂停" else "继续", Accent, !commands.updatingGoal) { submit(control) }
            }
        })
}

@Composable private fun SidePanel(chat: Chat, projectID: String) {
    val commands = chat.commands
    val side = commands.side
    var clearing by remember(chat, side.requestId) { mutableStateOf(false) }
    var preview by remember(chat) { mutableStateOf<ProjectHTML?>(null) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(chat) {
        if (side.messages.isEmpty() && !commands.posting) {
            withFrameNanos { }
            focus.requestFocus()
        }
    }
    Column(Modifier.fillMaxWidth().fillMaxHeight(.88f).padding(bottom = 8.dp)) {
        TopBar("顺便问一下", { commands.expanded = false }, true) {
            if (side.requestId != null) LinkText("清空", Muted, !side.running && !commands.posting, 14) { clearing = true }
        }
        if (chat.sessionID.startsWith("agy-")) Text("Antigravity 可能保留分支记录，清空仅重置面板。",
            Modifier.padding(horizontal = 18.dp, vertical = 3.dp), fontSize = 13.sp, lineHeight = 18.sp, color = Muted)
        if (side.messages.isEmpty() && !side.running) {
            Box(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 24.dp), contentAlignment = Alignment.Center) {
                Hint("带上当前对话的上下文单独提问，主任务会继续。")
            }
        } else {
            LazyColumn(Modifier.fillMaxWidth().weight(1f), contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
                reverseLayout = true, verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.Bottom)) {
                if (side.running) item { Loading("正在回答旁问…") }
                itemsIndexed(side.messages.asReversed()) { index, line ->
                    if (line.role == "user") Row(Modifier.fillMaxWidth().padding(start = 28.dp), horizontalArrangement = Arrangement.End) {
                        SelectionContainer { Text(line.text, Modifier.background(Panel, RoundedCornerShape(18.dp))
                            .padding(horizontal = 14.dp, vertical = 10.dp), fontSize = 16.sp) }
                    } else AnswerText(Message("side/${side.messages.lastIndex - index}", "assistant", line.text), chat) { preview = it }
                }
            }
        }
        val error = commands.readError ?: commands.sideError ?: side.error
        if (!error.isNullOrBlank()) Box(Modifier.padding(horizontal = 18.dp, vertical = 6.dp)) { Hint(error, Danger) }
        Row(Modifier.padding(horizontal = 12.dp).fillMaxWidth().background(Panel, RoundedCornerShape(22.dp))
            .border(.7.dp, Rail, RoundedCornerShape(22.dp)).padding(start = 14.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Field(commands.sideDraft, if (side.messages.isEmpty()) "输入问题" else "继续追问",
                Modifier.weight(1f).padding(vertical = 11.dp).focusRequester(focus).testTag("side-input"),
                lines = 4) { commands.sideDraft = it }
            when {
                commands.posting -> Box(Modifier.size(44.dp), contentAlignment = Alignment.Center) { Spinner(18) }
                side.running -> ActionIcon(Icons.Rounded.Stop, "停止旁问", side.requestId != null, color = Accent) {
                    commands.sendSide("cancel")
                }
                else -> ActionIcon(Icons.Rounded.ArrowUpward, "发送旁问", commands.sideDraft.isNotBlank(), color = Accent) {
                    commands.sendSide("ask")
                }
            }
        }
    }
    if (clearing) Alert("清空旁问？", "下一次旁问会重新读取主对话的上下文。", { clearing = false }, "清空", true) {
        commands.sendSide("clear")
    }
    preview?.let { file -> FullScreen({ preview = null }) { HTMLPreview(chat.core, projectID, file) { preview = null } } }
}
