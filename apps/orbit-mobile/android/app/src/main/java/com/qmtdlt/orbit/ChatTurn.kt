package com.qmtdlt.orbit

import androidx.compose.runtime.*

val Live.Activity.summary: String get() {
    val name = title.trim()
    return when (kind) {
        "read", "edit" -> {
            val path = name.replace('\\', '/').replaceFirst(Regex("^(Read|Edit|Reading|Editing) "), "")
            "$verb " + path.trimEnd('/').substringAfterLast('/').ifEmpty { "文件" }
        }
        "execute" -> {
            val words = name.split(Regex("\\s+"))
            val command = words.first().substringAfterLast('/')
            val argument = words.getOrNull(1)
            when {
                status == "in_progress" && command in listOf("rg", "grep") -> "正在搜索…"
                status == "in_progress" && command == "cat" && argument != null && !argument.startsWith('-') ->
                    "正在读取 " + argument.trim('\'', '"', ';').substringAfterLast('/')
                command == "git" && argument != null && argument.matches(Regex("[a-zA-Z][a-zA-Z-]*")) -> "$verb git $argument"
                command.lowercase() in listOf("sh", "zsh", "bash", "cmd", "powershell", "pwsh", "env") ||
                    command.isEmpty() || command.any { !it.isLetterOrDigit() && it !in "-_." } -> "${verb}命令"
                else -> "$verb $command"
            }
        }
        "search" -> if (status == "in_progress") "正在搜索…" else "${verb}搜索"
        "fetch" -> "${verb}网页内容"
        else -> name.lineSequence().first().let { if (it.isEmpty()) "${verb}操作" else "$verb ${it.take(32)}".trim() + if (it.length > 32) "…" else "" }
    }
}

data class ChatProgress(
    val title: String, val icon: String, val animated: Boolean = false, val live: Boolean = false,
    val steps: List<Live.Activity> = emptyList(), val thought: String? = null, val plan: List<Live.PlanStep> = emptyList(),
    val showLiveSteps: Boolean = false
) {
    val hasDetails get() = steps.isNotEmpty() || !thought.isNullOrBlank() || plan.isNotEmpty()
    val hasLivePreview get() = live && (!thought.isNullOrBlank() || plan.isNotEmpty() || (showLiveSteps && steps.isNotEmpty()))
    data class ThoughtSnippet(val heading: String?, val body: String)
    val thoughtSnippet: ThoughtSnippet? get() {
        val paragraphs = thought?.trim()?.split("\n\n")?.map { it.trim() }?.filter { it.isNotEmpty() }.orEmpty()
        val lines = paragraphs.lastOrNull()?.lines()?.map { it.trim() }?.filter { it.isNotEmpty() } ?: return null
        fun heading(line: String?) = line?.takeIf { it.startsWith("**") && it.endsWith("**") && it.length > 4 && '\n' !in it }
            ?.removeSurrounding("**")?.trim()
        val title = heading(lines.firstOrNull())
        return if (title != null) ThoughtSnippet(title, lines.drop(1).joinToString("\n"))
            else ThoughtSnippet(heading(paragraphs.getOrNull(paragraphs.size - 2)), lines.takeLast(4).joinToString("\n"))
    }
    companion object {
        fun running(live: Live): ChatProgress? {
            if (!live.running) return null
            val steps = live.activity.orEmpty()
            val active = steps.filter { it.status == "in_progress" }
            val waiting = steps.lastOrNull { it.status in listOf("paused", "pending") }
            fun make(title: String, icon: String, animate: Boolean = true) =
                ChatProgress(title, icon, animate, true, steps, live.thought?.trim()?.ifEmpty { null }, live.plan.orEmpty())
            return when {
                active.size > 1 -> make("正在执行 ${active.size} 项操作", "stack")
                active.isNotEmpty() -> make(active.first().summary, active.first().kind ?: "tool")
                waiting != null -> make(waiting.summary, "clock", false)
                live.phase == "thinking" -> make("正在思考…", "sparkles")
                live.phase == "answering" -> null
                else -> make("正在处理…", "gear")
            }
        }
        fun record(steps: List<Live.Activity>) = ChatProgress("执行记录 · ${steps.size} 项", "list", steps = steps)
    }
}

class TranscriptProgress(status: ChatProgress?, live: Live?, messages: List<Message>, showLiveSteps: Boolean = false) {
    val beforeReply = mutableMapOf<String, ChatProgress>()
    var trailing = status?.copy(showLiveSteps = showLiveSteps)
        private set
    init {
        if (live != null) {
            val targets = live.activity.orEmpty().mapNotNullTo(mutableSetOf()) { it.beforeMessageId }
            live.messageId?.let { targets.add(it) }
            val replies = mutableSetOf<String>()
            for (row in messages.asReversed()) {
                if (targets.size == replies.size) break
                if (row.role == "assistant" && row.id in targets) replies.add(row.id)
            }
            val (placed, remaining) = live.activity.orEmpty().partition { it.beforeMessageId in replies }
            placed.groupBy { requireNotNull(it.beforeMessageId) }.forEach { (id, steps) -> beforeReply[id] = ChatProgress.record(steps) }
            val id = live.messageId
            val attach = (!live.running || live.phase == "answering") && (!live.thought.isNullOrBlank() || !live.plan.isNullOrEmpty())
            if (attach && id != null && id in replies) {
                beforeReply[id] = (beforeReply[id] ?: ChatProgress("思考过程", "sparkles")).copy(thought = live.thought, plan = live.plan.orEmpty())
                trailing = trailing?.copy(steps = remaining, thought = null, plan = emptyList())
            } else trailing = trailing?.copy(steps = remaining, thought = live.thought, plan = live.plan.orEmpty())
            if (trailing == null && live.phase == "answering" && remaining.isNotEmpty()) trailing = ChatProgress.record(remaining)
        }
    }
}

class TurnStatus {
    private var started: Long? = null
    var completion by mutableStateOf<ChatProgress?>(null)
    var stopping by mutableStateOf<Long?>(null)
    fun receive(event: Live, previous: Live?, now: Long) {
        val changed = event.startsNewTurn(previous)
        if (changed) {
            started = if (previous == null || !event.running) null else now
            stopping = null
            completion = null
        }
        if (event.phase != "idle" || (previous?.running != true && !changed && (event.outcome == null || event.outcome == previous?.outcome))) return
        val stopped = event.outcome == "stopped" || (event.outcome == null && stopping != null)
        val duration = (event.elapsedMs ?: started?.let { now - it })?.coerceAtLeast(0)?.div(1000)
        val elapsed = when (duration) { null -> ""; 0L -> " · 用时不足 1 秒"; else -> " · 用时 $duration 秒" }
        completion = when {
            stopped -> ChatProgress("已停止$elapsed", "stop")
            event.outcome == "failed" -> ChatProgress("执行失败$elapsed", "error")
            event.outcome == null && event.turnId != null -> ChatProgress("本轮已结束$elapsed", "clock")
            else -> ChatProgress("已完成$elapsed", "check")
        }
        started = null
        stopping = null
    }
}

// Preview text is never part of a saved delta or cursor.
class ReplyBuffer {
    private data class Fragment(val id: String, val text: String, val promptID: String?, val finishedAt: Int? = null)
    private val fragments = mutableStateListOf<Fragment>()
    val awaitingHistory get() = fragments.any { it.finishedAt != null }
    fun receive(event: Live, previous: Live?, generation: Int, stopping: Boolean) {
        val changed = event.startsNewTurn(previous)
        if (changed) finish(generation)
        if (event.phase == "idle") {
            if (previous?.running != true && !changed) return
            if (stopping || event.outcome in listOf("stopped", "failed")) {
                fragments.removeAll { it.finishedAt == null }
                return
            }
        }
        val id = event.messageId
        if (id != null && !event.text.isNullOrEmpty()) {
            val index = fragments.indexOfLast { it.id == id }
            if (index >= 0) fragments[index] = fragments[index].copy(text = event.text)
            else if (previous?.messageId != id || previous.text != event.text) {
                fragments.add(Fragment(id, event.text, event.promptMessageId))
                if (fragments.size > 24) fragments.removeAt(0)
            }
        }
        if (event.phase == "idle") finish(generation)
    }
    private fun finish(generation: Int) {
        fragments.indices.forEach { if (fragments[it].finishedAt == null) fragments[it] = fragments[it].copy(finishedAt = generation) }
    }
    fun reconcile(history: List<Message>, generation: Int) {
        fragments.removeAll { fragment ->
            val saved = history.lastOrNull { it.id == fragment.id }
            (saved != null && (saved.text.length >= fragment.text.length || !fragment.text.startsWith(saved.text))) ||
                (fragment.finishedAt != null && generation > fragment.finishedAt)
        }
    }
    fun overlay(rows: MutableList<Message>, hasLocalPrompt: (String) -> Boolean) {
        var next = rows.size
        for (fragment in fragments.asReversed()) {
            val i = rows.indexOfLast { it.id == fragment.id }
            if (i >= 0) {
                val saved = rows[i].text
                if (fragment.text.length > saved.length && fragment.text.startsWith(saved)) rows[i] = rows[i].copy(text = fragment.text)
                next = i
            } else {
                val prompt = fragment.promptID
                if (prompt != null && !hasLocalPrompt(prompt) && rows.none { it.id == prompt }) continue
                rows.add(next, Message(fragment.id, "assistant", fragment.text))
            }
        }
    }
}
