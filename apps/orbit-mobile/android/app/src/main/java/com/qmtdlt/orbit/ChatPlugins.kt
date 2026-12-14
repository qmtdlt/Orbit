@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import coil.compose.AsyncImage
import coil.decode.SvgDecoder
import coil.request.ImageRequest
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

@Serializable data class ChatPluginCatalog(
    val plugins: List<Plugin> = emptyList(), val skills: List<Skill> = emptyList(), val pluginsUnavailable: Boolean = false
) {
    @Serializable data class Plugin(val id: String, val name: String, val title: String, val description: String? = null)
    @Serializable data class Skill(val name: String, val description: String? = null)
}
fun choosePlugin(chat: Chat, show: () -> Unit) {
    chat.openControls {
        if (chat.live?.canListPlugins != true) chat.notice = "当前对话不支持插件。" else show()
    }
}
val Chat.canChangePlan get() = !action && (canLoadCodexTools || writer.state == "ready") && writer.outbox.isEmpty()
fun togglePlan(chat: Chat) {
    if (!chat.canChangePlan) return
    val turnOn = chat.live?.planMode != true
    chat.openControls {
        val current = chat.live?.planMode
        if (current == null) chat.notice = "当前对话不支持方案模式。"
        else if (current != turnOn) chat.core.scope.launch {
            chat.perform("config", fields("configId" to "collaboration_mode", "value" to if (turnOn) "plan" else "default"))
        }
    }
}

@Composable fun ChatPluginsSheet(chat: Chat, close: () -> Unit, focus: () -> Unit) {
    var catalog by remember { mutableStateOf<ChatPluginCatalog?>(null) }
    var query by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    fun matches(vararg values: String?) = query.isEmpty() || values.any { it?.contains(query, true) == true }
    fun insert(reference: String) {
        if (chat.draft.lastOrNull()?.isWhitespace() == false) chat.draft += " "
        chat.draft += reference + " "
        close()
        focus()
    }
    LaunchedEffect(attempt) {
        catalog = null
        error = null
        try {
            val lease = chat.writer.lease ?: fail("对话状态已变化，请重新打开插件。")
            catalog = chat.core.request<ChatPluginCatalog>(chat.base + "plugins", fields("lease" to lease))
        } catch (e: Exception) { error = e.reason() }
    }
    val plugins = catalog?.plugins.orEmpty().filter { matches(it.name, it.title, it.description) }.sortedBy { it.title.lowercase() }
    val skills = catalog?.skills.orEmpty().filter { matches(it.name, it.description) }.sortedBy { it.name.lowercase() }
    Column(Modifier.fillMaxWidth()) {
        TopBar("插件", close, true)
        LazyColumn(Modifier.weight(1f, fill = false).fillMaxWidth().padding(horizontal = 20.dp)) {
            when {
                error != null -> item { EmptyView("无法读取插件", error.orEmpty(), Icons.Rounded.ErrorOutline) { LinkText("重试") { attempt++ } } }
                catalog == null -> item { FormRow("正在读取电脑上的插件") { Spinner() } }
                else -> {
                    if (catalog?.pluginsUnavailable == true) item { LinkText("暂时无法读取插件，点此重试", Accent) { attempt++ } }
                    if (plugins.isEmpty() && skills.isEmpty() && (query.isNotEmpty() || catalog?.pluginsUnavailable == false)) {
                        item { EmptyView(if (query.isEmpty()) "当前会话没有可用的插件或技能" else "没有搜索结果",
                            query, Icons.Rounded.Extension) }
                    }
                }
            }
            if (plugins.isNotEmpty()) item { GroupTitle("已添加") }
            itemsIndexed(plugins, key = { _, p -> "plugin/" + p.id }) { index, p ->
                PluginRow(p.title, p.name, p.description, index, plugins.size) { insert("[\$${p.name}](plugin://${p.id})") }
            }
            if (skills.isNotEmpty()) item { GroupTitle("当前会话的技能") }
            itemsIndexed(skills, key = { _, s -> "skill/" + s.name }) { index, s ->
                PluginRow(s.name, null, s.description, index, skills.size) { insert("\$" + s.name) }
            }
        }
        Row(Modifier.padding(horizontal = 24.dp, vertical = 8.dp).fillMaxWidth().heightIn(min = 48.dp).background(Panel, CircleShape)
            .border(.5.dp, Rail, CircleShape).padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Glyph(Icons.Rounded.Search)
            Field(query, "搜索插件或技能", Modifier.weight(1f).padding(start = 10.dp)) { query = it }
            if (query.isNotEmpty()) ActionIcon(Icons.Rounded.Cancel, "清除搜索", color = Muted) { query = "" }
        }
    }
}
@Composable private fun GroupTitle(title: String) {
    Text(title, Modifier.padding(start = 17.dp, top = 18.dp, bottom = 8.dp), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
}
@Composable private fun PluginRow(title: String, name: String?, detail: String?, index: Int, count: Int, insert: () -> Unit) {
    val context = LocalContext.current
    val file = remember(name) { context.assets.list("plugins")?.find { it.substringBeforeLast('.') == name } }
    var expanded by remember { mutableStateOf(false) }
    val top = if (index == 0) 18.dp else 0.dp
    val bottom = if (index == count - 1) 18.dp else 0.dp
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(top, top, bottom, bottom)).background(Panel).padding(start = 20.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).clickable(onClick = insert).heightIn(min = 52.dp).padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                val iconShape = RoundedCornerShape(6.dp)
                Box(Modifier.size(24.dp).clip(iconShape).background(if (file != null) Color.White else Rail)
                    .border(.5.dp, Ink.copy(if (file != null) .08f else .12f), iconShape), contentAlignment = Alignment.Center) {
                    if (file != null) {
                        val model = ImageRequest.Builder(context).data("file:///android_asset/plugins/$file")
                        if (file.endsWith(".svg")) model.decoderFactory(SvgDecoder.Factory())
                        AsyncImage(model.build(), null, Modifier.fillMaxSize())
                    } else Glyph(when (name) {
                        null -> Icons.Rounded.KeyboardCommandKey
                        "cloud-environment" -> Icons.Rounded.Cloud
                        "computer-history" -> Icons.Rounded.History
                        "computer-use", "unified-computer-use" -> Icons.Rounded.Mouse
                        "pages" -> Icons.Rounded.ContentCopy
                        "video-tool" -> Icons.Rounded.Movie
                        else -> if (title == "Apple Music") Icons.Rounded.MusicNote else Icons.Rounded.Extension
                    }, size = 16, color = Ink)
                }
                Text(title, fontSize = 17.sp)
            }
            if (!detail.isNullOrBlank()) ActionIcon(if (expanded) Icons.Rounded.KeyboardArrowDown else Icons.Rounded.ChevronRight,
                (if (expanded) "收起" else "展开") + title + "的说明", color = Muted, size = 18) { expanded = !expanded }
        }
        if (expanded && !detail.isNullOrBlank()) Text(detail.trim(), Modifier.padding(start = 36.dp, bottom = 12.dp, end = 20.dp),
            fontSize = 13.sp, color = Muted, lineHeight = 18.sp)
        if (index + 1 < count) HorizontalDivider(Modifier.padding(start = 36.dp, end = 20.dp), thickness = .5.dp, color = Rail)
    }
}
