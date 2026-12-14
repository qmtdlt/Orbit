@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Archive
import androidx.compose.material.icons.outlined.EditNote
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*

@Composable fun ProjectsView(home: HomeState, route: DeviceDestination) {
    val core = route.core
    val history = core.store.history
    val host = core.record.originKey
    val scope = rememberCoroutineScope()
    val state = rememberLazyListState()
    var expanded by rememberSaveable(core.id, route.agent.title, route.projectID) { mutableStateOf(arrayListOf<String>().apply {
        route.projectID?.let { add(it) }
    }) }
    var order by remember { mutableStateOf(history.projects) }
    var legacy by remember { mutableStateOf<List<Project>?>(null) }
    val legacyRows = remember { mutableStateMapOf<String, List<Conversation>>() }
    val errors = remember { mutableStateMapOf<String, String>() }
    var refreshVersion by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf<String?>(null) }
    var problem by remember { mutableStateOf<Pair<String, String>?>(null) }
    var removing by remember { mutableStateOf<Project?>(null) }
    var archiving by remember { mutableStateOf<ConversationLink?>(null) }
    var removingProject by remember { mutableStateOf(false) }
    var archivingID by remember { mutableStateOf<String?>(null) }
    var choosing by remember { mutableStateOf(false) }
    val projects = (legacy ?: core.cachedLibrary?.projects).orEmpty().filter { it.agent == route.agent }
    val ordered = order.ordered(projects) { VisitID(host, it.id) }
    val duplicate = projects.groupingBy { it.folderName }.eachCount()
    suspend fun load(force: Boolean = false) {
        if (force && (error != null || core.refreshInFlight)) core.reconnect()
        val generation = core.refreshGeneration
        core.restoreLibrary()
        try {
            val info = core.refreshHost(force)
            if (info["conversationIndex"] == "1") { core.library(force, info); legacy = null }
            else {
                legacy = core.request<List<Project>>("v1/projects")
                if (force) { legacyRows.clear(); errors.clear(); refreshVersion++ }
            }
            error = null
        } catch (e: Exception) { if (generation == core.refreshGeneration) error = e.reason() }
    }
    suspend fun loadSessions(project: Project) {
        try {
            legacyRows[project.id] = core.request<List<Conversation>>("v1/projects/${project.id}/sessions")
            errors.remove(project.id)
        } catch (e: Exception) { errors[project.id] = e.reason() }
    }
    suspend fun remove(project: Project) {
        if (removingProject) return
        removingProject = true
        try {
            if (core.refreshHost()["removeProject"] != "1") fail("请先更新这台电脑上的 Orbit Core，再下拉刷新。")
            core.removeProject(project)
            expanded = ArrayList(expanded - project.id)
            legacy = legacy?.filterNot { it.id == project.id }
            legacyRows.remove(project.id)
            errors.remove(project.id)
        } catch (e: Exception) { problem = "无法移除项目" to e.reason() }
        finally { removingProject = false }
    }
    fun create(project: Project) {
        if (core.hostInfo["mode"] != "prompt") {
            problem = "无法新建会话" to "当前只读。请在管理端的「设备与授权」检查提问权限，再下拉刷新。"
            return
        }
        val draft = Conversation(uuid(), "新会话", projectId = project.id)
        home.openConversation(ConversationLink(core, project, draft, core.newSessionFields(draft.id, project.agent)))
    }
    suspend fun archive(link: ConversationLink) {
        if (archivingID != null) return
        archivingID = link.id.item
        try {
            core.archiveConversation(link.conversation)
            val id = link.project.id
            legacyRows[id]?.let { rows -> legacyRows[id] = rows.filterNot { it.id == link.id.item } }
            history.setPinned(false, link.id)
            if (home.link?.id == link.id) home.clearConversation()
        } catch (e: Exception) { problem = "无法归档对话" to e.reason() }
        finally { archivingID = null }
    }
    val visible = LocalPane.current.visible && !home.store.backgrounded
    LaunchedEffect(visible) { if (visible) load() }
    Column {
        TopBar(core.name + " · " + route.agent.title, { home.path = null }) {
            ActionIcon(Icons.Rounded.Add, "添加项目", !removingProject, size = 25, circle = true) { choosing = true }
        }
        RefreshArea({ load(true) }) {
            LazyColumn(Modifier.fillMaxSize(), state) {
                error?.let { issue -> item { RetryBanner(issue, Modifier.padding(horizontal = 20.dp, vertical = 6.dp)) { scope.launch { load(true) } } } }
                if (projects.isEmpty() && (legacy != null || core.cachedLibrary != null))
                    item { EmptyView("还没有项目", "点右上角的加号，选择这台电脑上的文件夹。", Icons.Outlined.Folder) }
                else if (projects.isEmpty() && error == null) item { FormRow("正在读取项目") { Spinner() } }
                ordered.forEach { project ->
                    val open = project.id in expanded
                    item("p-" + project.id) {
                        projectHeader(project, (duplicate[project.folderName] ?: 0) > 1, open,
                            core.hostInfo["createSession"] == "1", !removingProject,
                            toggle = {
                                expanded = ArrayList(if (open) expanded - project.id else expanded + project.id)
                                if (!open) history.open(host, project.id)
                            }, create = { create(project) }, remove = { removing = project })
                        LaunchedEffect(open, legacy != null, refreshVersion) {
                            if (open && legacy != null && legacyRows[project.id] == null) loadSessions(project)
                        }
                    }
                    if (open) {
                        val rows = legacyRows[project.id].takeIf { legacy != null } ?: core.cachedLibrary?.let { it.sessionsByProject[project.id].orEmpty() }
                        errors[project.id]?.let { issue ->
                            item { RetryBanner(issue, Modifier.padding(start = 52.dp, end = 20.dp, top = 4.dp, bottom = 4.dp)) { scope.launch { loadSessions(project) } } }
                        }
                        conversationRows(home, core, project, rows, legacy != null && rows == null && errors[project.id] == null,
                            archivingID) { archiving = it }
                    }
                }
            }
        }
    }
    if (choosing) {
        val recentPath = history.projects.ids.firstNotNullOfOrNull { visit ->
            projects.find { it.id == visit.item && visit.host == host }?.path
        } ?: core.cachedLibrary?.conversations?.find { it.project.agent == route.agent }?.project?.path
        Sheet({ choosing = false }) {
            ProjectFolderPicker(core, route.agent, recentPath, { choosing = false }) { project ->
                choosing = false
                legacy = null
                history.open(host, project.id)
                order = history.projects
                expanded = ArrayList((expanded + project.id).distinct())
                scope.launch { state.scrollToItem(0); load(true) }
            }
        }
    }
    removing?.let { project -> Alert("从项目列表移除？", "${project.folderName}\n${project.path}\n\n电脑上的文件和历史对话都会保留。重新添加此文件夹即可恢复。",
        { removing = null }, "移除", true) { scope.launch { remove(project) } } }
    archiving?.let { link -> Alert("归档对话？", "「${link.title}」将移至电脑上 Codex 的已归档对话，历史消息会保留。",
        { archiving = null }, "归档") { scope.launch { archive(link) } } }
    problem?.let { Alert(it.first, it.second, { problem = null }) }
}

@Composable private fun projectHeader(project: Project, showPath: Boolean, open: Boolean, allowCreate: Boolean, allowRemove: Boolean,
                                      toggle: () -> Unit, create: () -> Unit, remove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(start = 24.dp, end = 16.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).testTag("project-row").combinedClickable(onClick = toggle, onLongClick = { menu = true }),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Glyph(if (open) Icons.Rounded.Folder else Icons.Outlined.Folder, size = 24)
                Column {
                    Text(project.folderName, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (showPath) Text(project.path, color = Muted, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("从项目列表移除", color = Danger) }, { menu = false; remove() }, enabled = allowRemove)
            }
        }
        if (allowCreate) ActionIcon(Icons.Outlined.EditNote, "新增会话", color = Muted, click = create)
    }
}
private fun LazyListScope.conversationRows(home: HomeState, core: Connection, project: Project, rows: List<Conversation>?,
                                            loading: Boolean, archiving: String?, archive: (ConversationLink) -> Unit) {
    if (rows.isNullOrEmpty()) item {
        Box(Modifier.padding(start = 60.dp, top = 8.dp, bottom = 8.dp)) { if (loading) Spinner() else Hint("暂无对话") }
    } else {
        val ordered = home.store.history.conversations.ordered(rows) { VisitID(core.record.originKey, it.id) }
        items(ordered, key = { "s-" + project.id + "-" + it.id }) {
            conversationRow(home, ConversationLink(core, project, it), archiving, archive)
        }
    }
}
@Composable private fun conversationRow(home: HomeState, link: ConversationLink, archiving: String?, archive: (ConversationLink) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    var rename by remember { mutableStateOf(false) }
    val loading = archiving == link.id.item
    val selected = LocalPane.current.selection == link.id
    Row(Modifier.padding(horizontal = 12.dp, vertical = 4.dp).fillMaxWidth().background(if (selected) Rail else Color.Transparent,
        RoundedCornerShape(12.dp)).padding(start = 48.dp, end = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) {
            Row(Modifier.heightIn(min = 44.dp).testTag("session-row").combinedClickable(enabled = !loading, onClick = { home.openConversation(link) },
                onLongClick = { menu = true }), verticalAlignment = Alignment.CenterVertically) {
                Text(link.title, Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                ConversationActivityIndicator(link.core, link.id.item, 24)
            }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("重命名") }, { menu = false; rename = true })
            }
        }
        ConversationPinButton(link.core, link.id, link.title, true, !loading)
        if (link.project.agent == ProjectAgent.codex) {
            val enabled = archiving == null && link.core.activity[link.id.item] != ConversationActivity.Status.running
            Box(Modifier.size(24.dp, 44.dp).testTag("archive-session").clickable(enabled) { archive(link) }, contentAlignment = Alignment.Center) {
                if (loading) Spinner(14) else symbol(Icons.Outlined.Archive, "归档对话，${link.title}", enabled)
            }
        }
    }
    if (rename) ConversationRenameAlert(link) { rename = false }
}
@Composable private fun symbol(icon: ImageVector, name: String, enabled: Boolean) = Glyph(icon, name, 14, Muted.copy(if (enabled) 1f else .4f))
@Composable private fun RetryBanner(message: String, modifier: Modifier = Modifier, retry: () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    Row(modifier.fillMaxWidth().clip(shape).background(Panel).border(.75.dp, Orange.copy(.28f), shape)
        .clickable(onClick = retry).heightIn(min = 44.dp).padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Glyph(Icons.Rounded.Warning, size = 16, color = Orange)
        Text(message, Modifier.weight(1f), fontSize = 13.sp, lineHeight = 18.sp)
        Text("重试", color = Orange, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
    }
}
