package com.qmtdlt.orbit

import androidx.compose.runtime.*

private data class ActivitySummary(val title: String, val motionId: String)
val Live.Activity.summary: String get() = describe().title

private fun Live.Activity.describe(): ActivitySummary {
    val name = title.trim()
    return when (kind) {
        "read", "edit" -> {
            val path = name.replace('\\', '/').replaceFirst(Regex("^(Read|Edit|Reading|Editing) "), "")
            val file = path.trimEnd('/').substringAfterLast('/').ifEmpty { "文件" }
            ActivitySummary("$verb $file", if (kind == "read") "reading" else "editing")
        }
        "execute" -> {
            val words = name.split(Regex("\\s+"))
            val command = words.first().substringAfterLast('/')
            val argument = words.getOrNull(1)
            when {
                status == "in_progress" && command in listOf("rg", "grep") -> ActivitySummary("正在搜索…", "search")
                status == "in_progress" && command == "cat" && argument != null && !argument.startsWith('-') ->
                    ActivitySummary("正在读取 " + argument.trim('\'', '"', ';').substringAfterLast('/'), "reading")
                command == "git" && argument != null && argument.matches(Regex("[a-zA-Z][a-zA-Z-]*")) ->
                    ActivitySummary("$verb git $argument", "tools")
                command.lowercase() in listOf("cd", "sh", "zsh", "bash", "cmd", "powershell", "pwsh", "env") ||
                    command.isEmpty() || command.any { !it.isLetterOrDigit() && it !in "-_." } -> ActivitySummary("${verb}命令", "tools")
                else -> ActivitySummary("$verb $command", "tools")
            }
        }
        "search" -> {
            // The Codex adapter reports opening a page as a search activity.
            val openPage = name == "Open page" || name.startsWith("Open page: ")
            ActivitySummary(if (status == "in_progress") "正在搜索…" else "${verb}搜索", if (openPage) "fetch" else "search")
        }
        "fetch" -> ActivitySummary("${verb}网页内容", "fetch")
        else -> name.lineSequence().first().let {
            val text = if (it.isEmpty()) "${verb}操作" else "$verb ${it.take(32)}".trim() + if (it.length > 32) "…" else ""
            ActivitySummary(text, if (kind == "think") "thinking" else "tools")
        }
    }
}

private fun elapsedSuffix(milliseconds: Long?): String = when (val seconds = milliseconds?.coerceAtLeast(0)?.div(1000)) {
    null -> ""
    0L -> " · 用时不足 1 秒"
    else -> " · 用时 $seconds 秒"
}

data class ChatProgress(
    val title: String, val icon: String, val motionId: String, val animated: Boolean = false, val live: Boolean = false,
    val steps: List<Live.Activity> = emptyList(), val thought: String? = null, val plan: List<Live.PlanStep> = emptyList(),
    val showLiveSteps: Boolean = false
) {
    val hasDetails get() = steps.isNotEmpty() || !thought.isNullOrBlank() || plan.isNotEmpty()
    val hasLivePreview get() = live && showLiveSteps && hasDetails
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
        fun running(live: Live, agent: ProjectAgent = ProjectAgent.codex, streaming: Boolean = false): ChatProgress? {
            if (!live.running) return null
            // Once a reply has started, its preceding steps belong only to the final summary.
            val steps = live.activity.orEmpty().filter { it.beforeMessageId == null }
            val active = steps.filter { it.status == "in_progress" }
            val waiting = steps.lastOrNull { it.status in listOf("paused", "pending") }
            fun make(title: String, icon: String, motionId: String, animate: Boolean = true) =
                ChatProgress(title, icon, motionId, animate, true, steps, live.thought?.trim()?.ifEmpty { null },
                    live.plan.orEmpty(), agent == ProjectAgent.antigravity)
            return when {
                live.compaction == "in_progress" -> make("正在压缩上下文…", "gear", "compact")
                active.size > 1 -> make("正在执行 ${active.size} 项操作", "stack", "parallel")
                active.isNotEmpty() -> active.first().let { step ->
                    val summary = step.describe()
                    make(summary.title, step.kind ?: "tool", summary.motionId)
                }
                waiting != null -> make(waiting.summary, "clock", waiting.status, false)
                live.phase == "thinking" -> make("正在思考…", "sparkles", "thinking")
                live.phase == "answering" && agent == ProjectAgent.antigravity -> null
                live.phase == "answering" && streaming -> make("正在回复…", "reply", "working")
                else -> make("正在处理…", "gear", "working")
            }
        }

        fun finished(live: Live?, completion: ChatProgress?): ChatProgress? {
            if (live == null || live.phase != "idle") return completion
            if (live.activity.isNullOrEmpty() && live.thought.isNullOrBlank() && live.plan.isNullOrEmpty()) return completion
            val result = completion ?: ChatProgress("本轮已结束${elapsedSuffix(live.elapsedMs)}", "clock", "ended")
            return result.copy(steps = live.activity.orEmpty(), thought = live.thought, plan = live.plan.orEmpty())
        }
    }
}

// Only the collapsed headline is paced. Expanded details always use the latest live snapshot.
internal class CodexProgressTiming {
    private val dwell = 2_000L
    private var shown by mutableStateOf<ChatProgress?>(null)
    private var holdUntil = 0L
    private var replyUntil = 0L
    private var toolReady: Long? = null
    private var recent: Live.Activity? = null
    var deadline by mutableStateOf<Long?>(null)
        private set

    fun receive(event: Live, previous: Live?, now: Long) {
        val newTurn = event.startsNewTurn(previous)
        if (newTurn || !event.running) {
            shown = null
            holdUntil = 0
            replyUntil = 0
            toolReady = null
            recent = null
            deadline = null
        }
        if (!event.running) return
        if (event.phase != "answering") replyUntil = 0
        else if (previous != null && !event.text.isNullOrEmpty() &&
            (event.messageId != previous.messageId || event.text != previous.text)) replyUntil = now + dwell

        val steps = event.activity.orEmpty()
        if (!newTurn && steps != previous?.activity.orEmpty()) {
            fun finished(step: Live.Activity) = when (step.status) {
                "completed", "failed", "cancelled" -> true
                else -> false
            }
            val seen = previous?.activity.orEmpty().filter(::finished).mapTo(mutableSetOf()) { it.id }
            steps.lastOrNull { finished(it) && it.id !in seen }?.let { recent = it }
        }
        if (steps.none { it.status == "in_progress" }) toolReady = null
        else if (toolReady == null) toolReady = if (newTurn) now else now + 200
        advance(event, now)
    }

    fun advance(event: Live, now: Long) {
        var next = ChatProgress.running(event, streaming = now < replyUntil) ?: return
        if (next.motionId in listOf("pending", "paused", "compact")) {
            holdUntil = 0
            recent = null
            deadline = null
            shown = next
            return
        }
        val ready = maxOf(holdUntil, toolReady ?: 0L)
        if (now < ready) {
            deadline = ready
            return
        }
        val completion = recent.takeIf { toolReady == null }
        if (completion != null) {
            next = ChatProgress(completion.summary, completion.kind ?: "tool", "working", animated = true, live = true)
        }
        recent = null
        if (next.title != shown?.title || completion != null) holdUntil = now + dwell
        shown = next
        // Keep an existing wake-up across text deltas and check the latest expiry when it fires.
        deadline = when {
            now < holdUntil -> holdUntil
            now < replyUntil -> deadline?.takeIf { it > now } ?: replyUntil
            else -> null
        }
    }

    fun progress(event: Live): ChatProgress? {
        if (!event.running) return null
        return (shown ?: ChatProgress.running(event))?.copy(steps = event.activity.orEmpty(),
            plan = event.plan.orEmpty(), thought = event.thought)
    }
}

class TurnStatus {
    internal val codexProgress = CodexProgressTiming()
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
        val elapsed = elapsedSuffix(event.elapsedMs ?: started?.let { now - it })
        completion = when {
            event.compaction == "cancelled" -> ChatProgress("已取消压缩$elapsed", "stop", "cancelled")
            event.compaction == "failed" -> ChatProgress("上下文压缩失败$elapsed", "error", "failed")
            stopped -> ChatProgress("已停止$elapsed", "stop", "stopped")
            event.outcome == "failed" -> ChatProgress("执行失败$elapsed", "error", "failed")
            event.compaction == "completed" -> ChatProgress("已压缩上下文$elapsed", "check", "done")
            event.outcome == null && event.turnId != null -> ChatProgress("本轮已结束$elapsed", "clock", "ended")
            else -> ChatProgress("已完成$elapsed", "check", "done")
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
