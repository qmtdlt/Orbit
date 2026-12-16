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

    private fun codex(live: Live) = ChatProgress.running(live, ProjectAgent.codex) as CodexProgress
    private fun antigravity(live: Live) = ChatProgress.running(live, ProjectAgent.antigravity) as ChatProgress?

    @Test fun antigravitySummarizesActiveToolsAheadOfCompletedOnes() {
        val command = Live.Activity("a", "git diff --name-only\n-- Chat.swift", "in_progress", "execute")
        val file = Live.Activity("b", "Read /work/Chat.swift", "in_progress", "read")
        val done = file.copy(id = "c", status = "completed")
        val live = Live(1, "working", activity = listOf(command, done))
        assertEquals("正在运行 git diff", antigravity(live)?.title)
        assertTrue(command.caption.contains("--name-only"))
        assertEquals("正在读取 Chat.swift", file.summary)
        assertEquals("正在执行 2 项操作", antigravity(live.copy(activity = listOf(command, file, done)))?.title)
        assertNull(antigravity(live.copy(phase = "idle")))
    }

    @Test fun antigravityPreviewsCurrentStepsAndHidesTheRowDuringReplies() {
        val previous = Live.Activity("first", "git status", "completed", "execute", "answer")
        val current = Live.Activity("next", "Read file", "completed", "read")
        val snapshot = Live(2, "working", activity = listOf(previous, current), messageId = "answer",
            thought = "**检查**\n\n核对状态", plan = listOf(Live.PlanStep("检查", "in_progress")))
        val progress = requireNotNull(antigravity(snapshot))
        assertEquals(listOf(current), progress.steps)
        assertTrue(progress.hasLivePreview)
        assertEquals("检查", progress.thoughtSnippet?.heading)
        assertEquals("核对状态", progress.thoughtSnippet?.body)
        assertEquals(snapshot.plan, progress.plan)
        assertNull(antigravity(snapshot.copy(phase = "answering")))
    }

    @Test fun codexShowsShortToolsImmediatelyAndTracksTheCurrentPhase() {
        val waiting = Live(1, "working", turnId = 1)
        assertEquals(CodexProgress.Phase.Working, codex(waiting).phase)
        val command = Live.Activity("a", "git diff\n--name-only", "in_progress", "execute")
        val active = codex(waiting.copy(activity = listOf(command)))
        assertNull(active.phase)
        assertNull(active.details)
        assertEquals("正在运行 git diff --name-only", active.steps.single().codexCaption)
        assertEquals("正在运行 git diff\n--name-only", active.steps.single().codexDetail)
        val done = command.copy(status = "completed")
        val thinking = waiting.copy(phase = "thinking", activity = listOf(done))
        assertEquals(CodexProgress.Phase.Thinking, codex(thinking).phase)
        assertEquals("已运行 git diff --name-only", codex(thinking).steps.single().codexCaption)
        val replying = thinking.copy(phase = "answering", messageId = "r", text = "收到")
        assertNull(codex(replying).phase)
        assertNull(ChatProgress.running(replying.copy(phase = "idle"), ProjectAgent.codex))
        assertTrue(codex(Live(2, "thinking", turnId = 2)).steps.isEmpty())
    }

    @Test fun codexKeepsParallelStepsAndPlanWithoutRepeatingTheHeadline() {
        val search = Live.Activity("a", "rg -n clock", "in_progress", "execute")
        val read = Live.Activity("b", "Read /work/Chat.kt", "in_progress", "read")
        val plan = listOf(Live.PlanStep("定位文件", "completed"), Live.PlanStep("检查代码", "in_progress"))
        val live = Live(1, "thinking", activity = listOf(search, read), plan = plan)
        val progress = codex(live)
        assertEquals(listOf(search, read), progress.groupedSteps(emptyList())[null])
        assertEquals(listOf("search", "reading"), progress.steps.map { it.motionId })
        assertEquals("正在读取 /work/Chat.kt", read.codexCaption)
        assertEquals("已读取 /work/Chat.kt", read.copy(status = "completed").codexCaption)
        assertEquals("已读取 /work/Chat.kt", read.copy(status = "completed").codexDetail)
        val details = requireNotNull(progress.details)
        assertEquals("执行计划（1/2）", details.title)
        assertEquals(plan, details.plan)
        assertTrue(details.steps.isEmpty())
        assertNull(progress.phase)
        for (status in listOf("pending", "paused")) {
            val waiting = live.copy(activity = listOf(search.copy(status = status)))
            assertNull(codex(waiting).phase)
            assertEquals(status, codex(waiting).steps.single().status)
        }
        assertEquals(CodexProgress.Phase.Compacting, codex(live.copy(compaction = "in_progress")).phase)
        val planOnly = codex(live.copy(phase = "answering", activity = null))
        assertTrue(planOnly.groupedSteps(emptyList()).isEmpty())
        assertEquals(plan, planOnly.details?.plan)
    }

    @Test fun codexGroupsToolsBeforeAssistantRepliesAcrossHistoryAndTailPages() {
        val messages = List(12) { Message("m$it", if (it % 2 == 0) "user" else "assistant", "正文") }
        val pages = TranscriptPages(messages.size)
        val earlier = messages[pages.history(0).last].id
        val later = messages[pages.tail.last].id
        val first = Live.Activity("a", "git status", "completed", "execute", earlier)
        val second = Live.Activity("b", "git diff", "failed", "execute", earlier)
        val third = Live.Activity("c", "Read file", "cancelled", "read", later)
        val userAnchor = first.copy(id = "d", beforeMessageId = messages.first().id)
        val active = Live.Activity("e", "git log", "in_progress", "execute")
        val steps = listOf(first, second, third, userAnchor, active)
        val groups = codex(Live(1, "working", activity = steps)).groupedSteps(messages)
        assertEquals(mapOf(earlier to listOf(first, second), later to listOf(third), null to listOf(userAnchor, active)), groups)
    }

    @Test fun missingReplyKeepsToolsInTheTailUntilItsPreviewOrHistoryAppears() {
        val step = Live.Activity("a", "git diff", "completed", "execute", "r")
        val live = Live(1, "answering", activity = listOf(step), promptMessageId = "q", messageId = "r", text = "结果")
        val progress = codex(live)
        val buffer = ReplyBuffer().apply { receive(live, null, 0, false) }
        val rows = mutableListOf<Message>()
        buffer.overlay(rows) { false }
        assertEquals(mapOf(null to listOf(step)), progress.groupedSteps(rows))
        rows.add(Message("q", "user", "检查"))
        buffer.overlay(rows) { false }
        val expected = mapOf("r" to listOf(step))
        assertEquals(expected, progress.groupedSteps(rows))
        val saved = listOf(rows.first(), Message("r", "assistant", "结果已保存"))
        buffer.reconcile(saved, 1)
        assertEquals(expected, progress.groupedSteps(saved))
    }

    @Test fun completedTurnCollectsEveryStepAndKeepsTheResultAndDuration() {
        val steps = listOf(
            Live.Activity("a", "Read file", "completed", "read", "first"),
            Live.Activity("b", "git status", "completed", "execute", "second"),
            Live.Activity("c", "Read file", "completed", "read")
        )
        val working = Live(1, "working", turnId = 7, activity = steps, thought = "检查",
            plan = listOf(Live.PlanStep("检查", "completed")))
        val idle = working.copy(version = 2, phase = "idle", elapsedMs = 3250)
        for ((event, title) in listOf(
            idle.copy(outcome = "completed") to "已完成",
            idle.copy(outcome = "failed") to "执行失败",
            idle.copy(outcome = "stopped") to "已停止",
            idle.copy(compaction = "cancelled") to "已取消压缩",
            idle to "本轮已结束"
        )) {
            val turn = TurnStatus().apply { receive(event, working, 4000) }
            val progress = requireNotNull(ChatProgress.finished(event, turn.completion))
            assertEquals("$title · 3 项操作 · 用时 3 秒", progress.title)
            assertEquals(steps, progress.steps)
            assertEquals(event.thought, progress.thought)
            assertEquals(event.plan, progress.plan)
            assertTrue(progress.hasDetails)
            assertFalse(progress.hasLivePreview)
            assertFalse(progress.live)
            assertNull(progress.motionId)
            val agy = requireNotNull(ChatProgress.finished(event, turn.completion, ProjectAgent.antigravity))
            assertEquals("$title · 用时 3 秒", agy.title)
            assertEquals(turn.completion?.motionId, agy.motionId)
            assertEquals(steps, agy.steps)
        }
    }

    @Test fun codexSummaryUsesLocalDurationWhenTheHostOmitsIt() {
        val before = Live(1, "idle", turnId = 1)
        val working = Live(2, "working", turnId = 2)
        val idle = Live(3, "idle", turnId = 2, outcome = "completed",
            activity = listOf(Live.Activity("a", "git diff", "completed", "execute")))
        val turn = TurnStatus()
        turn.receive(working, before, 1000)
        turn.receive(idle, working, 3550)
        assertEquals("已完成 · 1 项操作 · 用时 2 秒", ChatProgress.finished(idle, turn.completion)?.title)
        assertEquals("已完成 · 用时 2 秒", ChatProgress.finished(idle.copy(activity = null), turn.completion)?.title)
    }

    @Test fun idleDetailsWithoutAResultUseANeutralSummary() {
        val idle = Live(1, "idle", turnId = 3, elapsedMs = 600)
        assertNull(ChatProgress.finished(idle, null))
        assertNull(ChatProgress.finished(idle.copy(thought = "  "), null))
        assertEquals("本轮已结束 · 用时不足 1 秒", ChatProgress.finished(idle.copy(thought = "检查"), null)?.title)
        val plan = listOf(Live.PlanStep("检查", "completed"))
        assertEquals(plan, ChatProgress.finished(idle.copy(plan = plan), null)?.plan)
        val steps = listOf(Live.Activity("a", "Read file", "completed", "read", "answer"))
        val progress = requireNotNull(ChatProgress.finished(idle.copy(activity = steps), null))
        assertEquals(steps, progress.steps)
        assertEquals("本轮已结束 · 1 项操作 · 用时不足 1 秒", progress.title)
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
