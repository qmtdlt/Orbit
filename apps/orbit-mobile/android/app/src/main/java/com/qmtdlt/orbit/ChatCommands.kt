package com.qmtdlt.orbit

import androidx.compose.runtime.*
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

internal data class SlashInput(val name: String, val argument: String) {
    val goalAction get() = if (name == "goal") argument.lowercase().takeIf { it in listOf("pause", "resume", "clear") } else null
    val separate get() = name == "btw" || goalAction != null || (name == "goal" && argument.isEmpty())

    fun invalidReason(agy: Boolean, attachments: Boolean): String? = when {
        attachments && (name != "plan" || argument.isEmpty()) -> "请先移除附件再使用这条命令。"
        name == "compact" && !agy && argument.isNotEmpty() -> "Codex 的 /compact 不支持附加文字。"
        name == "status" && argument.isNotEmpty() -> "请单独发送 /status。"
        name == "goal" && !agy && argument.length > 4000 -> "目标最多 4000 个字符。"
        else -> null
    }

    companion object {
        val titles = linkedMapOf("compact" to "压缩上下文", "btw" to "顺便问一下", "goal" to "追求目标",
            "plan" to "方案模式", "review" to "审查代码", "status" to "查看会话状态")

        // Match the entire first token. A pasted path, skill or code snippet remains ordinary input.
        fun parse(draft: String): SlashInput? {
            val input = draft.trimStart()
            if (!input.startsWith('/')) return null
            val body = input.drop(1).trimStart()
            val token = body.takeWhile { !it.isWhitespace() }
            val name = token.lowercase()
            if (name !in titles) return null
            return SlashInput(name, body.drop(token.length).trim())
        }

        fun matching(draft: String, available: List<String>): List<String> {
            val input = draft.trimStart()
            if (!input.startsWith('/')) return emptyList()
            val prefix = input.drop(1).trimStart()
            if (prefix.any { it.isWhitespace() }) return emptyList()
            return titles.keys.filter { it in available && it.startsWith(prefix, ignoreCase = true) }
        }
    }
}

@Serializable internal data class SideSnapshot(
    val messages: List<Line> = emptyList(), val running: Boolean = false,
    val requestId: String? = null, val error: String? = null
) {
    @Serializable data class Line(val role: String, val text: String = "")
}

// Keep side questions and goal controls outside the main outbox, including its per-prompt settings.
internal class ChatCommands(private val chat: Chat) {
    private val agy get() = chat.sessionID.startsWith("agy-")
    private val enabled get() = chat.core.hostInfo["slashCommands"] == "1" || chat.live?.commands != null
    fun isAgyPlan(text: String) = agy && enabled && SlashInput.parse(text)?.name == "plan"
    fun isTransient(text: String) = enabled && SlashInput.parse(text)?.let {
        it.argument.isEmpty() && (it.name == "plan" || it.name == "status")
    } == true
    val available: List<String> get() = when {
        !enabled -> emptyList()
        chat.writer.lease != null -> chat.live?.commands.orEmpty()
        chat.writer.state != "available" -> emptyList()
        agy -> listOf("compact", "plan", "goal", "btw")
        else -> SlashInput.titles.keys.toList()
    }
    val hint get() = if (enabled) SlashInput.parse(chat.draft)?.takeIf { it.separate }?.let {
        if (it.name == "btw") "旁问" else "目标"
    } else null

    var showGoal by mutableStateOf(false)
    var showStatus by mutableStateOf(false)
    data class GoalClear(val objective: String, val original: String?)
    var clearingGoal by mutableStateOf<GoalClear?>(null)
    var updatingGoal by mutableStateOf(false)
        private set
    private var goalWrite: Job? = null
    private var sideWrite: Job? = null
    var expanded by mutableStateOf(false)
    var side by mutableStateOf(SideSnapshot())
        private set
    var sideDraft by mutableStateOf("")
    var posting by mutableStateOf(false)
        private set
    var sideError by mutableStateOf<String?>(null)
        private set
    var readError by mutableStateOf<String?>(null)
        private set
    private var unanswered: Pair<String, String>? = null
    var revision by mutableIntStateOf(0)
        private set

    fun detach() {
        revision++
        side = SideSnapshot()
        expanded = false
        sideError = null
        readError = null
        unanswered = null
        posting = false
        showGoal = false
        showStatus = false
        clearingGoal = null
        updatingGoal = false
    }

    suspend fun awaitWrites() {
        goalWrite?.join()
        sideWrite?.join()
    }

    // Null delegates to Chat.send's normal durable queue. A recognized side command never does.
    fun intercept(text: String): Boolean? {
        fun reject(reason: String): Boolean { chat.notice = reason; return false }
        if (text == "/" && enabled) return reject("请选择一条命令。")
        val input = SlashInput.parse(text) ?: return null
        if (!enabled) {
            if (input.name == "btw" || input.goalAction != null) return reject("请更新电脑端 Orbit Core 后使用此命令。")
            if (input.name == "goal" && (chat.live?.canSetGoal == true || chat.canLoadCodexTools))
                input.invalidReason(agy, chat.hasAttachments)?.let { return reject(it) }
            return null
        }
        input.invalidReason(agy, chat.hasAttachments)?.let { return reject(it) }
        if (chat.live?.commands != null && input.name !in available)
            return reject("当前会话不支持 /${input.name}。")
        if (!input.separate) return null
        if (chat.openingWriter || !chat.canOpenSettings || (chat.writer.lease != null && chat.live == null))
            return reject("请等待对话连接完成。")
        val original = chat.draft
        chat.openControls {
            if (chat.draft != original || chat.hasAttachments) return@openControls
            when {
                input.name !in available -> chat.notice = "当前会话不支持 /${input.name}。"
                input.name == "btw" -> {
                    expanded = true
                    when {
                        input.argument.isNotEmpty() && (sideDraft.isNotBlank() || posting || side.running) ->
                            sideError = "请先处理当前旁问，新问题仍在主输入框里。"
                        else -> {
                            chat.notice = null
                            chat.draft = ""
                            if (input.argument.isNotEmpty()) {
                                sideDraft = input.argument
                                sendSide("ask")
                            }
                        }
                    }
                }
                input.goalAction != null -> updateGoal(input.argument.lowercase(), original)
                chat.live?.goal != null -> { showGoal = true; chat.draft = ""; chat.notice = null }
                else -> chat.notice = "请在 /goal 后填写目标和完成条件。"
            }
        }
        return true
    }

    fun updateGoal(action: String, original: String? = null, confirmed: GoalClear? = null) {
        val lease = chat.writer.lease ?: return
        if (updatingGoal) return
        val goal = chat.live?.goal
        if (action !in chat.live?.goalActions.orEmpty() || goal == null) {
            chat.notice = when {
                agy -> "Antigravity 可在主对话里直接要求停止当前目标。"
                goal == null -> "当前会话还没有目标。"
                else -> "当前会话不支持这项目标操作。"
            }
            return
        }
        if (action == "clear") {
            if (confirmed == null) { clearingGoal = GoalClear(goal.objective, original); return }
            if (goal.objective != confirmed.objective) { chat.notice = "目标已变化，请重新确认。"; return }
        }
        updatingGoal = true
        goalWrite = chat.core.scope.launch {
            try {
                val accepted = chat.core.request<Boolean>(chat.base + "goal", fields("lease" to lease, "action" to action))
                if (chat.writer.lease != lease) return@launch
                if (!accepted) fail("电脑未确认目标操作，请刷新后重试。")
                if (original != null && chat.draft == original) chat.draft = ""
                chat.notice = null
            } catch (e: Exception) {
                if (chat.writer.lease == lease) chat.notice = e.reason()
            } finally {
                if (chat.writer.lease == lease) updatingGoal = false
            }
        }
    }

    private suspend fun request(lease: String, action: String, id: String? = null, text: String? = null) =
        chat.core.request<SideSnapshot>(chat.base + "side",
            fields("lease" to lease, "action" to action, "requestId" to id, "text" to text))

    private fun apply(snapshot: SideSnapshot) {
        readError = null
        side = snapshot
        unanswered?.let { (id, sent) ->
            if (snapshot.requestId == id) {
                if (sideDraft.trim() == sent) sideDraft = ""
                unanswered = null
            }
        }
    }

    fun sendSide(action: String) {
        val lease = chat.writer.lease ?: return
        if (posting || !chat.core.isPaired) return
        val text = sideDraft.trim().takeIf { action == "ask" }
        val id = if (text != null) {
            if (text.isEmpty() || side.running) return
            if (text.toByteArray().size > 32768) { sideError = "请输入不超过 32 KB 的问题。"; return }
            // A lost acknowledgement may have already started the answer. Reuse its request ID.
            unanswered?.takeIf { it.second == text }?.first ?: uuid().also { unanswered = it to text }
        } else side.requestId ?: return
        revision++
        posting = true
        sideError = null
        sideWrite = chat.core.scope.launch {
            try {
                val result = request(lease, action, id, text)
                if (chat.writer.lease != lease) return@launch
                if (action == "clear") unanswered = null
                apply(result)
            } catch (e: Exception) {
                if (chat.writer.lease == lease) sideError = e.reason()
            } finally {
                if (chat.writer.lease == lease) posting = false
            }
        }
    }

    suspend fun follow(lease: String) {
        val before = revision
        while (chat.writer.lease == lease && !posting && before == revision) {
            try {
                val latest = request(lease, "read")
                currentCoroutineContext().ensureActive()
                if (before != revision || chat.writer.lease != lease) return
                val recovered = latest.requestId != null && latest.requestId == unanswered?.first
                apply(latest)
                if (recovered || latest.running) sideError = null
                if (!latest.running) return
                delay(850)
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (before != revision || chat.writer.lease != lease) return
                readError = e.reason()
                if (e is OrbitFailure || !chat.core.isPaired) return
                delay(2500)
            }
        }
    }
}
