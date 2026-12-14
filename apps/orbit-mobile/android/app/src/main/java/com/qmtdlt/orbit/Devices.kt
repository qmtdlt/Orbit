@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.zIndex
import coil.compose.AsyncImage
import coil.decode.SvgDecoder
import coil.request.ImageRequest
import java.time.Instant
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.*

@Composable fun AgentIcon(agent: ProjectAgent, size: Int = 24) {
    Image(painterResource(agent.icon), agent.title, Modifier.size(size.dp))
}

private fun deviceOS(value: String?) = when (value?.lowercase()) {
    "linux" -> "linux"
    "windows" -> "windows"
    "darwin", "macos" -> "macos"
    else -> "unknown"
}
@Composable private fun icon(core: Connection, secondary: Boolean = false) {
    val size = if (secondary) 13 else 17
    val os = deviceOS(core.record.os)
    when (os) {
        "linux" -> AsyncImage(ImageRequest.Builder(LocalContext.current).data("file:///android_asset/linux.svg")
            .decoderFactory(SvgDecoder.Factory()).build(), "Linux", Modifier.size(size.dp),
            alpha = if (secondary) .68f else 1f,
            colorFilter = if (secondary) ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(0f) }) else null)
        "windows" -> Glyph(Icons.Rounded.GridView, "Windows", size, if (secondary) Muted else Color(0xff32ade6))
        "macos" -> Glyph(Icons.Rounded.LaptopMac, "macOS", size, if (secondary) Muted else Blue)
        else -> Glyph(Icons.Rounded.DesktopWindows, "电脑", size, if (secondary) Muted else Color(0xff00c7be))
    }
}
@Composable fun DevicesView(home: HomeState) {
    val store = home.store
    val pane = LocalPane.current
    val libraries = remember { LibraryResults() }
    val active = pane.visible && !store.backgrounded
    val scope = rememberCoroutineScope()
    var renaming by remember { mutableStateOf<Connection?>(null) }
    var removing by remember { mutableStateOf<Connection?>(null) }
    var clipboard by remember { mutableStateOf(false) }
    if (clipboard) Sheet({ clipboard = false }) { ClipboardView(store, { clipboard = false }) }
    LaunchedEffect(active, store.devices.map { it.id }.toSet()) { if (active) libraries.load(store.devices) }
    Column {
        Row(Modifier.fillMaxWidth().height(HomeBarHeight).padding(start = 20.dp, end = 14.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!pane.sidebar) {
                Image(painterResource(R.drawable.orbit_mark), null, Modifier.size(32.dp).clip(RoundedCornerShape(8.dp)))
                Text("Orbit", fontWeight = FontWeight.SemiBold, fontSize = 22.sp, maxLines = 1)
            }
            Spacer(Modifier.weight(1f))
            ActionIcon(Icons.Rounded.ContentPaste, "共享剪贴板", store.loaded, circle = true) { clipboard = true }
            ActionIcon(Icons.Rounded.Add, "添加设备", store.loaded, size = 26, circle = true, modifier = Modifier.testTag("add-device")) { home.pairing = true }
        }
        RefreshArea({ store.workspace.sync(); libraries.load(store.devices, true) }) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = if (pane.sidebar) 14.dp else 20.dp)) {
                Hint(store.notice)
                if (!store.loaded) LinkText("重新读取设备") { store.restore() }
                else if (store.devices.isEmpty()) EmptyView("还没有设备", "添加电脑后，在这里查看它的项目和对话。") {
                    ConnectionAction("添加第一台设备", full = false) { home.pairing = true }
                } else {
                    legacyDeviceGrid(home, libraries, { renaming = it }, { removing = it })
                    recentSections(home)
                    if (libraries.pending.isNotEmpty()) Row(verticalAlignment = Alignment.CenterVertically) {
                        Spinner(16); Spacer(Modifier.width(8.dp)); Hint("正在读取最近记录")
                    } else if (store.devices.any { it.cachedLibrary != null } && store.devices.all {
                        it.cachedLibrary?.projects.isNullOrEmpty() && it.cachedLibrary?.conversations.isNullOrEmpty()
                    } && libraries.errors.isEmpty()) Hint("电脑上还没有项目或对话。")
                    store.devices.forEach { device ->
                        libraries.errors[device.id]?.let { issue ->
                            val shape = RoundedCornerShape(12.dp)
                            Row(Modifier.fillMaxWidth().padding(top = 8.dp).clip(shape).background(Panel)
                                .border(.75.dp, Orange.copy(.28f), shape)
                                .clickable { scope.launch { libraries.load(device, true) } }
                                .heightIn(min = 44.dp).padding(horizontal = 12.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Glyph(Icons.Rounded.Warning, size = 16, color = Orange)
                                Text("${device.name} · ${issue.message}", Modifier.weight(1f), fontSize = 13.sp, lineHeight = 18.sp)
                                Text("重试", color = Orange, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                            }
                            LaunchedEffect(active, issue, device.id) {
                                if (active && issue.retryDelay != null) { delay(issue.retryDelay * 1000); libraries.load(device, true, issue) }
                            }
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
            }
        }
    }
    renaming?.let { device ->
        RenameAlert("重命名设备", if (store.workspace.computer(device) != null) "名称会同步到工作空间的其他设备。清空后恢复电脑原名。"
            else "清空名称可恢复电脑原名。", device.name, { renaming = null }) {
            try { store.workspace.rename(device, it) } catch (e: Exception) { store.notice = e.reason() }
        }
    }
    removing?.let { device -> Alert("断开后需要重新配对", device.name, { removing = null }, "断开连接", true) { store.remove(device) } }
}

enum class DeviceCardDestination { before, end, slot;
    fun moving(sources: List<String>, ids: List<String>, target: String? = null): List<String> {
        val source = ids.filter { it in sources }
        if (source.isEmpty() || source.size != sources.size) return ids
        val next = ids.filterNot { it in source }.toMutableList()
        val index = when (this) {
            before -> next.indexOf(target)
            end -> next.size
            slot -> if (source.size == 1) ids.indexOf(target) else -1
        }
        if (index !in 0..next.size) return ids
        next.addAll(index, source)
        return next
    }
}
private fun moveDevices(store: DeviceStore, source: String, target: String) {
    val ids = store.devices.map { it.id }
    val next = DeviceCardDestination.slot.moving(listOf(source), ids, target)
    if (ids != next) try { store.workspace.reorder(next) } catch (e: Exception) { store.notice = e.reason() }
}
@Composable private fun legacyDeviceGrid(home: HomeState, libraries: LibraryResults, rename: (Connection) -> Unit, remove: (Connection) -> Unit) {
    val devices = home.store.devices
    var target by remember { mutableStateOf<String?>(null) }
    Column(Modifier.padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        devices.forEachIndexed { index, core ->
            key(core.id) {
                var menu by remember { mutableStateOf(false) }
                DeviceCardDropTarget(devices, core, index, target, { target = it }, { menu = true },
                    { moveDevices(home.store, core.id, it) }) {
                    deviceCard(home, libraries, core)
                    DropdownMenu(menu, { menu = false }) {
                        DropdownMenuItem({ Text("重命名") }, { menu = false; rename(core) }, leadingIcon = { Glyph(Icons.Rounded.Edit) })
                        DropdownMenuItem({ Text("断开这台电脑", color = Danger) }, { menu = false; remove(core) },
                            leadingIcon = { Glyph(Icons.Rounded.LinkOff, color = Danger) })
                    }
                }
            }
        }
    }
}
@Composable private fun deviceCard(home: HomeState, libraries: LibraryResults, core: Connection) {
    if (LocalDensity.current.fontScale < 1.5f) {
        Row(Modifier.fillMaxWidth().heightIn(min = 68.dp).padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.weight(1f)) { deviceIdentity(core, 1) }
            deviceActions(home, libraries, core)
        }
    } else Column(Modifier.fillMaxWidth().heightIn(min = 112.dp).padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        deviceIdentity(core, 2)
        deviceActions(home, libraries, core)
    }
}
@Composable private fun deviceIdentity(core: Connection, lines: Int) {
    val space = core.store.workspace
    val pending = space.computer(core)?.let(space::namePending) == true
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            icon(core)
            Text(core.name, Modifier.testTag("device-name"), fontWeight = FontWeight.SemiBold, maxLines = lines, overflow = TextOverflow.Ellipsis)
        }
        Text(if (pending) "名称待同步" else core.routeLabel ?: "未连接",
            Modifier.testTag("device-route").padding(start = if (LocalPane.current.sidebar || lines > 1) 0.dp else 25.dp),
            color = Muted, fontSize = 12.sp, lineHeight = 16.sp, maxLines = 1)
    }
}
@Composable private fun deviceActions(home: HomeState, libraries: LibraryResults, core: Connection) {
    val sidebar = LocalPane.current.sidebar
    val side = if (sidebar) 40.dp else 44.dp
    val scope = rememberCoroutineScope()
    Row(horizontalArrangement = Arrangement.spacedBy(if (sidebar) 2.dp else 6.dp), verticalAlignment = Alignment.CenterVertically) {
        if (!core.agents.isNullOrEmpty()) core.agents.orEmpty().forEach { agent ->
            Box(Modifier.size(side).testTag("device-agent-" + agent.title)
                .semantics { contentDescription = core.name + "，" + agent.title }.clip(RoundedCornerShape(10.dp)).clickable { home.path = DeviceDestination(core, agent) },
                contentAlignment = Alignment.Center) { AgentIcon(agent, if (LocalDensity.current.fontScale < 1.5f) 32 else 40) }
        } else if (libraries.errors[core.id] != null) LinkText("重试") { scope.launch { libraries.load(core, true) } }
        else Spinner()
        Box(Modifier.size(side).testTag("device-ssh").clip(CircleShape).clickable { home.terminal = core }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(23.dp, 18.dp).background(Ink, RoundedCornerShape(4.dp)), contentAlignment = Alignment.Center) {
                Text(">_", color = Paper, fontSize = 12.sp, fontWeight = FontWeight.Bold, lineHeight = 14.sp,
                    modifier = Modifier.semantics { contentDescription = "${core.name}，SSH 终端" })
            }
        }
    }
}
private data class RecentShortcut(val id: VisitID, val agent: ProjectAgent, val title: String, val detail: String,
    val core: Connection, val updated: Instant?, val link: ConversationLink? = null, val open: () -> Unit)
@Composable private fun recentSections(home: HomeState) {
    val history = home.store.history
    val projects = mutableListOf<RecentShortcut>()
    val chats = mutableListOf<RecentShortcut>()
    for (device in home.store.devices) {
        val library = device.cachedLibrary ?: continue
        val latest = mutableMapOf<String, Instant>()
        for (link in library.conversations) {
            if (link.date != null) latest.putIfAbsent(link.project.id, link.date)
            chats.add(RecentShortcut(link.id, link.project.agent, link.title, "${device.name} · ${link.project.folderName}",
                device, link.date, link) { home.openConversation(link) })
        }
        for (project in library.projects) {
            val id = VisitID(device.record.originKey, project.id)
            projects.add(RecentShortcut(id, project.agent, project.folderName, "${device.name} · ${project.agent.title}",
                device, latest[project.id]) {
                history.open(id.host, id.item)
                home.path = DeviceDestination(device, project.agent, project.id)
            })
        }
    }
    fun recent(order: VisitOrder, rows: List<RecentShortcut>, limit: Int) =
        order.shortcuts(rows, limit, { it.updated }, { it.id }, { it.agent }, { it.title })
    Column(Modifier.padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        RecentSection("最近对话", recent(history.conversations, chats, 5))
        RecentSection("最近项目", recent(history.projects, projects, 3))
    }
}
@Composable private fun RecentSection(title: String, rows: List<RecentShortcut>) {
    if (rows.isEmpty()) return
    Column {
        Text(title, Modifier.padding(bottom = 8.dp), color = Muted, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        rows.forEach { row -> key(row.id) { openButton(row) } }
    }
}
@Composable private fun openButton(row: RecentShortcut) {
    val history = row.core.store.history
    val project = row.link == null
    val pinned = !project && history.conversations.isPinned(row.id)
    var rename by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().background(if (LocalPane.current.selection == row.id) Ink.copy(.08f) else Color.Transparent, RoundedCornerShape(12.dp)),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            Row(Modifier.fillMaxWidth().testTag(if (project) "recent-project" else "recent-conversation").combinedClickable(onClick = row.open, onLongClick = if (project) null else ({ menu = true }))
                .heightIn(min = 44.dp).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (project) Glyph(Icons.Outlined.Folder, size = 24) else AgentIcon(row.agent)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(row.title, maxLines = 2, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        icon(row.core, true)
                        Text(row.detail, maxLines = 1, fontSize = 12.sp, lineHeight = 16.sp, color = Muted, overflow = TextOverflow.Ellipsis)
                    }
                }
                if (!project) ConversationActivityIndicator(row.core, row.id.item)
            }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("重命名") }, { menu = false; rename = true })
                DropdownMenuItem({ Text(if (pinned) "取消置顶" else "置顶对话") }, { menu = false; history.setPinned(!pinned, row.id) })
            }
        }
        if (pinned) ConversationPinButton(row.core, row.id, row.title)
    }
    if (rename && row.link != null) ConversationRenameAlert(row.link) { rename = false }
}
@Composable fun ConversationPinButton(core: Connection, id: VisitID, title: String, compact: Boolean = false, enabled: Boolean = true) {
    val history = core.store.history
    val pinned = history.conversations.isPinned(id)
    Box(Modifier.size(if (compact) 24.dp else 44.dp, 44.dp).testTag("pin-session").clickable(enabled = enabled) { history.setPinned(!pinned, id) },
        contentAlignment = Alignment.Center) {
        Icon(if (pinned) Icons.Rounded.PushPin else Icons.Outlined.PushPin, if (pinned) "取消置顶，$title" else "置顶对话，$title",
            Modifier.size(if (compact) 14.dp else 18.dp).rotate(45f), tint = if (pinned) Blue else Muted)
    }
}
@Composable fun ConversationRenameAlert(link: ConversationLink, close: () -> Unit) {
    RenameAlert("重命名对话", "名称仅保存在本机。清空后恢复原标题。", link.title, close) {
        link.core.store.history.renameConversation(link.id, it)
    }
}
@Composable fun ConversationActivityIndicator(core: Connection, id: String, width: Int = 36) {
    val status = core.activity[id]
    if (status == ConversationActivity.Status.unread) {
        Box(Modifier.width(width.dp).semantics { contentDescription = "已完成，未读" }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(8.dp).background(Blue, CircleShape))
        }
    } else if (status == ConversationActivity.Status.running && !core.store.backgrounded && LocalPane.current.visible && core.activity.viewing != id) {
        var disconnected by remember(core, id) { mutableStateOf(false) }
        if (!disconnected) Box(Modifier.width(width.dp), contentAlignment = Alignment.Center) { Spinner(14) }
        LaunchedEffect(core, id) { watchActivity(core, id) { disconnected = it } }
    }
}
private suspend fun watchActivity(core: Connection, id: String, connection: (Boolean) -> Unit) {
    while (currentCoroutineContext().isActive && core.isPaired && core.activity[id] == ConversationActivity.Status.running) {
        val disconnected = runCatching { core.activity.refresh(id) }.isFailure
        connection(disconnected)
        delay(if (disconnected) 6000L else 2000L)
    }
}

@Composable private fun DeviceCardDropTarget(devices: List<Connection>, core: Connection, index: Int, target: String?,
    highlight: (String?) -> Unit, menu: () -> Unit, move: (String) -> Unit, content: @Composable BoxScope.() -> Unit) {
    var offset by remember { mutableFloatStateOf(0f) }
    var height by remember { mutableIntStateOf(1) }
    val currentTarget by rememberUpdatedState(target)
    val shape = RoundedCornerShape(if (LocalDensity.current.fontScale < 1.5f) 16.dp else 22.dp)
    Box(Modifier.zIndex(if (offset == 0f) 0f else 1f).graphicsLayer { translationY = offset }
        .onSizeChanged { height = it.height }.pointerInput(devices) {
            detectDragGesturesAfterLongPress(
                onDragEnd = {
                    if (abs(offset) < 5.dp.toPx()) menu()
                    else currentTarget?.let(move)
                    offset = 0f
                    highlight(null)
                },
                onDragCancel = { offset = 0f; highlight(null) }
            ) { change, delta ->
                change.consume()
                offset += delta.y
                val to = (index + (offset / (height + 10.dp.toPx())).roundToInt()).coerceIn(devices.indices)
                highlight(devices[to].id.takeIf { to != index })
            }
        }.semantics { onLongClick("管理设备") { menu(); true } }
        .shadow(3.dp, shape, ambientColor = Color.Black.copy(.08f), spotColor = Color.Black.copy(.08f))
        .background(Panel, shape).border(if (target == core.id) 2.dp else .75.dp,
            if (target == core.id) Blue else Ink.copy(.10f), shape), content = content)
}
