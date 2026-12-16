@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*

private fun activityIcon(kind: String?): ImageVector = when (kind) {
    "execute" -> Icons.Rounded.Terminal
    "read" -> Icons.Rounded.Description
    "edit" -> Icons.Rounded.Edit
    "search" -> Icons.Rounded.Search
    "fetch" -> Icons.Rounded.Language
    "list", "stack" -> Icons.AutoMirrored.Rounded.FormatListBulleted
    "clock" -> Icons.Rounded.Schedule
    "check" -> Icons.Rounded.CheckCircleOutline
    "stop" -> Icons.Rounded.StopCircle
    "sparkles" -> Icons.Rounded.AutoAwesome
    "sync" -> Icons.Rounded.Sync
    "send" -> Icons.AutoMirrored.Rounded.Send
    "error" -> Icons.Rounded.ErrorOutline
    "gear" -> Icons.Rounded.Settings
    else -> Icons.Rounded.Build
}
private fun planIcon(status: String) = when (status) {
    "completed" -> Icons.Rounded.CheckCircle
    "in_progress" -> Icons.Rounded.RadioButtonChecked
    else -> Icons.Rounded.RadioButtonUnchecked
}
@Composable private fun planColor(status: String) = when (status) {
    "completed" -> Success.copy(.85f)
    "in_progress" -> Ink
    else -> Muted
}
@Composable private fun stepColor(status: String) = when (status) {
    "failed" -> Danger
    "in_progress" -> Ink
    else -> Muted
}
@Composable private fun TextHighlight(width: Float): Brush {
    val transition = rememberInfiniteTransition(label = "progress")
    val fraction by transition.animateFloat(0f, 1f, infiniteRepeatable(tween(1350, easing = LinearEasing)), label = "sweep")
    val span = with(LocalDensity.current) { (width * .72f).coerceIn(48.dp.toPx(), 144.dp.toPx()) }
    val x = (width + span) * fraction - span
    val shoulder = androidx.compose.ui.graphics.lerp(Muted, Ink, .6f)
    return Brush.linearGradient(listOf(Muted, shoulder, Ink, Ink, shoulder, Muted), Offset(x, 0f), Offset(x + span, 0f))
}
@Composable private fun ProgressText(title: String, sweep: Boolean, modifier: Modifier = Modifier) {
    if (sweep && android.animation.ValueAnimator.areAnimatorsEnabled()) {
        var width by remember { mutableFloatStateOf(0f) }
        Text(title, modifier, style = TextStyle(brush = TextHighlight(width), fontSize = 15.sp, fontWeight = FontWeight.Medium),
            onTextLayout = { width = it.size.width.toFloat() }, maxLines = 1, overflow = TextOverflow.Ellipsis)
    } else Text(title, modifier, fontSize = 15.sp, color = Muted, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
}
@Composable private fun thoughtDetails(thought: String) {
    val modifier = if (thought.length > 800) Modifier.heightIn(max = 240.dp).verticalScroll(rememberScrollState()) else Modifier
    SelectionContainer { Text(thought, modifier, fontSize = 13.sp, color = Muted, lineHeight = 18.sp) }
}

private val stepMotionSize = DpSize(22.5.dp, 18.dp)

@Composable internal fun CodexSteps(steps: List<Live.Activity>, active: Boolean, expandedId: String?,
                                    expand: (String?) -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        steps.forEach { step ->
            key(step.id) {
                val expanded = expandedId == step.id
                val running = step.status == "in_progress"
                val color = stepColor(step.status)
                val caption = remember(step) { step.codexCaption }
                Row(Modifier.fillMaxWidth().heightIn(min = 36.dp).testTag("tool-activity-step-${step.id}")
                    .clickable(onClickLabel = if (expanded) "收起操作" else "展开操作") {
                        expand(if (expanded) null else step.id)
                    }.padding(vertical = 5.dp),
                    verticalAlignment = if (expanded) Alignment.Top else Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    // Keep the first line aligned when the animation becomes a static icon.
                    Box(Modifier.size(stepMotionSize.width, 21.dp), contentAlignment = Alignment.Center) {
                        if (running) {
                            val motion = remember(step) { step.motionId }
                            CodexStatusIcon(motion, active, activityIcon(step.kind), stepMotionSize)
                        } else {
                            Glyph(activityIcon(step.kind), size = 16, color = color)
                        }
                    }
                    when {
                        expanded -> SelectionContainer(Modifier.weight(1f)) {
                            Text(step.codexDetail, color = color, fontSize = 15.sp, lineHeight = 21.sp)
                        }
                        running -> ProgressText(caption, active, Modifier.weight(1f, fill = false))
                        else -> Text(caption, color = color, fontSize = 15.sp, lineHeight = 21.sp,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
    }
}

@Composable internal fun CodexPhase(phase: CodexProgress.Phase, active: Boolean) {
    Row(Modifier.heightIn(min = 36.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        phase.motionId?.let { motion ->
            CodexStatusIcon(motion, active, activityIcon(if (motion == "thinking") "sparkles" else "gear"), stepMotionSize)
        }
        ProgressText(phase.title, active && phase.motionId != null)
    }
}

@Composable private fun PlanSummary(plan: List<Live.PlanStep>, expanded: Boolean, active: Boolean, iconSize: DpSize) {
    val completed = plan.count { it.status == "completed" }
    val label = if (expanded) "计划" else (plan.firstOrNull { it.status == "in_progress" }
        ?: plan.lastOrNull { it.status == "completed" } ?: plan.first()).content
    val text = "$label（$completed/${plan.size}）"
    val motion = when {
        completed == plan.size -> "planDone"
        completed == 0 -> "plan"
        completed == 1 -> "planFirst"
        else -> "planNext"
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        CodexStatusIcon(motion, active, activityIcon("list"), iconSize, planCompleted = completed)
        Hint(text)
    }
}
@Composable internal fun ChatProgressView(progress: ChatProgress, expanded: Boolean, active: Boolean,
                                          agent: ProjectAgent, expand: (Boolean) -> Unit) {
    Column(Modifier.testTag("chat-progress")) {
        val antigravity = agent == ProjectAgent.antigravity
        val scale = if (antigravity) 2f / 3f else 1f
        val iconSize = DpSize(37.5.dp * scale, 30.dp * scale)
        Row(Modifier.fillMaxWidth().testTag("tool-activity-summary").heightIn(min = if (antigravity && !progress.hasDetails) 24.dp else 44.dp)
            .clickable(progress.hasDetails) { expand(!expanded) },
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            val motion = progress.motionId
            if (motion == null) {
                Glyph(activityIcon(progress.icon), size = 16, color = Muted)
                Text(progress.title, Modifier.weight(1f, fill = false), color = Muted, fontSize = 15.sp,
                    fontWeight = FontWeight.Medium, lineHeight = 21.sp)
            } else {
                key(motion) { CodexStatusIcon(motion, active, activityIcon(progress.icon), iconSize) }
                ProgressText(progress.title, progress.animated && active, Modifier.weight(1f, fill = false))
            }
            if (progress.live && progress.steps.isNotEmpty() && !progress.title.startsWith("正在执行 "))
                Text("· ${progress.steps.size} 项", fontSize = 12.sp, color = Muted, maxLines = 1)
            if (progress.hasDetails) Glyph(if (expanded) Icons.Rounded.KeyboardArrowDown else Icons.Rounded.ChevronRight, size = 15, color = Muted)
        }
        if (progress.hasDetails && (expanded || progress.hasLivePreview)) {
            val railInset = if (progress.motionId == null) 8.dp else iconSize.width / 2
            Row(Modifier.fillMaxWidth().padding(start = railInset, bottom = 6.dp).height(IntrinsicSize.Min)
                .clickable(!expanded) { expand(true) }) {
                VerticalDivider(color = Rail)
                Column(Modifier.weight(1f).padding(start = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    // Keep the icon mounted when switching between the preview and the full list.
                    if (antigravity && progress.plan.isNotEmpty()) {
                        PlanSummary(progress.plan, expanded, active && progress.live, iconSize)
                    }
                    if (expanded) {
                        progress.plan.forEach {
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Glyph(planIcon(it.status), size = 16, color = planColor(it.status))
                                Hint(it.content)
                            }
                        }
                        progress.thought?.takeIf(String::isNotBlank)?.let { thoughtDetails(it) }
                    } else {
                        progress.thoughtSnippet?.let {
                            Hint(it.heading)
                            if (it.body.isNotBlank()) Text(it.body, fontSize = 13.sp, lineHeight = 18.sp, color = Muted, maxLines = if (it.heading == null) 4 else 3)
                        }
                    }
                    if (expanded || progress.showLiveSteps) {
                        val steps = if (expanded) progress.steps else progress.steps.takeLast(3)
                        steps.forEach {
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                Glyph(activityIcon(it.kind), size = 16, color = stepColor(it.status))
                                if (expanded) SelectionContainer {
                                    Text(if (antigravity) it.caption else it.codexDetail, fontSize = 13.sp,
                                        color = if (it.status == "failed") Danger else Muted, lineHeight = 18.sp)
                                }
                                else ProgressText(it.summary, it.status == "in_progress" && active)
                            }
                        }
                        if (steps.size < progress.steps.size) Hint("还有 ${progress.steps.size - steps.size} 项操作，点按展开")
                    }
                }
            }
        }
    }
}

@Composable fun InlinePermissionCard(chat: Chat, request: ToolPermission) {
    var expanded by remember(request.id) { mutableStateOf(false) }
    fun reject(d: ToolPermission.Decision) = d.kind.startsWith("reject") || d.optionId.isEmpty()
    val actions = if (request.options.any(::reject)) request.options else request.options + ToolPermission.Decision("", "取消这项操作", "reject_once")
    val primary = actions.find { it.kind == "allow_once" } ?: actions.find { !reject(it) }
    val horizontal = actions.size == 2 && actions.all { it.name.length <= 14 }
    val sorted = actions.sortedBy { if (reject(it)) (if (horizontal) -1 else 2) else if (it == primary) 0 else 1 }
    Column(Modifier.fillMaxWidth().testTag("inline-permission-card").heightIn(max = 338.dp).verticalScroll(rememberScrollState()).background(Group, RoundedCornerShape(16.dp))
        .border(1.dp, Accent.copy(.35f), RoundedCornerShape(16.dp)).padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Glyph(Icons.Rounded.PanTool, size = 18, color = Accent)
            Text(request.title, Modifier.weight(1f), fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
            if (chat.responding) Spinner(16)
            else if (chat.permissions.size > 1) Text("1/${chat.permissions.size}",
                Modifier.background(Rail, CircleShape).padding(horizontal = 7.dp, vertical = 2.dp),
                color = Muted, fontSize = 12.sp, fontWeight = FontWeight.Medium)
        }
        request.detail?.trim()?.takeIf { it.isNotBlank() }?.let { detail ->
            SelectionContainer {
                Text(detail, Modifier.fillMaxWidth().background(Panel, RoundedCornerShape(10.dp)).padding(8.dp)
                    .then(if (expanded) Modifier.heightIn(max = 180.dp).verticalScroll(rememberScrollState()) else Modifier), fontFamily = FontFamily.Monospace,
                    fontSize = 13.sp, lineHeight = 18.sp, maxLines = if (expanded) Int.MAX_VALUE else 4, overflow = TextOverflow.Ellipsis)
            }
            if (detail.length > 140 || detail.count { it == '\n' } >= 3)
                LinkText(if (expanded) "收起详情" else "展开完整内容", Accent, size = 13) { expanded = !expanded }
        }
        if (horizontal) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            sorted.forEach { decisionButton(it, chat, request, it == primary, Modifier.weight(1f)) }
        } else sorted.forEach { decisionButton(it, chat, request, it == primary, Modifier.fillMaxWidth()) }
    }
}
@Composable private fun decisionButton(item: ToolPermission.Decision, chat: Chat, request: ToolPermission, primary: Boolean, modifier: Modifier) {
    Box(modifier.clip(RoundedCornerShape(12.dp)).background(if (primary) Accent else Panel)
        .clickable(!chat.responding) { chat.core.scope.launch { chat.respond(request, item.optionId) } }
        .heightIn(min = 44.dp).padding(horizontal = 10.dp, vertical = 6.dp), contentAlignment = Alignment.Center) {
        Text(item.name, fontSize = 15.sp, fontWeight = if (primary) FontWeight.SemiBold else FontWeight.Medium,
            color = if (primary) Paper else if (item.kind.startsWith("reject") || item.optionId.isEmpty()) Danger else Accent,
            maxLines = 2, textAlign = TextAlign.Center)
    }
}
