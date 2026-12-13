package com.qmtdlt.orbit

import androidx.compose.runtime.*
import java.time.Instant
import kotlinx.serialization.Serializable

@Serializable data class VisitID(val host: String, val item: String)
@Serializable data class VisitOrder(val ids: List<VisitID> = emptyList(), val pins: List<VisitID> = emptyList()) {
    fun isPinned(id: VisitID) = id in pins
    fun setPinned(pinned: Boolean, id: VisitID) = copy(pins = if (pinned) listOf(id) + (pins - id) else pins - id)
    fun open(id: VisitID) = copy(ids = listOf(id) + (ids - id))
    fun forget(host: String) = copy(ids = ids.filterNot { it.host == host }, pins = pins.filterNot { it.host == host })
    fun <T> ordered(rows: List<T>, priority: List<VisitID> = emptyList(), id: (T) -> VisitID): List<T> {
        val rank = (priority + ids).distinct().withIndex().associate { it.value to it.index }
        return rows.sortedBy { rank[id(it)] ?: Int.MAX_VALUE }
    }
    fun <T> shortcuts(rows: List<T>, limit: Int, updated: (T) -> Instant?, id: (T) -> VisitID,
                      agent: (T) -> ProjectAgent, title: (T) -> String): List<T> {
        if (limit <= 0) return emptyList()
        val seen = mutableSetOf<Pair<ProjectAgent, String>>()
        val result = mutableListOf<T>()
        var count = 0
        for (row in ordered(rows.sortedByDescending(updated), pins, id)) {
            val first = seen.add(agent(row) to title(row).trim().lowercase())
            if (!isPinned(id(row))) {
                if (!first) continue
                count++
            }
            result.add(row)
            if (count == limit) break
        }
        return result
    }
}

class RecentHistory(private val vault: Vault) {
    @Serializable private data class Visits(
        val projects: VisitOrder = VisitOrder(), val conversations: VisitOrder = VisitOrder(),
        val titles: Map<String, Map<String, String>> = emptyMap()
    )
    private val key = "orbit.recentVisits"
    private var visits by mutableStateOf(vault.load<Visits>(key) ?: Visits())
    val projects get() = visits.projects
    val conversations get() = visits.conversations
    fun open(host: String, project: String, conversation: String? = null) {
        save(visits.copy(projects = projects.open(VisitID(host, project)),
            conversations = conversation?.let { conversations.open(VisitID(host, it)) } ?: conversations))
    }
    fun setPinned(pinned: Boolean, id: VisitID) {
        if (conversations.isPinned(id) != pinned) save(visits.copy(conversations = conversations.setPinned(pinned, id)))
    }
    fun conversationTitle(id: VisitID, fallback: String) = visits.titles[id.host]?.get(id.item) ?: fallback
    fun renameConversation(id: VisitID, draft: String) {
        val names = visits.titles[id.host].orEmpty().toMutableMap()
        if (draft.isBlank()) names.remove(id.item) else names[id.item] = draft.trim()
        save(visits.copy(titles = visits.titles + (id.host to names)))
    }
    fun forget(host: String) = save(Visits(projects.forget(host), conversations.forget(host), visits.titles - host))
    private fun save(value: Visits) {
        if (value != visits) { visits = value; runCatching { vault.save(value, key) } }
    }
}
