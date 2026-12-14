package com.qmtdlt.orbit

import java.io.File
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

enum class ChatSendMode(val value: String, val title: String) {
    immediate("steer", "立刻发送"), queued("queue", "排队发送");
    val alternate get() = if (this == immediate) queued else immediate
    companion object {
        const val preferenceKey = "orbit.defaultSendMode"
        fun requiresIdle(text: String): Boolean {
            val trimmed = text.trim()
            if (!trimmed.startsWith('/')) return false
            val name = trimmed.drop(1).trimStart().takeWhile { !it.isWhitespace() }
            return name.isNotEmpty() && !name.startsWith('$') && '/' !in name && '\\' !in name
        }
    }
}

@Serializable data class Message(val id: String, val role: String, val text: String = "", val append: Boolean = false,
                                 val images: List<String> = emptyList(), val files: List<String> = emptyList()) {
    val canReadAloud get() = role == "assistant" && !id.startsWith("tool-image/") && text.isNotEmpty()
}
@Serializable data class ReplySuggestion(val replyId: String, val text: String)
@Serializable data class ToolPermission(val id: String, val title: String, val detail: String? = null, val options: List<Decision>) {
    @Serializable data class Decision(val optionId: String, val name: String, val kind: String)
}
@Serializable data class Writer(
    val state: String = "loading", val lease: String? = null,
    val permissions: List<ToolPermission> = emptyList(), val suggestion: ReplySuggestion? = null,
    val outbox: List<QueuedMessage> = emptyList(), val delivering: String? = null,
    val deliveringMessageId: String? = null, val serialDelivery: Boolean = false, val receipts: Map<String, String>? = null,
    val outboxVersion: String? = null
) {
    fun hasAccepted(id: String) = receipts?.containsKey(id) == true || outbox.any { it.id == id }
    fun reusingQueue(previous: Writer): Writer {
        // A full empty result has receipts = {}. Only a matching, omitted snapshot may be reused.
        if (outboxVersion == null || outboxVersion != previous.outboxVersion || receipts != null ||
            outbox.isNotEmpty() || lease != previous.lease ||
            (lease == null && (state != "available" || previous.state != "available"))) return this
        return copy(outbox = previous.outbox, receipts = previous.receipts)
    }
    fun allowsSubmission(chatDelivery: Boolean) = state == "available" || (lease != null && (state == "ready" || (chatDelivery && state == "busy")))
    val waitingItems: List<QueuedMessage> get() {
        var blocked = false
        return outbox.filter { blocked = blocked || it.failed; blocked || it.mode == "queue" }
    }
    fun settingsForNextPrompt(selections: Map<String, String>, options: List<Option>): Map<String, String>? {
        val changed = selections.any { (id, value) -> options.find { it.id == id }?.currentValue != value }
        if (!changed && outbox.none { it.settings != null }) return null
        // Earlier entries can change any of the displayed options before this prompt runs.
        val snapshot = selections.toMutableMap()
        for (option in options) if (option.id in Option.labels && option.currentValue.isNotEmpty())
            snapshot.putIfAbsent(option.id, option.currentValue)
        return snapshot.takeIf { it.isNotEmpty() }
    }
}
@Serializable data class Batch(val reset: Boolean, val cursor: String, val changes: List<Message> = emptyList(),
                               val writer: Writer, val truncated: Boolean = false)
@Serializable data class Option(val configId: String, val currentValue: String, val options: List<Choice> = emptyList()) {
    @Serializable data class Choice(val value: String, val name: String, val description: String? = null)
    val id get() = configId
    val currentName get() = options.find { it.value == currentValue }?.let(::display) ?: currentValue
    val label get() = labels[id] ?: "速度"
    fun display(c: Choice) = when (id) {
        "mode" -> mapOf("read-only" to "只读", "workspace-write" to "请求批准", "agent" to "替我批准", "agent-full-access" to "完全访问",
            "default" to "默认", "accept-edits" to "自动允许编辑", "auto" to "自动批准", "plan" to "方案模式")[c.value] ?: c.name
        "fast-mode" -> if (c.value == "on") "快速" else "普通"
        "reasoning_effort" -> mapOf("none" to "无", "low" to "低", "medium" to "中", "high" to "高", "xhigh" to "极高", "max" to "最高")[c.value] ?: c.name
        else -> c.name
    }
    companion object {
        val labels = linkedMapOf("model" to "模型", "reasoning_effort" to "思考程度", "fast-mode" to "速度", "mode" to "操作批准")
    }
}

internal val newSessionKeys = listOf("model", "reasoning_effort", "fast-mode")

// A deliberate change captures this conversation's whole combination, never a mix of two conversations.
internal fun List<Option>.newSessionSelection(id: String, value: String): Map<String, String>? {
    if (id !in newSessionKeys || none { it.id == id && it.currentValue != value }) return null
    return filter { it.id in newSessionKeys && it.currentValue.isNotEmpty() }
        .associate { it.id to it.currentValue } + (id to value)
}

internal fun creationPayload(values: Map<String, String>, host: Map<String, String>) = values.filterKeys {
    it == "requestId" || (host["sessionDefaults"] == "1" && it in newSessionKeys &&
        (it != "fast-mode" || host["sessionFastMode"] == "1"))
}

// A new session can fill in creation fields on an older Core once. All subsequent leases are resumptions.
internal class InitialSessionSettings(createdWith: Map<String, String>?) {
    private var defaults = createdWith.orEmpty().filterKeys { it in newSessionKeys }
    fun take(approval: Map<String, String>): Map<String, String> {
        val initial = defaults + approval
        defaults = emptyMap()
        return initial
    }
}

class SessionRestore(val initial: Map<String, String> = emptyMap(), private val attempted: MutableSet<String> = mutableSetOf()) {
    val started get() = attempted.isNotEmpty()
    fun next(saved: Map<String, String>, options: List<Option>): Pair<String, String>? {
        for (id in Option.labels.keys) {
            val value = saved[id] ?: continue
            val option = options.find { it.id == id } ?: continue
            if (option.currentValue != value && option.options.any { it.value == value } && attempted.add(id)) return id to value
        }
        return null
    }
    fun missing(saved: Map<String, String>, options: List<Option>) = Option.labels.keys.filter { id ->
        id in saved && options.find { it.id == id }?.currentValue != saved[id]
    }
}

@Serializable data class Live(
    val version: Long, val phase: String, val permissions: List<ToolPermission> = emptyList(),
    val activity: List<Activity>? = null, val activityVersion: Long? = null,
    val activeTurn: Long? = null, val turnId: Long? = null, val elapsedMs: Long? = null, val outcome: String? = null,
    val promptMessageId: String? = null, val messageId: String? = null, val text: String? = null,
    val append: Boolean = false, val epoch: Long? = null, val options: List<Option> = emptyList(),
    val planMode: Boolean? = null, val canSetGoal: Boolean = false, val canListPlugins: Boolean = false,
    val thought: String? = null, val thoughtVersion: Long? = null, val plan: List<PlanStep>? = null, val planVersion: Long? = null,
    val commands: List<String>? = null, val compaction: String? = null, val goal: Goal? = null,
    val goalActions: List<String> = emptyList(), val commandStatus: CommandStatus? = null
) {
    @Serializable data class CommandStatus(val messageId: String, val text: String)
    @Serializable data class Goal(val objective: String, val status: String, val tokensUsed: Long? = null, val timeUsedSeconds: Long? = null)
    @Serializable data class PlanStep(val content: String, val status: String)
    @Serializable data class Activity(val id: String, val title: String, val status: String, val kind: String? = null, val beforeMessageId: String? = null) {
        val verb get() = when (status) {
            "in_progress" -> mapOf("execute" to "正在运行", "read" to "正在读取", "edit" to "正在编辑", "search" to "正在搜索", "fetch" to "正在获取")[kind] ?: "正在执行"
            "completed" -> if (kind == "execute") "已运行" else "已完成"
            "failed" -> "失败"
            "pending" -> "等待"
            "paused" -> "已暂停"
            "cancelled" -> "已取消"
            else -> ""
        }
        val caption get() = "$verb $title".trim()
    }
    val running get() = phase != "idle" && (activeTurn != null || phase in listOf("working", "thinking", "answering"))
    val turn get() = turnId ?: activeTurn
    fun startsNewTurn(previous: Live?): Boolean {
        if (previous != null && turn != null && previous.turn != turn && (previous.turn != null || !previous.running)) return true
        if (turnId == null && phase == "idle" && previous?.phase == "idle" && messageId != null && messageId != previous.messageId) return true
        return running && previous?.running != true
    }
    fun merging(previous: Live?) = copy(
        text = if (append) previous?.text.orEmpty() + text.orEmpty() else text,
        activity = activity ?: previous?.activity?.takeIf { activityVersion != null && activityVersion > 0 && activityVersion == previous.activityVersion },
        thought = thought ?: previous?.thought?.takeIf { thoughtVersion != null && thoughtVersion > 0 && thoughtVersion == previous.thoughtVersion },
        plan = plan ?: previous?.plan?.takeIf { planVersion != null && planVersion > 0 && planVersion == previous.planVersion }
    )
}

// Settings on a withdrawn entry belong to that draft, independent of later selections.
data class PromptIntent(val mode: ChatSendMode?, val settings: Map<String, String>) {
    constructor(item: Pending) : this(ChatSendMode.entries.find { it.value == item.mode }, item.settings.orEmpty())

    fun validate(options: List<Option>) {
        val switchingModel = settings["model"]?.let { model ->
            options.find { it.id == "model" }?.currentValue != model
        } == true
        for ((id, value) in settings) {
            // Core validates model-dependent choices after switching models.
            if (switchingModel && (id == "reasoning_effort" || id == "fast-mode")) continue
            val option = options.find { it.id == id }
            if (id !in Option.labels || option == null ||
                (option.currentValue != value && option.options.none { it.value == value }))
                fail("这条消息的发送设置已不可用，请检查模型、思考程度、速度和操作批准后重发。")
        }
    }
}

@Serializable data class Pending(val requestId: String, val text: String, val mode: String? = null,
    val settings: Map<String, String>? = null, val images: List<DraftImage> = emptyList(), val files: List<DraftFile> = emptyList()) {
    companion object {
        suspend fun read(storage: UnconfirmedFiles, file: File): Pending? = withContext(Dispatchers.IO) {
            runCatching { storage.read(file)?.let { json.decodeFromString<Pending>(it.decodeToString()) } }.getOrNull()
        }
    }
    fun write(storage: UnconfirmedFiles, file: File) = storage.write(file, json.encodeToString(this).toByteArray())
    suspend fun save(storage: UnconfirmedFiles, file: File) = withContext(Dispatchers.IO) { write(storage, file) }
}
data class OutgoingMessage(val requestID: String, val text: String, val imageIDs: List<String>, val fileNames: List<String>,
    val afterID: String?, val historyAnchor: String?, val messageID: String? = null) {
    val id get() = messageID ?: "sending/$requestID"
}
@Serializable data class Receipt(val messageId: String? = null, val id: String? = null, val image: String? = null,
    val images: List<String>? = null, val files: List<QueuedMessage.FileRef> = emptyList())
