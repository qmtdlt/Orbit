import SwiftUI
import XCTest
@testable import Orbit

final class ChatTurnTests: XCTestCase {
    func testFirstSendCanRequestAccessButCannotOverrideAnotherDevice() {
        for supportsQueue in [false, true] {
            XCTAssertTrue(Writer(state: "available").allowsSubmission(chatDelivery: supportsQueue))
            for state in ["readOnly", "loading", "occupied", "opening", "ready", "busy"] {
                XCTAssertFalse(Writer(state: state).allowsSubmission(chatDelivery: supportsQueue))
            }
            var owned = Writer(state: "ready")
            owned.lease = "current"
            XCTAssertTrue(owned.allowsSubmission(chatDelivery: supportsQueue))
            owned.state = "busy"
            XCTAssertEqual(owned.allowsSubmission(chatDelivery: supportsQueue), supportsQueue)
        }
    }

    func testOnlyExplicitSettingsPersistAndApprovalIsPairingSpecific() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let origin = try XCTUnwrap(URL(string: "https://mac.example"))
        func preferences(_ agent: ProjectAgent, ticket: String = "first") -> SessionPreferences {
            let host = PairedHost(credentials: Credentials(origin: origin, ticket: ticket))
            return SessionPreferences(host: host, agent: agent, defaults: defaults)
        }
        defaults.set("previous", forKey: "orbit.last.model")
        let prefs = preferences(.codex)
        XCTAssertEqual(prefs.selections, ["model": "previous"])
        prefs.remember("model", value: "preferred")
        prefs.remember("reasoning_effort", value: "high")
        prefs.remember("mode", value: "agent-full-access")
        prefs.remember("fast-mode", value: "on")
        prefs.remember("collaboration_mode", value: "plan")
        XCTAssertEqual(prefs.creationFields, ["model": "preferred", "reasoning_effort": "high"])
        XCTAssertEqual(preferences(.codex).selections, ["model": "preferred", "reasoning_effort": "high", "mode": "agent-full-access"])
        XCTAssertTrue(preferences(.antigravity).selections.isEmpty)
        XCTAssertNil(preferences(.codex, ticket: "second").selections["mode"])
        prefs.remember("mode", value: "workspace-write")
        XCTAssertEqual(preferences(.codex).selections["mode"], "workspace-write")
        prefs.discardApproval()
        XCTAssertNil(preferences(.codex).selections["mode"])
    }

    func testNextPromptSettingsLeaveActiveAndEarlierMessagesAlone() {
        let options = [
            Option(configId: "fast-mode", currentValue: "off", options: []),
            Option(configId: "mode", currentValue: "read-only", options: [])
        ]
        var writer = Writer(state: "busy")
        XCTAssertNil(writer.settingsForNextPrompt([:], options: options))
        XCTAssertNil(writer.settingsForNextPrompt(["fast-mode": "off"], options: options))
        let first = writer.settingsForNextPrompt(["fast-mode": "on"], options: options)
        XCTAssertEqual(first, ["fast-mode": "on", "mode": "read-only"])
        writer.outbox = [QueuedMessage(id: "one", mode: "queue", text: "first", image: nil, settings: first)]
        let next = writer.settingsForNextPrompt(["fast-mode": "off"], options: options)
        XCTAssertEqual(next?["fast-mode"], "off")
        let approval = writer.settingsForNextPrompt(["mode": "workspace-write"], options: options)
        XCTAssertEqual(approval?["mode"], "workspace-write")
        XCTAssertEqual(writer.outbox?.first?.settings, first)
        XCTAssertEqual(options.last?.currentValue, "read-only")
    }

    func testRestoreUsesNewModelChoicesAndChecksActualValues() {
        func option(_ id: String, _ current: String, _ values: [String]) -> Option {
            Option(configId: id, currentValue: current, options: values.map { .init(value: $0, name: $0, description: nil) })
        }
        let saved = ["model": "B", "reasoning_effort": "high", "mode": "agent-full-access"]
        var options = [
            option("mode", "agent", ["agent", "agent-full-access"]),
            option("model", "A", ["A", "B"]),
            option("reasoning_effort", "low", ["low"])
        ]
        var restore = SessionRestore()
        XCTAssertEqual(restore.next(saved, options: options)?.id, "model")
        options[1] = option("model", "B", ["A", "B"])
        options[2] = option("reasoning_effort", "low", ["low", "high"])
        XCTAssertEqual(restore.next(saved, options: options)?.value, "high")
        options[2] = option("reasoning_effort", "high", ["low", "high"])
        XCTAssertEqual(restore.next(saved, options: options)?.id, "mode")
        XCTAssertNil(restore.next(saved, options: options))
        XCTAssertEqual(restore.missing(saved, options: options), ["mode"])
        options[0] = option("mode", "agent-full-access", ["agent", "agent-full-access"])
        var reopened = SessionRestore()
        XCTAssertNil(reopened.next(saved, options: options))
        XCTAssertTrue(reopened.missing(saved, options: options).isEmpty)
        XCTAssertNil(reopened.next(["mode": "unsupported"], options: options))
        XCTAssertNil(reopened.next(saved, options: []))
    }

    @available(iOS 18.0, *)
    func testTranscriptDistanceAccountsForShortContentAndBounce() {
        func metrics(height: CGFloat, offset: CGFloat) -> TranscriptScrollMetrics {
            TranscriptScrollMetrics(ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: offset),
                contentSize: CGSize(width: 390, height: height),
                contentInsets: EdgeInsets(),
                containerSize: CGSize(width: 390, height: 600)))
        }
        XCTAssertFalse(metrics(height: 300, offset: -50).awayFromBottom)
        XCTAssertFalse(metrics(height: 300, offset: -160).awayFromBottom)
        XCTAssertFalse(metrics(height: 1000, offset: 500).awayFromBottom)
        XCTAssertFalse(metrics(height: 1000, offset: 400).needsAlignment)
        XCTAssertFalse(metrics(height: 1000, offset: 321).awayFromBottom)
        XCTAssertTrue(metrics(height: 1000, offset: 320).awayFromBottom)
    }

    func testTranscriptPagesKeepRecentRowsTogetherAcrossHistoryUpdates() {
        let size = TranscriptPages.groupSize
        // Cross page boundaries in both directions as a live row is added,
        // removed, or replaced by a durable history row.
        for count in [0, 1, size, 2 * size - 1, 2 * size, 2 * size + 1, 2 * size, 2 * size - 1, 101] {
            let pages = TranscriptPages(count: count)
            let history = (0..<pages.historyCount).flatMap { pages.history($0) }
            XCTAssertEqual(history + Array(pages.tail), Array(0..<count))
            XCTAssertGreaterThanOrEqual(pages.tail.count, min(size, count))
            XCTAssertLessThan(pages.tail.count, 2 * size)
        }
    }

    private func snapshot(_ phase: String, turn: UInt64? = 1, reply: String? = nil, text: String? = nil,
                          prompt: String? = nil, outcome: String? = nil, elapsed: Int? = nil,
                          steps: [Live.Activity] = []) -> Live {
        Live(permissions: nil, activity: steps, version: 1, activeTurn: phase == "idle" ? nil : turn,
             turnId: turn, elapsedMs: elapsed, outcome: outcome, promptMessageId: prompt, phase: phase,
             messageId: reply, text: text, append: nil, epoch: nil, options: nil, planMode: nil,
             canSetGoal: nil, canListPlugins: nil)
    }

    func testRunningToolsWinOverLatestCompletion() {
        let running = Live.Activity(id: "a", title: "git diff", status: "in_progress", kind: "execute")
        let done = Live.Activity(id: "b", title: "git status", status: "completed", kind: "execute")
        let other = Live.Activity(id: "c", title: "Chat.swift", status: "in_progress", kind: "read")
        let single = ChatProgress.running(snapshot("thinking", steps: [running, done]))
        XCTAssertEqual(single?.title, "正在运行 git diff")
        XCTAssertEqual(single?.animated, true)
        XCTAssertEqual(ChatProgress.running(snapshot("working", steps: [running, other, done]))?.title, "正在执行 2 项操作")
        XCTAssertEqual(ChatProgress.running(snapshot("thinking", steps: [done]))?.title, "正在思考…")
        XCTAssertNil(ChatProgress.running(snapshot("answering", steps: [done])))
        XCTAssertNil(ChatProgress.running(snapshot("answering", reply: "r", text: "正在输出正文")))
        XCTAssertEqual(ChatProgress.running(snapshot("answering", steps: [other]))?.title, "正在读取 Chat.swift")
        XCTAssertNil(ChatProgress.running(snapshot("idle", steps: [running])))
    }

    func testToolSummaryLeavesArgumentsAndPathsInDetails() {
        let command = Live.Activity(id: "a", title: "git diff --name-only\n-- apps/Orbit/Chat.swift", status: "in_progress", kind: "execute")
        XCTAssertEqual(command.summary, "正在运行 git diff")
        XCTAssertEqual(command.caption, "正在运行 git diff --name-only\n-- apps/Orbit/Chat.swift")
        let file = Live.Activity(id: "b", title: #"C:\Sources\Chat.swift"#, status: "in_progress", kind: "edit")
        XCTAssertEqual(file.summary, "正在编辑 Chat.swift")
    }

    func testToolDetailsFollowTheReplyBoundaryWithoutRepeatingDuringStreaming() {
        let done = Live.Activity(id: "a", title: "git diff", status: "completed", kind: "execute", beforeMessageId: "reply")
        let active = Live.Activity(id: "b", title: "Chat.swift", status: "in_progress", kind: "read")
        let rows = [Message(id: "intro", role: "assistant", text: "先看看代码"),
                    Message(id: "reply", role: "assistant", text: "找到原因了")]
        let answer = snapshot("answering", reply: "reply", steps: [done])
        let text = TranscriptProgress(status: ChatProgress.running(answer), live: answer, messages: rows)
        XCTAssertEqual(text.beforeReply["reply"]?.steps, [done])
        XCTAssertNil(text.beforeReply["intro"])
        XCTAssertNil(text.trailing)
        let more = snapshot("working", steps: [done, active])
        let tools = TranscriptProgress(status: ChatProgress.running(more), live: more, messages: rows)
        XCTAssertEqual(tools.beforeReply["reply"]?.steps, [done])
        XCTAssertEqual(tools.trailing?.steps, [active])
        let delayed = TranscriptProgress(status: nil, live: answer, messages: [])
        XCTAssertTrue(delayed.beforeReply.isEmpty)
        XCTAssertEqual(delayed.trailing?.steps, [done])
    }

    func testRapidTurnsAndRepeatedIdle() {
        var status = TurnStatus()
        let now = Date()
        let initial = snapshot("idle", turn: nil)
        status.receive(initial, after: nil, now: now)
        XCTAssertNil(status.completion)
        let done = snapshot("idle", outcome: "completed", elapsed: 720)
        status.receive(done, after: initial, now: now)
        XCTAssertEqual(status.completion?.title, "已完成 · 用时不足 1 秒")
        status.receive(done, after: done, now: now.addingTimeInterval(10))
        XCTAssertEqual(status.completion?.animated, false)
        let next = snapshot("idle", turn: 2, outcome: "stopped", elapsed: 32500)
        status.receive(next, after: done, now: now)
        XCTAssertEqual(status.completion?.title, "已停止 · 用时 32 秒")
        status.receive(snapshot("working", turn: 3), after: next, now: now)
        XCTAssertNil(status.completion)
    }

    func testUnconfirmedTextSurvivesMessageSwitchAndHistoryLag() {
        let a = snapshot("answering", reply: "a", text: "进度")
        let b = snapshot("answering", reply: "b", text: "完整回复")
        let done = snapshot("idle", reply: "b", text: "完整回复", outcome: "completed")
        var buffer = ReplyBuffer()
        buffer.receive(a, after: nil, generation: 1, stopping: false)
        buffer.receive(b, after: a, generation: 2, stopping: false)
        var rows: [Message] = []
        buffer.overlay(on: &rows) { _ in false }
        XCTAssertEqual(rows.map(\.text), ["进度", "完整回复"])
        buffer.receive(done, after: b, generation: 3, stopping: false)
        let saved = [rows[0], Message(id: "b", role: "assistant", text: "完整")]
        buffer.reconcile(with: saved, generation: 2)
        buffer.reconcile(with: saved, generation: 3)
        var visible = saved
        buffer.overlay(on: &visible) { _ in false }
        XCTAssertEqual(visible, rows)
        XCTAssertEqual(saved.last?.text, "完整")
        buffer.reconcile(with: rows, generation: 4)
        XCTAssertFalse(buffer.awaitingHistory)
        buffer.overlay(on: &rows) { _ in false }
        XCTAssertEqual(rows.map(\.id), ["a", "b"])
    }

    func testUnpersistedInterruptionAndIdleReplayAreDiscarded() {
        let part = snapshot("answering", reply: "partial", text: "未保存")
        let idle = snapshot("idle", reply: "partial", text: "未保存", outcome: "stopped")
        var buffer = ReplyBuffer()
        buffer.receive(part, after: nil, generation: 1, stopping: false)
        buffer.receive(idle, after: part, generation: 2, stopping: true)
        buffer.receive(idle, after: nil, generation: 3, stopping: false)
        var rows: [Message] = []
        buffer.overlay(on: &rows) { _ in false }
        XCTAssertTrue(rows.isEmpty)
        buffer.receive(part, after: nil, generation: 4, stopping: false)
        buffer.receive(snapshot("idle"), after: part, generation: 5, stopping: false)
        buffer.reconcile(with: [], generation: 5)
        buffer.reconcile(with: [], generation: 6)
        buffer.overlay(on: &rows) { _ in false }
        XCTAssertTrue(rows.isEmpty)
    }

    func testQueuedReplyWaitsForQuestionUnlessAlreadyShownLocally() {
        let event = snapshot("answering", reply: "b", text: "回答", prompt: "q")
        var buffer = ReplyBuffer()
        buffer.receive(event, after: nil, generation: 1, stopping: false)
        var rows: [Message] = []
        buffer.overlay(on: &rows) { _ in false }
        XCTAssertTrue(rows.isEmpty)
        buffer.overlay(on: &rows) { $0 == "q" }
        XCTAssertEqual(rows.map(\.id), ["b"])
        rows = [Message(id: "q", role: "user", text: "提问")]
        buffer.overlay(on: &rows) { _ in false }
        XCTAssertEqual(rows.map(\.id), ["q", "b"])
    }

    func testThoughtAndPlanPreviewWhileRunningAndAttachToReplyWhenDone() {
        let done = Live.Activity(id: "a", title: "Read antigravity.go", status: "completed", kind: "read", beforeMessageId: "reply")
        let plan = [Live.PlanStep(content: "检查流式状态", status: "in_progress")]
        var thinking = snapshot("thinking", steps: [done])
        thinking.thought = "**检查流式状态**\n\n正在核对 Antigravity 的更新事件。"
        thinking.plan = plan
        let running = TranscriptProgress(status: ChatProgress.running(thinking), live: thinking, messages: [], showLiveSteps: true)
        XCTAssertEqual(running.trailing?.title, "正在思考…")
        XCTAssertTrue(running.trailing?.hasLivePreview == true)
        XCTAssertEqual(running.trailing?.thoughtSnippet?.heading, "检查流式状态")
        XCTAssertEqual(running.trailing?.thoughtSnippet?.body, "正在核对 Antigravity 的更新事件。")
        XCTAssertEqual(running.trailing?.plan, plan)

        var idle = snapshot("idle", reply: "reply", outcome: "completed", elapsed: 5000, steps: [done])
        idle.thought = thinking.thought
        idle.plan = plan
        let rows = [Message(id: "reply", role: "assistant", text: "已完成检查")]
        let finished = TranscriptProgress(status: ChatProgress(title: "已完成 · 用时 5 秒", icon: "checkmark.circle"), live: idle, messages: rows, showLiveSteps: true)
        XCTAssertEqual(finished.beforeReply["reply"]?.thought, thinking.thought)
        XCTAssertEqual(finished.beforeReply["reply"]?.plan, plan)
        XCTAssertEqual(finished.beforeReply["reply"]?.steps, [done])
        XCTAssertFalse(finished.trailing?.hasDetails == true)

        var thoughtOnly = snapshot("idle", reply: "reply", outcome: "completed", elapsed: 2000)
        thoughtOnly.thought = "直接给出分析结论。"
        let noTools = TranscriptProgress(status: ChatProgress(title: "已完成 · 用时 2 秒", icon: "checkmark.circle"), live: thoughtOnly, messages: rows, showLiveSteps: true)
        XCTAssertEqual(noTools.beforeReply["reply"]?.title, "思考过程")
        XCTAssertEqual(noTools.beforeReply["reply"]?.thought, "直接给出分析结论。")
    }
}
