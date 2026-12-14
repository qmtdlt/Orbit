package com.qmtdlt.orbit

import org.junit.Assert.*
import org.junit.Test

class ChatTurnTest {
    @Test fun sendRequiresAvailabilityOrAnOwnedLease() {
        for (queue in listOf(false, true)) {
            assertTrue(Writer("available").allowsSubmission(queue))
            for (state in listOf("loading", "ready", "busy", "held", "closed"))
                assertFalse(Writer(state).allowsSubmission(queue))
            assertTrue(Writer("ready", "mine").allowsSubmission(queue))
            assertEquals(queue, Writer("busy", "mine").allowsSubmission(queue))
        }
    }

    @Test fun nextPromptDoesNotMutateAnEarlierMessage() {
        val options = listOf(Option("fast-mode", "off"), Option("mode", "read-only"))
        val writer = Writer("busy", "mine")
        assertNull(writer.settingsForNextPrompt(mapOf("fast-mode" to "off"), options))
        val first = writer.settingsForNextPrompt(mapOf("fast-mode" to "on"), options)
        assertEquals(mapOf("fast-mode" to "on", "mode" to "read-only"), first)
        val queued = writer.copy(outbox = listOf(QueuedMessage("a", "queue", settings = first)))
        assertEquals("off", queued.settingsForNextPrompt(mapOf("fast-mode" to "off"), options)?.get("fast-mode"))
        assertEquals("on", queued.outbox.first().settings?.get("fast-mode"))
        assertEquals("read-only", options.last().currentValue)
    }

    @Test fun changedModelCanUnlockPreviouslyUnavailableChoices() {
        val restore = SessionRestore()
        val settings = mapOf("model" to "new", "reasoning_effort" to "high", "mode" to "workspace-write")
        val model = Option("model", "old", listOf(Option.Choice("new", "新模型")))
        assertEquals("model" to "new", restore.next(settings, listOf(model)))
        val choices = listOf(model.copy(currentValue = "new"),
            Option("reasoning_effort", "low", listOf(Option.Choice("high", "高"))), Option("mode", "read-only"))
        assertEquals("reasoning_effort" to "high", restore.next(settings, choices))
        assertNull(restore.next(settings, choices))
        val updated = choices.map { if (it.id == "reasoning_effort") it.copy(currentValue = "high") else it }
        assertEquals(listOf("mode"), restore.missing(settings, updated))
    }

    @Test fun onlyChangedConversationChoicesBecomeNewSessionDefaults() {
        val options = listOf(Option("model", "B"), Option("reasoning_effort", "low"),
            Option("fast-mode", "off"), Option("mode", "read-only"))
        assertNull(options.newSessionSelection("model", "B"))
        assertNull(options.newSessionSelection("mode", "agent"))
        assertEquals(mapOf("model" to "B", "reasoning_effort" to "low", "fast-mode" to "on"),
            options.newSessionSelection("fast-mode", "on"))
        assertEquals(mapOf("model" to "B", "reasoning_effort" to "high"),
            options.take(2).newSessionSelection("reasoning_effort", "high"))
        assertEquals("low", options[1].currentValue)
    }

    @Test fun sessionCreationSendsOnlyDefaultsSupportedByThisCore() {
        val request = mapOf("requestId" to "new", "model" to "A", "reasoning_effort" to "high", "fast-mode" to "on")
        val capabilities = mapOf("sessionDefaults" to "1", "sessionFastMode" to "1")
        assertEquals(request, creationPayload(request + ("mode" to "agent"), capabilities))
        assertEquals(request - "fast-mode", creationPayload(request, capabilities - "sessionFastMode"))
        assertEquals(mapOf("requestId" to "new"), creationPayload(request, emptyMap()))
    }

    @Test fun historicalOrReconnectedChatsOnlyReceiveThePairedApproval() {
        val approval = mapOf("mode" to "read-only")
        val defaults = mapOf("model" to "A", "reasoning_effort" to "high", "fast-mode" to "on")
        val created = InitialSessionSettings(defaults + ("requestId" to "new"))
        assertEquals(defaults + approval, created.take(approval))
        assertEquals(approval, created.take(approval))
        assertEquals(approval, InitialSessionSettings(null).take(approval))
        assertTrue(InitialSessionSettings(null).take(emptyMap()).isEmpty())
    }

    @Test fun historyPagesKeepTheLastGroupTogether() {
        for (count in 0..140) {
            val pages = TranscriptPages(count)
            val history = (0 until pages.historyCount).flatMap { pages.history(it) }
            assertEquals((0 until count).toList(), history + pages.tail)
            assertTrue(pages.tail.count() in minOf(6, count)..11)
        }
    }

    @Test fun runningActionsWinOverEarlierCompletions() {
        val command = Live.Activity("a", "git diff --name-only\n-- Chat.swift", "in_progress", "execute")
        val file = Live.Activity("b", "Read /work/Chat.swift", "in_progress", "read")
        val done = file.copy(id = "c", status = "completed")
        val live = Live(1, "working", activity = listOf(command, done))
        assertEquals("正在运行 git diff", ChatProgress.running(live)?.title)
        assertTrue(command.caption.contains("--name-only"))
        assertEquals("正在读取 Chat.swift", file.summary)
        assertEquals("正在执行 2 项操作", ChatProgress.running(live.copy(activity = listOf(command, file, done)))?.title)
        assertNull(ChatProgress.running(live.copy(phase = "idle")))
    }

    @Test fun stepsAndThoughtAttachToOnlyTheMatchingReply() {
        val step = Live.Activity("step", "git status", "completed", "execute", "answer")
        val snapshot = Live(2, "answering", activity = listOf(step), messageId = "answer",
            thought = "**检查**\n\n核对状态", plan = listOf(Live.PlanStep("检查", "completed")))
        val delayed = TranscriptProgress(null, snapshot, emptyList())
        assertEquals(listOf(step), delayed.trailing?.steps)
        val progress = TranscriptProgress(null, snapshot, listOf(Message("answer", "assistant", "完成")))
        assertNull(progress.trailing)
        assertEquals(listOf(step), progress.beforeReply["answer"]?.steps)
        assertEquals("检查", progress.beforeReply["answer"]?.thoughtSnippet?.heading)
        assertEquals("核对状态", progress.beforeReply["answer"]?.thoughtSnippet?.body)
    }

    @Test fun deltaKeepsOnlyUnchangedVersions() {
        val first = Live(1, "answering", text = "上", thought = "思考", thoughtVersion = 3, activityVersion = 5,
            activity = listOf(Live.Activity("a", "Read x", "completed")))
        val second = Live(2, "answering", text = "下", append = true, thoughtVersion = 3, activityVersion = 6).merging(first)
        assertEquals("上下", second.text)
        assertEquals("思考", second.thought)
        assertNull(second.activity)
    }

    @Test fun queuedReplyWaitsForItsQuestionAndDoesNotDuplicateHistory() {
        val buffer = ReplyBuffer()
        val preview = Live(1, "answering", promptMessageId = "q", messageId = "a", text = "完整回复")
        buffer.receive(preview, null, 0, false)
        val rows = mutableListOf<Message>()
        buffer.overlay(rows) { false }
        assertTrue(rows.isEmpty())
        buffer.overlay(rows) { it == "q" }
        assertEquals(listOf("a"), rows.map { it.id })
        val saved = listOf(Message("q", "user", "问题"), Message("a", "assistant", "完整"))
        val visible = saved.toMutableList()
        buffer.overlay(visible) { false }
        assertEquals(listOf("问题", "完整回复"), visible.map { it.text })
        assertEquals("完整", saved.last().text)
        buffer.receive(preview.copy(phase = "idle", outcome = "completed"), preview, 0, false)
        assertTrue(buffer.awaitingHistory)
        buffer.reconcile(visible, 1)
        assertFalse(buffer.awaitingHistory)
    }

    @Test fun stoppedPreviewIsDiscardedEvenOnIdleReplay() {
        val buffer = ReplyBuffer()
        val active = Live(1, "answering", turnId = 1, messageId = "a", text = "部分回复")
        val idle = active.copy(version = 2, phase = "idle", outcome = "stopped")
        buffer.receive(active, null, 0, false)
        buffer.receive(idle, active, 1, true)
        buffer.receive(idle, idle, 2, false)
        val rows = mutableListOf<Message>()
        buffer.overlay(rows) { true }
        assertTrue(rows.isEmpty())
    }

    @Test fun changingFenceOrRestartingAStreamReplacesPartialOutput() {
        val parser = AnswerParser()
        parser.render("说明\n```ko", true)
        val result = parser.render("说明\n```kotlin\nval a = 1\n```", true)
        assertEquals(AnswerPart.Code("kotlin", "val a = 1"), result.last())
        assertEquals(listOf(AnswerPart.Prose("改写")), parser.render("改写", false))
    }
}
