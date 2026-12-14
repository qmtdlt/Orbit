package com.qmtdlt.orbit

import android.os.SystemClock
import androidx.compose.runtime.*
import java.io.IOException
import java.time.Instant
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

enum class ProjectAgent(val title: String, val icon: Int) {
    codex("Codex", R.drawable.codex_mark), antigravity("Antigravity", R.drawable.agy_mark)
}
@Serializable data class Project(val id: String, val name: String, val path: String, val count: Int = 0) {
    val agent get() = if (id.startsWith("agy-")) ProjectAgent.antigravity else ProjectAgent.codex
    val folderName get() = if (agent == ProjectAgent.antigravity) name.removeSuffix(" · Antigravity") else name
}
@Serializable data class Conversation(val id: String, val title: String, val updatedAt: String = "", val projectId: String? = null)

class ConversationActivity(private val core: Connection) {
    @Serializable enum class Status { running, unread }
    private val key = "orbit.activity." + core.record.scopeKey
    private var states by mutableStateOf(core.store.vault.load<Map<String, Status>>(key).orEmpty())
    private val refreshing = mutableSetOf<String>()
    private val cursors = mutableMapOf<String, String>()
    private val readers = mutableMapOf<String, SessionUpdates>()
    private val versions = mutableMapOf<String, String>()
    private val sawAssistant = mutableSetOf<String>()
    var viewing by mutableStateOf<String?>(null)
        private set
    fun view(id: String?) {
        viewing = id
        if (id != null && states[id] == Status.unread) set(null, id)
    }
    fun discard() {
        states = emptyMap()
        cursors.clear()
        readers.clear()
        versions.clear()
        sawAssistant.clear()
        core.store.vault.remove(key)
    }
    operator fun get(id: String) = states[id]
    val running get() = states.filterValues { it == Status.running }.keys
    private fun set(status: Status?, id: String) {
        if (states[id] == status || !core.isPaired) return
        states = if (status == null) states - id else states + (id to status)
        if (status != Status.running) {
            cursors.remove(id)
            readers.remove(id)
            versions.remove(id)
            sawAssistant.remove(id)
        }
        runCatching { core.store.vault.save(states, key) }
    }
    fun cursor(id: String) = cursors[id].orEmpty()
    fun started(id: String, cursor: String) {
        if (states[id] != Status.running) core.store.notifications.started(core, id)
        cursors[id] = cursor
        set(Status.running, id)
    }
    fun ended(id: String, completed: Boolean, text: String = "") {
        if (states[id] != Status.running) return
        set(if (completed && viewing != id) Status.unread else null, id)
        core.store.notifications.completed(core, id, completed, text)
    }
    fun archived(id: String) = set(null, id)
    suspend fun refresh(id: String) {
        if (!core.isPaired || viewing == id || states[id] != Status.running || !refreshing.add(id)) return
        try { refreshRunning(id) } finally { refreshing.remove(id) }
    }
    private suspend fun refreshRunning(id: String) {
        val base = "v1/sessions/$id/"
        val reader = readers.getOrPut(id) { SessionUpdates() }
        val update = reader.read(core, base, cursors[id].orEmpty(), versions[id])
        if (!core.isPaired || viewing == id || states[id] != Status.running || readers[id] !== reader) return
        val writer = update.writer
        val last = update.changes.lastOrNull()
        if (last?.role == "assistant") sawAssistant.add(id)
        val failed = writer.outbox.firstOrNull()?.failed == true
        // Activity needs only the failed-head flag. Echo versions only for known non-failed queues.
        if (writer.state == "busy" && !failed) {
            cursors[id] = update.cursor
            if (writer.outboxVersion == null) versions.remove(id) else versions[id] = writer.outboxVersion
            return
        }
        var completed = id in sawAssistant
        if (writer.lease != null && core.modern) {
            val live = core.request<Live>(base + "live", fields("lease" to writer.lease, "after" to 0))
            if (!core.isPaired || viewing == id || readers[id] !== reader || live.running) return
            completed = live.phase == "idle" && live.outcome !in listOf("failed", "stopped") &&
                !failed && (live.outcome == "completed" || live.messageId != null || completed)
        }
        ended(id, completed, last?.takeIf { it.role == "assistant" }?.text.orEmpty())
    }
}

data class ConversationLink(val core: Connection, val project: Project, val conversation: Conversation,
                            val creationFields: Map<String, String>? = null, val routeID: VisitID? = null) {
    val id = VisitID(core.record.originKey, conversation.id)
    val navigationID get() = routeID ?: id
    val date: Instant? = runCatching { Instant.parse(conversation.updatedAt) }.getOrNull()
    val title get() = core.store.history.conversationTitle(id, conversation.title)
}
@Serializable data class LibraryIndex(
    val projects: List<Project> = emptyList(), val sessions: List<Conversation> = emptyList(),
    val agents: List<String>? = null, val removedProjects: List<Project> = emptyList(),
    val unavailableAgents: List<String> = emptyList()
) {
    fun mergingUnavailable(previous: LibraryIndex?): LibraryIndex {
        if (previous == null || unavailableAgents.isEmpty()) return this
        val projectsSeen = (projects + removedProjects).mapTo(mutableSetOf()) { it.id }
        val sessionsSeen = sessions.mapTo(mutableSetOf()) { it.id }
        fun keep(project: Project) = project.agent.title in unavailableAgents && project.id !in projectsSeen
        return copy(projects = projects + previous.projects.filter(::keep),
            removedProjects = removedProjects + previous.removedProjects.filter(::keep),
            sessions = sessions + previous.sessions.filter {
                val agent = if (it.id.startsWith("agy-")) ProjectAgent.antigravity else ProjectAgent.codex
                agent.title in unavailableAgents && it.id !in sessionsSeen
            })
    }
}
class HostLibrary(val index: LibraryIndex, core: Connection) {
    val projects get() = index.projects
    private val byID = (index.removedProjects + index.projects).associateBy { it.id }
    val conversations = index.sessions.mapNotNull { row -> byID[row.projectId]?.let { ConversationLink(core, it, row) } }
        .sortedWith(compareByDescending<ConversationLink> { it.date }.thenBy { it.conversation.id })
    val sessionsByProject = conversations.groupBy({ it.project.id }, { it.conversation })
}
suspend fun Connection.restoreLibrary() {
    if (restoredLibrary || cachedLibrary != null) return
    val index = cache.library()
    restoredLibrary = true
    if (cachedLibrary == null && isPaired && index != null) {
        cachedLibrary = HostLibrary(index, this)
        restoreAgents(index.agents)
    }
}
suspend fun Connection.library(force: Boolean = false, info: Map<String, String>? = null): HostLibrary {
    restoreLibrary()
    libraryRequest?.let { return it.await() }
    val ttl = if (cachedLibrary?.index?.unavailableAgents.isNullOrEmpty()) 30000L else 5000L
    if (!force && libraryUpdated > 0 && SystemClock.elapsedRealtime() - libraryUpdated < ttl) cachedLibrary?.let { return it }
    val task = scope.async(start = CoroutineStart.LAZY) { fetchLibrary(force, info) }
    libraryRequest = task
    task.invokeOnCompletion { scope.launch { if (libraryRequest === task) libraryRequest = null } }
    return task.await()
}
private suspend fun Connection.fetchLibrary(force: Boolean, info: Map<String, String>?): HostLibrary {
    val revision = libraryRevision
    val capabilities = info ?: refreshHost(force)
    val result = if (capabilities["conversationIndex"] == "1") request<LibraryIndex>("v1/conversations") else {
        val projects = request<List<Project>>("v1/projects")
        val sessions = projects.flatMap { p ->
            request<List<Conversation>>("v1/projects/${p.id}/sessions").map { it.copy(projectId = p.id) }
        }
        LibraryIndex(projects, sessions)
    }
    currentCoroutineContext().ensureActive()
    if (!isPaired) throw CancellationException()
    if (revision != libraryRevision) cachedLibrary?.let { return it }
    val index = result.mergingUnavailable(cachedLibrary?.index).copy(agents = agents?.map { it.title })
    val library = HostLibrary(index, this)
    cachedLibrary = library
    libraryUpdated = SystemClock.elapsedRealtime()
    cache.save(index)
    return library
}
private suspend fun Connection.changeLibrary(index: LibraryIndex) {
    if (!isPaired) return
    libraryRevision++
    libraryUpdated = 0
    cachedLibrary = HostLibrary(index, this)
    cache.save(index)
}
suspend fun Connection.rememberProject(project: Project) {
    restoreLibrary()
    if (cachedLibrary == null) runCatching { libraryRequest?.await() }
    val index = cachedLibrary?.index ?: LibraryIndex(agents = agents?.map { it.title })
    val restored = index.removedProjects.find { it.id == project.id } ?: project
    changeLibrary(index.copy(projects = (index.projects + restored).distinctBy { it.id },
        removedProjects = index.removedProjects.filterNot { it.id == project.id }))
}
suspend fun Connection.removeProject(project: Project) {
    request<Boolean>("v1/projects/${project.id}/remove", fields())
    val index = cachedLibrary?.index ?: return
    changeLibrary(index.copy(projects = index.projects.filterNot { it.id == project.id },
        removedProjects = (index.removedProjects + project).distinctBy { it.id }))
}
suspend fun Connection.archiveConversation(session: Conversation) {
    if (refreshHost()["archiveCodexSession"] != "1") fail("请先更新这台电脑上的 Orbit Core，再下拉刷新。")
    if (session.id in pendingRequestIDs.keys || session.id in queueEditsInFlight || unconfirmed.hasPendingMessage(session.id))
        fail("请先打开对话，确认待发送消息的状态。")
    if (!request<Boolean>("v1/sessions/${session.id}/archive", fields())) fail("电脑未确认归档，请刷新后重试。")
    activity.archived(session.id)
    cache.forgetTranscript(session.id)
    val index = cachedLibrary?.index ?: return
    val sessions = index.sessions.filterNot { it.id == session.id }
    changeLibrary(index.copy(sessions = sessions, projects = index.projects.map { p ->
        if (p.id != session.projectId) p else p.copy(count = sessions.count { it.projectId == p.id })
    }))
}
suspend fun Connection.rememberCreated(session: Conversation, project: Project) {
    val index = cachedLibrary?.index ?: LibraryIndex(projects = listOf(project))
    changeLibrary(index.copy(sessions = (index.sessions + session.copy(projectId = project.id)).distinctBy { it.id }))
}
class LibraryResults {
    data class Issue(val message: String, val retryDelay: Long?)
    val errors = mutableStateMapOf<String, Issue>()
    val pending = mutableStateListOf<String>()
    private val attempts = mutableMapOf<String, String>()
    suspend fun load(devices: List<Connection>, force: Boolean = false) = coroutineScope {
        val ids = devices.map { it.id }.toSet()
        pending.retainAll(ids)
        errors.keys.toList().filterNot { it in ids }.forEach { errors.remove(it) }
        attempts.keys.retainAll(ids)
        devices.forEach { launch { load(it, force) } }
    }
    suspend fun load(device: Connection, force: Boolean = false, retrying: Issue? = null) {
        val id = device.id
        if (!device.isPaired) return
        if (retrying != null) {
            if (errors[id] !== retrying) return
        } else {
            if (force && (errors[id]?.retryDelay != null || device.refreshInFlight)) device.reconnect()
            if (id !in pending) pending.add(id)
            errors.remove(id)
        }
        val attempt = uuid()
        attempts[id] = attempt
        try {
            device.library(force)
            if (attempts[id] == attempt) errors.remove(id)
        } catch (e: Exception) {
            if (device.isPaired && attempts[id] == attempt && e !is CancellationException) {
                val delay = if (e is IOException) minOf(30L, (retrying?.retryDelay ?: 2L) * 2L) else null
                errors[id] = Issue(e.reason(), delay)
            }
        } finally { if (attempts[id] == attempt) pending.remove(id) }
    }
}
