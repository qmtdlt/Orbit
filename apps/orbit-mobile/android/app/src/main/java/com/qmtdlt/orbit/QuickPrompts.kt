@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.view.HapticFeedbackConstants
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlin.math.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

@Serializable data class QuickPrompt(val id: String = uuid(), val title: String, val text: String)
class QuickPromptStore(private val vault: Vault) {
    private val key = "orbit.quickPrompts"
    private val backupKey = "$key.backup"
    var backup by mutableStateOf(vault.load<List<QuickPrompt>>(backupKey))
        private set
    var items by mutableStateOf(vault.load<List<QuickPrompt>>(key) ?: listOf(
        QuickPrompt(title = "手动测试", text = "修改完成后告诉我改了什么。测试由我手动运行，只有我明确要求时才运行测试。"),
        QuickPrompt(title = "先分析", text = "先分析问题并给出建议，等我确认后再修改代码。"),
        QuickPrompt(title = "提交推送", text = "请提交本次改动，并推送到当前分支。")
    ))
        private set
    fun save(next: List<QuickPrompt>) {
        vault.save(next, key)
        items = next
    }
    internal fun shareable(): List<SharedPrompt> {
        val saved = try { vault.read<List<QuickPrompt>>(key) }
            catch (_: Exception) { fail("无法读取本机快捷提示词，请解锁后重试。") }
        if (saved != null && saved != items) fail("本机快捷提示词已变化，请重新打开 Orbit。")
        return items.map { SharedPrompt(it.title, it.text) }.validated()
    }
    fun replace(next: List<QuickPrompt>) {
        if (next.isEmpty()) fail("没有可替换的快捷提示词。")
        saveWithBackup(next)
    }
    fun restoreBackup() = saveWithBackup(backup ?: fail("没有可用的备份。"))
    private fun saveWithBackup(next: List<QuickPrompt>) {
        // Check that the existing encrypted data can be read before replacing it.
        val previous = vault.read<List<QuickPrompt>>(key) ?: items
        val oldBackup = vault.read<List<QuickPrompt>>(backupKey)
        vault.save(previous, backupKey)
        try {
            save(next)
        } catch (e: Exception) {
            if (oldBackup != null) vault.save(oldBackup, backupKey) else vault.delete(backupKey)
            throw e
        }
        backup = previous
    }
}
@Composable fun QuickPromptSettings(devices: DeviceStore, close: () -> Unit) {
    val store = devices.quickPrompts
    var id by remember { mutableStateOf<String?>(null) }
    var title by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    fun clearEditor() { id = null; title = ""; text = "" }
    fun save(next: List<QuickPrompt>): Boolean = try { store.save(next); error = null; true }
        catch (_: Exception) { error = "无法保存快捷提示词。"; false }
    fun save() {
        val item = QuickPrompt(id ?: uuid(), title.trim(), text.trim())
        if (save(if (id == null) store.items + item else store.items.map { if (it.id == id) item else it })) clearEditor()
    }
    TopBar("快捷提示词") { LinkText("完成", click = close) }
    Form {
        QuickPromptSync(devices, id != null || title.isNotEmpty() || text.isNotEmpty())
        if (store.items.isNotEmpty()) Section {
            store.items.forEachIndexed { index, item ->
                key(item.id) {
                    var dy by remember { mutableFloatStateOf(0f) }
                    Row(Modifier.fillMaxWidth().height(50.dp).offset { IntOffset(0, dy.roundToInt()) },
                        verticalAlignment = Alignment.CenterVertically) {
                        ActionIcon(Icons.Rounded.RemoveCircle, "删除", color = Danger) {
                            if (save(store.items - item) && item.id == id) clearEditor()
                        }
                        Text(item.title, Modifier.weight(1f).clickable { id = item.id; title = item.title; text = item.text },
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Box(Modifier.size(44.dp).pointerInput(index) {
                            detectVerticalDragGestures(onDragCancel = { dy = 0f }, onDragEnd = {
                                val to = (index + (dy / 50.dp.toPx()).roundToInt()).coerceIn(store.items.indices)
                                val next = store.items.toMutableList()
                                next.add(to, next.removeAt(index))
                                save(next)
                                dy = 0f
                            }) { change, delta -> change.consume(); dy += delta }
                        }, contentAlignment = Alignment.Center) { Glyph(Icons.Rounded.DragHandle, "拖动排序", color = Muted) }
                    }
                    if (index != store.items.lastIndex) Separator()
                }
            }
        }
        Section(if (id == null) "新增提示词" else "编辑提示词") {
            Field(title, "短标题", Modifier.padding(14.dp)) { title = it }
            Separator()
            Field(text, "提示词正文", Modifier.padding(14.dp).heightIn(min = 66.dp), lines = 8) { text = it }
            Separator()
            Row(Modifier.padding(horizontal = 12.dp)) {
                if (id != null || title.isNotEmpty() || text.isNotEmpty()) LinkText("取消编辑") { clearEditor() }
                Spacer(Modifier.weight(1f))
                LinkText("保存", enabled = title.isNotBlank() && text.isNotBlank()) { save() }
            }
        }
        Hint(error, Danger)
    }
}
private fun rubberBand(value: Float, lower: Float, upper: Float): Float {
    val clamped = value.coerceIn(lower, upper)
    val delta = value - clamped
    return clamped + delta / (1 + 2.4f * abs(delta))
}

@Composable fun QuickPromptWheel(store: QuickPromptStore, insert: (QuickPrompt) -> Unit) {
    if (store.items.isEmpty()) return
    val view = LocalView.current
    var showing by remember(store.items) { mutableStateOf(false) }
    var position by remember { mutableFloatStateOf(1f) }
    var dragging by remember { mutableStateOf(false) }
    var dismissOffset by remember { mutableFloatStateOf(0f) }
    val selected = position.roundToInt().coerceIn(store.items.indices)
    val amber = if (isSystemInDarkTheme()) Color(0xffff9924) else Color(0xffcc5c0a)
    val light = if (isSystemInDarkTheme()) Color(0xffffcc73) else Color(0xfff2801a)
    fun open() {
        position = selected.toFloat()
        showing = true
        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
    }
    fun close() { showing = false; dragging = false; dismissOffset = 0f }
    BackHandler(showing) { close() }
    BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomEnd) {
        val height = minOf(216.dp, maxHeight)
        val step = ((height - 48.dp) / 2).coerceIn(42.dp, 54.dp)
        if (!showing) {
            Box(Modifier.height(height), contentAlignment = Alignment.CenterEnd) {
                Box(
                    Modifier.size(56.dp, 80.dp)
                        .semantics { contentDescription = "快捷提示词" }
                        .clickable(role = Role.Button) { open() },
                    contentAlignment = Alignment.CenterEnd
                ) {
                    Box(Modifier.padding(end = 4.dp).size(5.dp, 28.dp).background(Brush.verticalGradient(
                        listOf(light.copy(.35f), amber.copy(.68f), light.copy(.35f))), CircleShape))
                }
            }
        } else {
            Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { close() } })
            val snapped by animateFloatAsState(position, if (dragging) snap() else spring(.82f, 580f), label = "dial")
            Box(Modifier.width(264.dp).height(height).offset { IntOffset(dismissOffset.toInt(), 0) }
                .pointerInput(store.items, step) {
                    var start = 0f
                    var delta = Offset.Zero
                    var horizontal: Boolean? = null
                    detectDragGestures(onDragStart = {
                        dragging = true; start = position; delta = Offset.Zero; horizontal = null
                    }, onDragEnd = {
                        if (horizontal == true && delta.x > 36.dp.toPx()) close()
                        dismissOffset = 0f
                        dragging = false
                        position = position.roundToInt().coerceIn(store.items.indices).toFloat()
                    }, onDragCancel = { close() }) { change, amount ->
                        change.consume()
                        delta += amount
                        if (horizontal == null) horizontal = abs(delta.x) > abs(delta.y)
                        if (horizontal == true) dismissOffset = maxOf(0f, delta.x * .55f)
                        else {
                            val next = rubberBand(start - delta.y / step.toPx(), 0f, store.items.lastIndex.toFloat())
                            if (position.roundToInt() != next.roundToInt()) view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                            position = next
                        }
                    }
                }, contentAlignment = Alignment.CenterEnd) {
                QuickPromptDialTicks(snapped, amber, light)
                store.items.forEachIndexed { index, item ->
                    val dist = index - snapped
                    if (abs(dist) < 1.95f) {
                        val focus = max(0f, 1f - abs(dist))
                        Box(Modifier.offset(y = step * dist).padding(start = 14.dp, end = max(16f, 54f - 18f * dist * dist).dp)
                            .scale(.85f + .15f * focus).alpha((1.85f - .95f * abs(dist)).coerceIn(0f, 1f))
                            .heightIn(min = 44.dp).clickable { close(); insert(item) }, contentAlignment = Alignment.CenterEnd) {
                            pillLabel(item.title, focus, amber, light)
                        }
                    }
                }
            }
        }
    }
}
@Composable private fun pillLabel(title: String, focus: Float, amber: Color, light: Color) {
    Text(title, Modifier.clip(CircleShape).background(Panel.copy(.96f)).background(Brush.verticalGradient(
        listOf(light.copy(.2f * focus), amber.copy(.08f * focus)))).border(.8.dp, lerp(Ink.copy(.12f), amber, focus), CircleShape)
        .padding(horizontal = 15.dp, vertical = 7.dp), fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
        color = lerp(Ink, amber, focus), maxLines = 1, overflow = TextOverflow.Ellipsis)
}
@Composable private fun QuickPromptDialTicks(position: Float, amber: Color, highlight: Color) {
    val ink = Ink
    fun blendedTickColor(proximity: Float) = lerp(ink.copy(.34f), amber, proximity)
    Canvas(Modifier.fillMaxSize()) {
        val radius = 180.dp.toPx()
        val x = size.width - 30.dp.toPx()
        val y = size.height / 2
        val scaled = position * 5
        for (i in -18..18) {
            val tick = scaled.roundToInt() + i
            val angle = (tick - scaled) * .038f
            if (abs(angle) > .64f) continue
            val major = tick % 5 == 0
            val proximity = max(0f, 1f - abs(angle) / .34f)
            val len = (if (major) 10.5f + 3.5f * proximity else 5.5f + 2.2f * proximity).dp.toPx()
            fun point(r: Float) = Offset(x + radius - r * cos(angle), y + r * sin(angle))
            val color = blendedTickColor(proximity)
            drawLine(color.copy(alpha = color.alpha * (1 - (abs(angle) / .64f).pow(2.2f))), point(radius), point(radius - len),
                if (major) 1.7.dp.toPx() else 1.dp.toPx(), StrokeCap.Round)
        }
        drawLine(highlight, Offset(x - 10.dp.toPx(), y), Offset(x + 16.dp.toPx(), y), 2.dp.toPx(), StrokeCap.Round)
    }
}
