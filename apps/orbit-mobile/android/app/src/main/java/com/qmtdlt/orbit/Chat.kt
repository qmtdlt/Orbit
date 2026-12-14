package com.qmtdlt.orbit

import android.os.SystemClock
import androidx.compose.runtime.*
import java.io.File
import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.serialization.json.*

/** A Chat lives as long as its route. Switching tabs cancels reads only.
 * Commands are owned by the device store so a close can wait for their lease. */
class Chat(val core: Connection, val sessionID: String, createdWith: Map<String, String>? = null) {
    val base = "v1/sessions/$sessionID/"
    val layouts = AnswerLayouts()
    internal val commands = ChatCommands(this)
    private val storage = core.unconfirmed
    private val pendingFile = storage.file(sessionID)
    private val editFile = File(pendingFile.path + ".edit")
    private val firstFile = File(pendingFile.path + ".first")
    val agent = if (sessionID.startsWith("agy-")) ProjectAgent.antigravity else ProjectAgent.codex
    private val preferences = SessionPreferences(core, agent)
    var draft by mutableStateOf("")
    private var draftIntent by mutableStateOf<PromptIntent?>(null)
    private val saveFailure = "待发送消息尚未保存，请检查可用空间后重试。"
    var images by mutableStateOf<List<DraftImage>>(emptyList())
    var files by mutableStateOf<List<DraftFile>>(emptyList())
    var loadingAttachment by mutableStateOf(false)
    var editingQueueID by mutableStateOf<String?>(null)
    var recoveredEdit by mutableStateOf<Pending?>(null)
    private var checkEdit = true
    private var queuedEditID: String? = null
    var sessionUnavailable by mutableStateOf(false)
    private val queueCache = object : android.util.LruCache<String, QueuedAttachments>(32 shl 20) {
        override fun sizeOf(key: String, value: QueuedAttachments) = value.byteCount.coerceAtLeast(1)
    }
    var history by mutableStateOf<List<Message>>(emptyList())
    private var writerState by mutableStateOf(Writer())
    val writer get() = writerState
    var live by mutableStateOf<Live?>(null)
    var notice by mutableStateOf<String?>(null)
    var syncError by mutableStateOf<String?>(null)
    var streamError by mutableStateOf<String?>(null)
    var syncDisconnected by mutableStateOf(false)
    var streamDisconnected by mutableStateOf(false)
    val finishedAt = mutableStateMapOf<String, Long>()
    var revision by mutableIntStateOf(0)
    private var cursor = ""
    private var restoredHistory = false
    private var turn by mutableStateOf(TurnStatus())
    private var previews by mutableStateOf(ReplyBuffer())
    private var confirmedNetwork by mutableStateOf<Int?>(null)
    private var awaitingStart by mutableStateOf<String?>(null)
    private var historyPass = 0
    private val historyRequested = Channel<Unit>(Channel.CONFLATED)
    val replyUpdates = MutableSharedFlow<Pair<Boolean, List<Message>>>(extraBufferCapacity = 64)
    private val outgoing = mutableStateListOf<OutgoingMessage>()
    private var writeGeneration = 0
    private var writeTask: Job? = null
    private var creation: Deferred<Conversation>? = null
    private var needsCreatedLease = createdWith != null
    private val initialSettings = InitialSessionSettings(createdWith)
    private var closed by mutableStateOf(false)
    var openingWriter by mutableStateOf(false)
    var pending by mutableStateOf<Pending?>(null)
    var sending by mutableStateOf(false)
    var rejected by mutableStateOf(false)
    var responding by mutableStateOf(false)
    private var otherAction by mutableStateOf(false)
    private var restoreSettings by mutableStateOf<SessionRestore?>(null)
    private var configuring by mutableStateOf(false)
    var settingsGeneration by mutableIntStateOf(0)
    val visibleQueue get() = writer.waitingItems.filter { item ->
        item.failed || (outgoing.none { it.requestID == item.id } && !(writer.delivering == item.id &&
            history.any { it.id == writer.deliveringMessageId && it.role == "user" }))
    }
    val hasAttachments get() = images.isNotEmpty() || files.isNotEmpty()
    val queueOnly get() = needsNewTurn || sessionID.startsWith("agy-") || writer.serialDelivery || ChatSendMode.requiresIdle(draft)
    val hasDraft get() = hasAttachments || draft.isNotBlank()
    val canSend get() = hasDraft && canSubmit
    val canSubmit get() = pending == null && !action && !loadingAttachment && writer.allowsSubmission(core.chatDelivery)
    val canOpenSettings get() = writer.lease != null || (writer.state == "available" && core.modern)
    val canLoadCodexTools get() = writer.state == "available" && core.modern && !sessionID.startsWith("agy-")
    private val nextSettings get() = core.nextTurnSettings[sessionID]?.takeIf { it.first == writer.lease }?.second.orEmpty()
    private val selections get() = draftIntent?.settings ?: nextSettings
    val composerOptions get() = live?.options.orEmpty().map { option -> selections[option.id]?.let { option.copy(currentValue = it) } ?: option }
    val needsNewTurn get() = draftIntent?.let { it.mode == ChatSendMode.queued || it.settings.isNotEmpty() }
        ?: (nextSettings.isNotEmpty() && writer.settingsForNextPrompt(nextSettings, live?.options.orEmpty()) != null)
    val canSelectSettings get() = writer.lease != null && !action && writer.state in listOf("ready", "busy")
    val settingsHint get() = when {
        writer.state != "busy" && live?.running != true -> null
        core.hostInfo["queuedSettings"] != "1" -> "修改会在空闲后生效。更新电脑端 Orbit Core 后可带新设置排队发送。"
        else -> "修改后，下一条消息会排队发送。当前任务和已排队的消息不受影响。"
    }
    suspend fun selectSetting(id: String, value: String) {
        val lease = writer.lease ?: return
        val options = composerOptions
        val option = options.find { it.id == id } ?: return
        if (!canSelectSettings || option.currentValue == value || option.options.none { it.value == value }) return
        val intent = draftIntent
        if (intent != null) {
            val changed = intent.settings + (id to value)
            draftIntent = intent.copy(settings = writer.settingsForNextPrompt(changed, live?.options.orEmpty()) ?: changed)
            return
        }
        val selection = options.newSessionSelection(id, value)
        val rememberChoice = selection?.let(preferences::pendingChoice)
        if (writer.state == "ready" && live?.running != true) {
            perform("config", fields("configId" to id, "value" to value)) {
                rememberChoice?.invoke()
                if (writer.lease != lease) return@perform
                live = live?.let { snapshot -> snapshot.copy(options = snapshot.options.map {
                    if (it.id == id) it.copy(currentValue = value) else it
                }) }
                if (id == "model" && selection != null) {
                    restoreSettings = SessionRestore(selection, mutableSetOf("model"))
                    settingsGeneration++
                }
            }
        } else {
            rememberChoice?.invoke()
            core.nextTurnSettings[sessionID] = lease to (nextSettings + (selection ?: mapOf(id to value)))
            restoreSettings = SessionRestore(restoreSettings?.initial.orEmpty())
        }
    }
    val restoringSettings get() = configuring || (restoreSettings != null && (core.modern || core.hostInfo.isEmpty()) &&
        live?.running != true && (writer.state == "ready" || (restoreSettings?.started == true && writer.outbox.isEmpty())))
    val action get() = closed || sending || otherAction || restoringSettings
    private val liveConfirmed get() = confirmedNetwork == core.readGeneration && streamError == null
    val stoppableTurn get() = live?.activeTurn?.takeIf { liveConfirmed && live?.running == true && turn.stopping == null }
    val permissions get() = if (writer.lease == null) emptyList() else if (liveConfirmed) live?.permissions ?: writer.permissions else writer.permissions
    internal val progressDeadline get() = turn.codexProgress.deadline
    internal fun refreshProgress(deadline: Long) {
        if (progressDeadline != deadline) return
        live?.takeIf { it.running }?.let { turn.codexProgress.advance(it, SystemClock.elapsedRealtime()) }
    }
    val progress: ChatProgress? get() = when {
        writer.lease == null || syncError != null || streamError != null || permissions.isNotEmpty() -> null
        pending != null && (agent != ProjectAgent.codex || live?.running != true) -> null
        core.modern && !liveConfirmed -> if (live == null) ChatProgress("正在同步状态…", "sync", "sync")
            else ChatProgress("正在重新连接…", "sync", "reconnect")
        turn.stopping != null -> ChatProgress("正在停止…", "stop", "stopping")
        live?.running == true -> live?.let {
            if (agent == ProjectAgent.codex) turn.codexProgress.progress(it)
            else ChatProgress.running(it, agent)
        }
        awaitingStart != null -> ChatProgress("正在投递…", "send", "send")
        !core.modern && writer.state == "busy" && writer.waitingItems.isEmpty() -> ChatProgress("等待电脑回复…", "clock", "waitHost")
        else -> ChatProgress.finished(live.takeIf { liveConfirmed }, turn.completion)
    }
    private val currentReplySuggestion: String? get() {
        val suggestion = writer.suggestion ?: return null
        if (hasAttachments || loadingAttachment || pending != null || action || writer.state != "ready" ||
            writer.lease == null || live?.phase != "idle" || syncError != null || streamError != null || outgoing.isNotEmpty()) return null
        return suggestion.text.takeIf { it.isNotEmpty() && history.lastOrNull()?.role == "assistant" && history.lastOrNull()?.id == suggestion.replyId }
    }
    val suggestionText get() = currentReplySuggestion?.takeIf { draft.isEmpty() }
    fun acceptSuggestionOnSpace(previous: String, input: String) {
        if (previous.isEmpty() && draft == input && input.singleOrNull()?.category == CharCategory.SPACE_SEPARATOR)
            currentReplySuggestion?.let { draft = it }
    }
    val messages: List<Message> get() {
        val rows = history.toMutableList()
        previews.overlay(rows) { id -> outgoing.any { it.messageID == id } }
        for (item in outgoing) {
            if (rows.any { it.id == item.id }) continue
            val anchor = rows.indexOfLast { it.id == item.afterID }.takeIf { it >= 0 } ?: rows.indexOfLast { it.id == item.historyAnchor }
            rows.add(anchor + 1, Message(item.id, "user", item.text, images = item.imageIDs, files = item.fileNames))
        }
        return rows
    }
    private fun showOutgoing(id: String, text: String, images: List<String>, files: List<String>) {
        if (outgoing.any { it.requestID == id }) return
        outgoing.add(OutgoingMessage(id, text, images, files, messages.lastOrNull()?.id, history.lastOrNull()?.id))
        revision++
    }
    private fun resolveOutgoing(requestID: String, messageID: String?) {
        val i = outgoing.indexOfFirst { it.requestID == requestID }
        if (i < 0) return
        val old = outgoing[i]
        val confirmed = messageID?.takeUnless {
            it.startsWith("orbit-plan-") || (!sessionID.startsWith("agy-") && ChatSendMode.requiresIdle(old.text))
        }
        outgoing.indices.forEach { j -> if (outgoing[j].afterID == old.id) outgoing[j] = outgoing[j].copy(afterID = confirmed ?: old.afterID) }
        if (confirmed != null && history.none { it.id == confirmed }) outgoing[i] = old.copy(messageID = confirmed)
        else outgoing.removeAt(i)
    }
    private fun clearPending(accepted: Boolean = false) {
        val current = core.pendingRequestIDs[sessionID]
        if (current == null || current == pending?.requestId) {
            if (accepted && commands.isAgyPlan(pending?.text.orEmpty())) {
                // Antigravity shares "mode" between approvals and /plan. Once Core
                // owns this command, idle restoration must not undo its mode.
                val lease = writer.lease
                if (lease != null && "mode" in nextSettings) {
                    val remaining = nextSettings - "mode"
                    if (remaining.isEmpty()) core.nextTurnSettings.remove(sessionID)
                    else core.nextTurnSettings[sessionID] = lease to remaining
                }
                restoreSettings = restoreSettings?.let {
                    val initial = it.initial - "mode"
                    if (initial.isEmpty() && nextSettings.isEmpty()) null else SessionRestore(initial)
                }
            }
            core.pendingRequestIDs.remove(sessionID)
            core.unsavedPrompts.remove(sessionID)
            runCatching {
                if (accepted && history.isEmpty() && !commands.isTransient(pending?.text.orEmpty())) storage.keepFirst(pendingFile, firstFile)
                else storage.write(pendingFile, null)
            }
        }
        pending = null
        rejected = false
    }
    private fun requestHistory() { historyRequested.trySend(Unit) }

    // Exactly one cursor reader. The live loop wakes it when a reply boundary moves.
    suspend fun follow() {
        core.closingChats[sessionID]?.join()
        if (closed) return
        var firstSync = true
        var unlisted = 0
        val updates = SessionUpdates()
        if (!restoredHistory) {
            val savedPending = Pending.read(storage, pendingFile)
            val saved = core.cache.transcript(sessionID)
            if (saved != null) layouts.prepare(saved.messages)
            if (!core.isPaired) return
            restoredHistory = true
            val unsaved = core.unsavedPrompts[sessionID]
            pending = unsaved ?: savedPending
            if (unsaved != null) {
                rejected = true
                notice = saveFailure
            }
            if (saved != null) {
                history = saved.messages
                replyUpdates.tryEmit(true to saved.messages)
                cursor = saved.cursor
                revision++
            }
        }
        var checkGrant = pending != null || storage.hasPendingMessage(sessionID)
        while (currentCoroutineContext().isActive && !closed) {
            val generation = writeGeneration
            val recoverEdit = (checkEdit || queuedEditID != null) && sessionID !in core.queueEditsInFlight
            historyRequested.tryReceive()
            val pass = ++historyPass
            try {
                if (checkGrant) {
                    core.refreshHost(true)
                    if (!core.isPaired || closed) return
                    checkGrant = false
                }
                val previous = writer
                val batch = updates.read(core, base, cursor, previous.outboxVersion)
                val remote = batch.writer.reusingQueue(previous)
                val grant = core.record.writeScope
                if (grant != null && (grant == "read") != (remote.state == "readOnly")) core.refreshHost(true)
                if (batch.changes.isNotEmpty()) layouts.prepare(batch.changes)
                if (!core.isPaired || closed) return
                val current = generation == writeGeneration && !openingWriter
                val legacy = current && remote.receipts == null && remote.outboxVersion == null && outgoing.isNotEmpty()
                val oldIDs = if (legacy) history.map { it.id }.toSet() else emptySet()
                val save = cursor != batch.cursor || batch.changes.isNotEmpty() || (batch.reset && history.isNotEmpty())
                if (batch.reset || batch.changes.isNotEmpty()) {
                    val rows = if (batch.reset) linkedMapOf() else history.associateByTo(linkedMapOf()) { it.id }
                    for (change in batch.changes) {
                        val old = rows[change.id]
                        rows[change.id] = if (old == null || !change.append) change else old.copy(
                            text = old.text + change.text, images = old.images + change.images, files = old.files + change.files)
                    }
                    history = rows.values.toList()
                    replyUpdates.tryEmit(firstSync to batch.changes.mapNotNull { rows[it.id] })
                    revision++
                }
                firstSync = false
                unlisted = 0
                sessionUnavailable = false
                if (batch.changes.any { it.role == "user" }) runCatching { storage.write(firstFile, null) }
                previews.reconcile(history, pass)
                if (current) outgoing.toList().forEach { item ->
                    if (remote.outbox.any { it.id == item.requestID && it.failed }) resolveOutgoing(item.requestID, null)
                    else {
                        val inFlight = remote.deliveringMessageId.takeIf { remote.delivering == item.requestID }
                        (remote.receipts?.get(item.requestID) ?: inFlight ?: item.messageID)?.let { resolveOutgoing(item.requestID, it) }
                    }
                }
                if (legacy) batch.changes.filter { it.role == "user" && it.id !in oldIDs }.forEach { row ->
                    outgoing.find { it.messageID == null && it.text == row.text && it.imageIDs == row.images && it.fileNames == row.files }
                        ?.let { resolveOutgoing(it.requestID, row.id) }
                }
                cursor = batch.cursor
                if (current) { needsCreatedLease = false; setWriter(remote) }
                if (current) pending?.let { item ->
                    if (!action && remote.hasAccepted(item.requestId)) {
                        clearPending(true)
                        notice = null
                    }
                }
                syncError = if (updates.historyLimited) "会话历史超过读取上限，仍可查看队列状态。" else null
                if (batch.truncated && batch.reset) notice = "会话较长，已加载最近的消息。"
                syncDisconnected = false
                core.refreshHostAfterSync()
                if (save) core.cache.save(history, cursor, sessionID)
                val canReconcile = remote.lease != null || (remote.state == "available" && remote.outboxVersion != null)
                if (recoverEdit && current && generation == writeGeneration && canReconcile && remote.receipts != null &&
                    remote.outbox.none { it.id == queuedEditID }) {
                    val edit = Pending.read(storage, editFile)
                    if (core.isPaired && !closed && generation == writeGeneration && sessionID !in core.queueEditsInFlight) {
                        checkEdit = false
                        queuedEditID = null
                        if (edit != null) when {
                            edit.requestId in remote.receipts || remote.delivering == edit.requestId -> discardEdit()
                            remote.outbox.any { it.id == edit.requestId } -> queuedEditID = edit.requestId
                            else -> recoveredEdit = edit
                        }
                    }
                }
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (!core.isPaired) return
                syncDisconnected = e is IOException
                syncError = when {
                    e is OrbitFailure && e.code == "core_busy" -> "电脑正忙，稍后自动重试。"
                    e is IOException -> e.reason() + "正在重连。"
                    else -> e.reason()
                }
                if (e is OrbitFailure && e.status in listOf(401, 404)) {
                    if (generation != writeGeneration) continue
                    writeGeneration++
                    setWriter(Writer())
                    sessionUnavailable = e.status == 404
                    if (sessionUnavailable && unlisted == 0) core.scope.launch { runCatching { core.refreshHost(true) } }
                    if (e.code == "session_missing" || e.status == 401) {
                        history = emptyList()
                        cursor = ""
                        revision++
                        core.cache.forgetTranscript(sessionID)
                        return
                    }
                    syncError = "电脑暂时找不到这个会话。"
                    // A lost first receipt can precede the catalog entry after a Core restart.
                    val limit = if (pending != null || firstFile.exists()) 9 else 3
                    if (++unlisted >= limit) return
                }
            }
            val settling = live?.phase == "idle" && writer.state == "busy" && writer.delivering != null
            if (syncError != null) delay(when {
                unlisted > 0 -> minOf(10000L, 2000L * unlisted)
                syncDisconnected -> 2000L
                else -> 5000L
            })
            else withTimeoutOrNull(if (previews.awaitingHistory || settling) 450L else 3000L) { historyRequested.receive() }
        }
    }

    // Re-query after every choice. A model change may replace all dependent options.
    private suspend fun restoreNextSetting(lease: String, event: Live): Boolean {
        val restore = restoreSettings ?: return false
        if (writer.lease != lease || writer.state != "ready" || event.running || permissions.isNotEmpty() || configuring) return false
        val selected = nextSettings
        val saved = restore.initial + selected
        val change = restore.next(saved, event.options)
        if (change == null) {
            restoreSettings = null
            val missing = restore.missing(saved, event.options)
            if ("mode" !in missing) selected["mode"]?.let(preferences::rememberApproval)
            core.nextTurnSettings.remove(sessionID)
            if (missing.isNotEmpty()) {
                val names = missing.mapNotNull { Option.labels[it] }.joinToString("、")
                val mode = event.options.find { it.id == "mode" }
                fail("未能应用$names，请检查会话设置。" + if ("mode" in missing && mode != null) "操作批准当前为「${mode.currentName}」。" else "")
            }
            return false
        }
        configuring = true
        try {
            core.request<Boolean>(base + "config", fields("lease" to lease, "configId" to change.first, "value" to change.second))
        } catch (_: Exception) { currentCoroutineContext().ensureActive() }
        finally { configuring = false }
        if (writer.lease != lease) return false
        requestHistory()
        return true
    }

    suspend fun stream(lease: String) {
        confirmedNetwork = null
        var version = 0L
        var textBytes = live?.text?.toByteArray()?.size ?: 0
        while (currentCoroutineContext().isActive && writer.lease == lease && !closed) {
            try {
                val previous = live
                if (confirmedNetwork != core.readGeneration) version = 0
                val body = fields("lease" to lease, "after" to version, "epoch" to (previous?.epoch ?: 0L),
                    "offset" to textBytes, "activityVersion" to previous?.activityVersion,
                    "thoughtVersion" to previous?.thoughtVersion, "planVersion" to previous?.planVersion)
                val snapshot = core.request<Live>(base + "live", body)
                if (writer.lease != lease || closed) return
                val event = if (previous != null && previous.version == snapshot.version) previous else snapshot.merging(previous)
                if (previous?.version != event.version) {
                    val incomingBytes = snapshot.text?.toByteArray()?.size ?: 0
                    textBytes = if (snapshot.append) textBytes + incomingBytes else incomingBytes
                    val now = System.currentTimeMillis()
                    val changed = event.startsNewTurn(previous)
                    val ending = event.phase == "idle" && (previous?.running == true || changed)
                    val interrupted = event.outcome == null && turn.stopping != null && !changed
                    val completed = !interrupted && event.outcome !in listOf("stopped", "failed")
                    if (event.running || ending) awaitingStart = null
                    if (event.running) core.activity.started(sessionID, cursor)
                    else if (ending && writer.waitingItems.all { it.id == writer.delivering || it.failed })
                        core.activity.ended(sessionID, completed, event.text.orEmpty())
                    previews.receive(event, previous, historyPass + 1, interrupted)
                    turn.receive(event, previous, now)
                    if (agent == ProjectAgent.codex) turn.codexProgress.receive(event, previous, SystemClock.elapsedRealtime())
                    live = event
                    if (event.running && event.messageId != null && !event.text.isNullOrEmpty() &&
                        (previous == null || previous.messageId != event.messageId || previous.text != event.text))
                        replyUpdates.tryEmit(false to listOf(Message(event.messageId, "assistant", event.text)))
                    if (ending && event.messageId != null && completed) finishedAt[event.messageId] = now
                    if (changed || ending || event.messageId != previous?.messageId || event.promptMessageId != previous?.promptMessageId ||
                        (event.phase == "idle" && event.text != previous?.text)) requestHistory()
                    revision++
                }
                version = event.version
                confirmedNetwork = core.readGeneration
                streamError = null
                streamDisconnected = false
                if (!sending && !otherAction) {
                    try { if (restoreNextSetting(lease, event)) { version = 0; continue } }
                    catch (e: OrbitFailure) { notice = e.message }
                }
                delay(90)
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (!core.isPaired || writer.lease != lease) return
                if (e is OrbitFailure && e.status == 501) restoreSettings = null
                if (e is OrbitFailure && e.status in listOf(403, 409)) {
                    writeGeneration++
                    setWriter(Writer(if (e.status == 409) "opening" else "loading"))
                    requestHistory()
                    return
                }
                confirmedNetwork = null
                streamDisconnected = e is IOException
                streamError = e.reason() + if (streamDisconnected) "正在恢复实时回复。" else ""
                version = 0
                delay(2000)
            }
        }
    }
    private fun setWriter(next: Writer) {
        writer.outbox.filter { next.receipts?.get(it.id) != null }.forEach { queueCache.remove(it.id) }
        if (writer.lease != next.lease) {
            if (writer.lease != null) commands.detach()
            if (core.nextTurnSettings[sessionID]?.first != next.lease) core.nextTurnSettings.remove(sessionID)
            restoreSettings = next.lease?.let {
                val approval = if (next.outbox.any { commands.isAgyPlan(it.text) }) emptyMap() else preferences.approval
                val initial = initialSettings.take(approval)
                if (initial.isNotEmpty() || core.nextTurnSettings[sessionID] != null) SessionRestore(initial) else null
            }
            queueCache.evictAll()
            live = null
            streamError = null
            streamDisconnected = false
            turn = TurnStatus()
            previews = ReplyBuffer()
            confirmedNetwork = null
            awaitingStart = null
        } else if (awaitingStart != null && !action && (next.state == "ready" || next.outbox.any { it.id == awaitingStart && it.failed }))
            awaitingStart = null
        if (writer.state == "busy" && next.state == "ready" && restoreSettings != null && !configuring) settingsGeneration++
        writerState = next
        if (next.state == "busy" && next.outbox.firstOrNull()?.failed != true && (live == null || !core.modern))
            core.activity.started(sessionID, cursor)
        else if (core.activity.viewing == sessionID && (next.state in listOf("ready", "available") || next.outbox.firstOrNull()?.failed == true))
            core.activity.ended(sessionID, false)
    }

    private suspend fun acquireWriter(forTools: Boolean = false): String {
        writer.lease?.let { return it }
        if (writer.state != "available") fail("对话状态已变化，请稍后重试。")
        openingWriter = true
        try {
            val next = core.request<Writer>(base + "takeover", fields())
            setWriter(next)
            val lease = next.lease ?: fail("正在连接对话，请稍后重试。")
            if (core.modern && (forTools || restoringSettings)) {
                while (true) {
                    val snapshot = core.request<Live>(base + "live", fields("lease" to lease, "after" to 0))
                    try { if (restoreNextSetting(lease, snapshot)) continue }
                    catch (e: OrbitFailure) { if (!forTools) throw e else notice = e.message }
                    if (!snapshot.running) live = snapshot
                    break
                }
            }
            return lease
        } finally {
            openingWriter = false
            writeGeneration++
            requestHistory()
        }
    }
    private fun reportWriteError(error: Exception) {
        notice = when ((error as? OrbitFailure)?.code) {
            "session_occupied" -> { setWriter(Writer("occupied")); null }
            "thread_active_writer" -> "电脑上的 Codex 正在使用此对话，请稍后重试。"
            else -> error.reason()
        }
        requestHistory()
    }
    fun openControls(show: () -> Unit) {
        if (closed || openingWriter) return
        if (writer.lease != null) { show(); return }
        if (!canOpenSettings || action) return
        notice = null
        otherAction = true
        writeTask = core.scope.launch {
            try { acquireWriter(true); if (!closed) show() }
            catch (e: Exception) { reportWriteError(e) }
            finally { otherAction = false }
        }
    }
    suspend fun createSession(projectID: String, values: Map<String, String>): Conversation {
        if (closed) throw CancellationException()
        creation?.let { return it.await() }
        val payload = creationPayload(values, core.hostInfo)
        val task = core.scope.async { core.request<Conversation>("v1/projects/$projectID/sessions", payload.wire().jsonObject) }
        creation = task
        try { return task.await() }
        catch (e: Exception) { if (task.isCancelled) creation = null; throw e }
    }
    fun close() {
        if (closed) return
        closed = true
        creation?.let { task ->
            core.scope.launch { runCatching { task.await() }.getOrNull()?.let { Chat(core, it.id, emptyMap()).close() } }
        }
        if ((writer.lease == null && !sending && !otherAction && !needsCreatedLease) || sessionID in core.closingChats) return
        val task = core.scope.launch(start = CoroutineStart.LAZY) {
            try {
                writeTask?.join()
                commands.awaitWrites()
                if (!core.isPaired) return@launch
                var lease = writer.lease
                if (lease == null && needsCreatedLease)
                    lease = if (core.hostInfo["writerStatus"] == "1") core.request<Writer>(base + "writer").lease
                    else SessionUpdates().read(core, base, "", null).writer.lease
                if (lease != null) core.request<Boolean>(base + "release", fields("lease" to lease,
                    "whenIdle" to true.takeIf { core.hostInfo["releaseWhenIdle"] == "1" }))
            } catch (_: Exception) { /* Older cores reclaim the lease after the idle timeout. */ }
            finally { core.closingChats.remove(sessionID) }
        }
        core.closingChats[sessionID] = task
        task.start()
    }
    suspend fun respond(request: ToolPermission, option: String) {
        val lease = writer.lease ?: return
        if (responding || permissions.none { it.id == request.id } || (option.isNotEmpty() && request.options.none { it.optionId == option })) return
        responding = true
        try {
            core.request<Boolean>(base + "permission", fields("lease" to lease, "id" to request.id, "optionId" to option))
            if (writer.lease != lease) return
            writeGeneration++
            live = live?.let { value -> value.copy(permissions = value.permissions.filterNot { it.id == request.id }) }
            writerState = writer.copy(permissions = writer.permissions.filterNot { it.id == request.id })
            notice = null
        } catch (e: Exception) { notice = e.reason() }
        finally { responding = false }
    }
    fun queuedPreview(item: QueuedMessage) = queueCache.get(item.id)?.images?.firstOrNull()?.data
    fun discardEdit() {
        runCatching { storage.write(editFile, null) }
        queuedEditID = null
        recoveredEdit = null
    }
    private fun restoreDraft(item: Pending, original: String? = null) {
        draft = original ?: item.text
        images = item.images
        files = item.files
        draftIntent = PromptIntent(item)
    }
    fun restore(edit: Pending) {
        restoreDraft(edit)
        discardEdit()
        notice = null
    }
    suspend fun copyDraft(next: Chat) {
        if (hasDraft) {
            next.draft = draft
            next.images = images
            next.files = files
            next.draftIntent = draftIntent
        } else (pending ?: Pending.read(storage, firstFile))?.let { next.restoreDraft(it) }
    }
    fun finishDraftTransfer() {
        if (hasDraft && pending != null) return
        val current = core.pendingRequestIDs[sessionID]
        if (current != null && current != pending?.requestId) return
        clearPending()
        runCatching { storage.write(firstFile, null) }
    }

    suspend fun updateQueue(operation: QueueAction, id: String): Boolean {
        if (action || pending != null || loadingAttachment) return false
        if (writer.waitingItems.none { it.id == id } || writer.delivering == id) {
            notice = "消息已开始投递或已移出队列。"
            requestHistory()
            return false
        }
        val membership = operation in listOf(QueueAction.edit, QueueAction.remove)
        if (membership && sessionID in core.queueEditsInFlight) {
            notice = "上一次队列操作正在确认，请稍后重试。"
            return false
        }
        if (membership) core.queueEditsInFlight.add(sessionID)
        otherAction = true
        var edit: Pending? = null
        try {
            // A recovered disk queue can be visible before a lease exists. Takeover
            // leaves it paused, and the selected row may have changed in the meantime.
            val lease = acquireWriter()
            val item = writer.waitingItems.find { it.id == id }
            if (closed || !core.isPaired || writer.lease != lease || writer.delivering == id || item == null)
                fail("消息状态已更新，请重新确认队列。")
            if (operation == QueueAction.edit) {
                editingQueueID = id
                val restored = queueCache.get(id) ?: QueuedAttachments.load(item, core, base, lease)
                if (writer.lease != lease || writer.delivering == id || writer.outbox.none { it.id == id })
                    fail("消息状态已更新，无法取回。")
                edit = Pending(id, item.text, item.mode, item.settings, restored.images, restored.files)
                queuedEditID = null
                edit.save(storage, editFile)
                if (!core.isPaired) throw CancellationException()
                if (closed || writer.lease != lease || writer.delivering == id || writer.outbox.none { it.id == id })
                    fail("连接已更新，请重新确认队列。")
            }
            val accepted = core.request<Boolean>(base + "outbox", fields("lease" to lease, "id" to id, "action" to operation.command))
            if (!accepted) fail("电脑未确认队列操作。")
            writeGeneration++
            if (writer.lease != lease) {
                if (edit != null) checkEdit = true
                return false
            }
            writerState = writer.copy(outboxVersion = null)
            val remaining = writer.outbox.filterNot { it.id == id }
            when (operation) {
                QueueAction.edit, QueueAction.remove -> {
                    writerState = writer.copy(outbox = remaining)
                    queueCache.remove(id)
                    resolveOutgoing(id, null)
                    if (operation == QueueAction.remove && (queuedEditID == id || recoveredEdit?.requestId == id ||
                        (queuedEditID == null && Pending.read(storage, editFile)?.requestId == id))) discardEdit()
                    if (history.isEmpty() && Pending.read(storage, firstFile)?.requestId == id) runCatching { storage.write(firstFile, null) }
                    if (edit != null) {
                        if (!currentCoroutineContext().isActive || closed) checkEdit = true else restore(edit)
                    }
                }
                QueueAction.sendNow -> if (writer.outbox.any { it.id == id })
                    writerState = writer.copy(outbox = listOf(item.copy(sendNow = true)) + remaining)
                QueueAction.retry -> {
                    core.activity.started(sessionID, cursor)
                    writerState = writer.copy(outbox = writer.outbox.map { if (it.id == id) it.copy(failed = false, settingsFailed = false) else it })
                }
            }
            notice = null
            return true
        } catch (e: Exception) {
            if (edit != null) { checkEdit = true; writeGeneration++ }
            notice = e.reason()
            return false
        } finally {
            if (membership) core.queueEditsInFlight.remove(sessionID)
            otherAction = false
            editingQueueID = null
            requestHistory()
        }
    }

    fun send(requested: ChatSendMode): Boolean {
        if (!canSend || !core.isPaired) return false
        val text = draft.trim()
        if (text.toByteArray().size > 32768) { notice = "请输入不超过 32 KB 的消息。"; return false }
        commands.intercept(text)?.let { return it }
        val mode = if (queueOnly) ChatSendMode.queued else draftIntent?.mode ?: requested
        val selected = draftIntent?.settings?.takeIf { it.isNotEmpty() }
            ?: if (mode == ChatSendMode.queued) writer.settingsForNextPrompt(selections, live?.options.orEmpty()) else null
        // Leave mode resolution to Core. A later prompt inherits a queued /plan
        // unless the user explicitly chose a new mode for that prompt.
        val inheritMode = commands.isAgyPlan(text) ||
            ("mode" !in selections && writer.outbox.any { commands.isAgyPlan(it.text) })
        val settings = if (inheritMode) selected?.minus("mode")?.takeIf { it.isNotEmpty() } else selected
        if (settings != null && core.hostInfo.isNotEmpty() && (!core.chatDelivery || core.hostInfo["queuedSettings"] != "1")) {
            notice = "当前电脑端不支持带新设置排队，请等本轮结束后发送，或更新 Orbit Core。"
            return false
        }
        if (core.pendingRequestIDs[sessionID] != null) {
            notice = "上一条消息还在确认，请稍后重试。"
            return false
        }
        val item = Pending(uuid(), text, mode.value.takeIf { core.chatDelivery || core.hostInfo.isEmpty() }, settings, images, files)
        val original = draft
        pending = item
        draftIntent = null
        draft = ""
        images = emptyList()
        files = emptyList()
        beginSending(item, original)
        return true
    }
    fun retry(id: String) {
        val item = pending ?: return
        if (core.pendingRequestIDs[sessionID]?.let { it != id } == true) return
        if (SlashInput.parse(item.text)?.name == "btw") {
            rejected = true
            notice = "请移除这条旧请求，使用旁问单独发送。"
            return
        }
        if (!action && core.isPaired && writer.allowsSubmission(core.chatDelivery) && id == item.requestId) beginSending(item, null)
    }
    fun discardRejected(id: String) {
        if (rejected && !action && pending?.requestId == id) { clearPending(); notice = null }
    }
    private fun beginSending(item: Pending, original: String?) {
        core.pendingRequestIDs[sessionID] = item.requestId
        sending = true
        rejected = false
        notice = null
        writeTask = core.scope.launch { deliver(item, original) }
    }
    private suspend fun deliver(item: Pending, original: String?) {
        var submitted = false
        val unsaved = core.unsavedPrompts[sessionID]?.requestId == item.requestId
        try {
            val imageIDs = try {
                if (original != null || unsaved || !pendingFile.exists()) item.save(storage, pendingFile)
                withContext(Dispatchers.Default) { item.images.map { it.digest } }
            } catch (e: Exception) {
                currentCoroutineContext().ensureActive()
                if (!core.isPaired || core.pendingRequestIDs[sessionID] != item.requestId) return
                if (!closed && draft.isEmpty() && !hasAttachments && !loadingAttachment) {
                    restoreDraft(item, original)
                    clearPending()
                } else {
                    // The user already typed the next draft or closed the chat.
                    core.unsavedPrompts[sessionID] = item
                    rejected = true
                }
                notice = saveFailure
                return
            }
            if (!core.isPaired || core.pendingRequestIDs[sessionID] != item.requestId) return
            core.unsavedPrompts.remove(sessionID)
            if (core.hostInfo.isEmpty() || original == null) core.refreshHost(true)
            if (original == null && core.hostInfo["writerStatus"] == "1") {
                val status = core.request<Writer>(base + "writer")
                if (!core.isPaired || core.pendingRequestIDs[sessionID] != item.requestId) return
                writeGeneration++
                setWriter(status)
                if (status.hasAccepted(item.requestId)) {
                    resolveOutgoing(item.requestId, status.receipts?.get(item.requestId))
                    clearPending(true)
                    requestHistory()
                    return
                }
            }
            if (item.settings != null && (!core.chatDelivery || core.hostInfo["queuedSettings"] != "1"))
                fail("电脑不支持这条消息的设置，请更新 Orbit Core。")
            val lease = acquireWriter()
            if (writer.lease != lease || !core.isPaired) { requestHistory(); return }
            if ((original != null || unsaved) && !item.settings.isNullOrEmpty()) {
                val options = live?.takeIf { liveConfirmed }?.options
                    ?: core.request<Live>(base + "live", fields("lease" to lease, "after" to 0)).options
                PromptIntent(item).validate(options)
                if (writer.lease != lease || !core.isPaired) { requestHistory(); return }
            }
            val mode = item.mode.takeIf { core.chatDelivery }
            val show = mode != "queue" || (writer.state == "ready" && live?.running != true)
            if (show) {
                if (live?.running != true) { awaitingStart = item.requestId; turn = TurnStatus() }
                if (!commands.isTransient(item.text)) showOutgoing(item.requestId, item.text, imageIDs, item.files.map { it.name })
            }
            val blocks = item.images.map { fields("type" to "image", "mimeType" to it.mimeType, "data" to it.encoded) }
            val body = fields("lease" to lease, "text" to item.text, "requestId" to item.requestId, "mode" to mode,
                "settings" to item.settings, "image" to blocks.singleOrNull(), "images" to blocks.takeIf { it.size > 1 },
                "files" to item.files.takeIf { it.isNotEmpty() }?.map { fields("name" to it.name, "data" to it.encoded) })
            submitted = true
            val ack = core.request<Receipt>(base + "prompts", body)
            if (!core.isPaired || writer.lease != lease || core.pendingRequestIDs[sessionID] != item.requestId) {
                requestHistory()
                return
            }
            ack.messageId?.let { resolveOutgoing(item.requestId, it) }
            if ((!show || commands.isAgyPlan(item.text)) && mode == "queue" && ack.id != null && writer.receipts?.get(ack.id) == null) {
                if (item.images.isNotEmpty() || item.files.isNotEmpty()) {
                    queueCache.put(ack.id, QueuedAttachments(item.images, item.files))
                    if (queueCache.snapshot().size > 24) queueCache.remove(queueCache.snapshot().keys.first())
                }
                if (writer.outbox.none { it.id == ack.id }) writerState = writer.copy(outbox = writer.outbox + QueuedMessage(
                    ack.id, "queue", item.text, ack.image, ack.images, ack.files, settings = item.settings))
            }
            clearPending(true)
            revision++
            writeGeneration++
            writerState = writer.copy(state = "busy", outboxVersion = null)
            core.activity.started(sessionID, cursor)
            requestHistory()
        } catch (e: Exception) {
            awaitingStart = null
            if (!core.isPaired || core.pendingRequestIDs[sessionID] != item.requestId) return
            if (e is OrbitFailure && e.code == "request_withdrawn") {
                resolveOutgoing(item.requestId, null)
                clearPending()
                notice = "这条消息已撤回，未重复发送。"
                requestHistory()
                return
            }
            val safeToEdit = if (submitted) (e as? OrbitFailure)?.status in listOf(400, 413, 429, 507) else original != null || unsaved
            if (!closed && safeToEdit) {
                resolveOutgoing(item.requestId, null)
                if (draft.isEmpty() && !hasAttachments && !loadingAttachment) {
                    restoreDraft(item, original)
                    clearPending()
                } else rejected = true
            }
            if (e !is CancellationException) reportWriteError(e)
        } finally { sending = false }
    }
    suspend fun perform(path: String, body: JsonObject = fields(), configured: (() -> Unit)? = null) {
        val lease = writer.lease ?: return
        if (!core.isPaired || action) return
        if (path == "stop") {
            val id = body["turn"]?.jsonPrimitive?.longOrNull ?: return
            if (id != stoppableTurn) return
            turn.stopping = id
        }
        otherAction = true
        try {
            val accepted = core.request<Boolean>(base + path, JsonObject(body + ("lease" to JsonPrimitive(lease))))
            if (path == "stop") requestHistory()
            if (path == "config") {
                val key = body.getValue("configId").jsonPrimitive.content
                val value = body.getValue("value").jsonPrimitive.content
                if (!accepted) fail("电脑未确认设置，请重试。")
                if (key == "mode") preferences.rememberApproval(value)
                configured?.invoke()
            }
            notice = null
        } catch (e: Exception) {
            if (path == "stop" && writer.lease == lease) turn.stopping = null
            notice = e.reason()
        } finally { otherAction = false }
    }
}
