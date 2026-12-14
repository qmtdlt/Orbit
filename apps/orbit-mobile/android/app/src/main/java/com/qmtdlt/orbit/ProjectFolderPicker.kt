@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

@Serializable private data class HostFolder(val name: String, val path: String)
@Serializable private data class FolderListing(val path: String, val parent: String? = null, val showDrives: Boolean = false,
    val folders: List<HostFolder> = emptyList())

@Composable fun ProjectFolderPicker(core: Connection, agent: ProjectAgent, recentPath: String?, close: () -> Unit, onAdd: (Project) -> Unit) {
    val scope = rememberCoroutineScope()
    var page by remember { mutableStateOf<FolderListing?>(null) }
    var loading by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    suspend fun browse(body: JsonObject? = null) {
        if (loading || saving) return
        loading = true
        error = null
        try {
            if (body == null && core.refreshHost(true)["addProject"] != "1") fail("请先更新这台电脑上的 Orbit Core，再添加项目。")
            page = core.request<FolderListing>("v1/folders", body ?: fields("near" to recentPath.orEmpty()))
        } catch (e: Exception) { error = e.reason() }
        finally { loading = false }
    }
    suspend fun add(path: String) {
        if (loading || saving) return
        saving = true
        error = null
        try {
            val project = core.request<Project>("v1/projects", fields("agent" to agent.title, "path" to path))
            core.rememberProject(project)
            onAdd(project)
        } catch (e: Exception) { error = e.reason() }
        finally { saving = false }
    }
    LaunchedEffect(Unit) { browse() }
    TopBar("${core.name} 上的文件夹", { if (!saving) close() }, true)
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
        Box(Modifier.fillMaxWidth().weight(1f, fill = false)) {
            val current = page
            key(current?.path, error) {
                LazyColumn(Modifier.fillMaxWidth()) {
                    if (error != null) item {
                        Hint(error, Danger)
                        if (current == null) LinkText("重试") { scope.launch { browse() } }
                    }
                    if (current != null) {
                        item { sectionTitle(current.path.ifEmpty { core.name }) }
                        item { Spacer(Modifier.height(10.dp)) }
                        val hasLead = current.parent != null || current.showDrives
                        val empty = current.folders.isEmpty()
                        if (hasLead || empty) item {
                            val bottom = if (empty) 18.dp else 0.dp
                            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp, 18.dp, bottom, bottom)).background(Panel)) {
                                if (current.parent != null) FormRow("上一级", icon = Icons.Rounded.ArrowUpward,
                                    click = { scope.launch { browse(fields("path" to current.parent)) } })
                                else if (current.showDrives) FormRow("所有驱动器", icon = Icons.Rounded.Storage,
                                    click = { scope.launch { browse(fields("drives" to true)) } })
                                if (empty) {
                                    if (hasLead) Separator()
                                    FormRow("没有子文件夹", color = Muted)
                                }
                            }
                        }
                        itemsIndexed(current.folders, key = { _, folder -> folder.path }) { index, folder ->
                            val top = if (!hasLead && index == 0) 18.dp else 0.dp
                            val bottom = if (index == current.folders.lastIndex) 18.dp else 0.dp
                            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(top, top, bottom, bottom)).background(Panel)) {
                                if (hasLead || index > 0) Separator()
                                NavRow(folder.name, icon = Icons.Outlined.Folder) { scope.launch { browse(fields("path" to folder.path)) } }
                            }
                        }
                    }
                }
            }
            if (loading || saving) Box(Modifier.align(Alignment.Center).background(Panel, RoundedCornerShape(12.dp)).padding(16.dp)) { Spinner() }
        }
        page?.path?.takeIf { it.isNotEmpty() }?.let { path ->
            Box(Modifier.padding(vertical = 16.dp)) {
                ConnectionAction("添加此文件夹", enabled = !loading && !saving) { scope.launch { add(path) } }
            }
        }
    }
}
