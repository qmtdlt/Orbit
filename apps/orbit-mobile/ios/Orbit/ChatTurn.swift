import Foundation

extension Live {
    var running: Bool {
        phase != "idle" && (activeTurn != nil || ["working", "thinking", "answering"].contains(phase))
    }

    var turn: UInt64? { turnId ?? activeTurn }

    func startsNewTurn(after previous: Live?) -> Bool {
        if let previous, let turn, previous.turn != turn,
           previous.turn != nil || !previous.running { return true }
        // Older hosts only expose activeTurn while running. A short answer
        // can move straight from an idle snapshot to another idle snapshot.
        if turnId == nil, phase == "idle", previous?.phase == "idle",
           let messageId, messageId != previous?.messageId { return true }
        return running && previous?.running != true
    }
}

// Both agents use the same artwork IDs. Plan checks play alongside the current action.
enum CodexMotion: String {
    case thinking, tools, search, reading, editing, fetch, parallel, compact, working
    case send, sync, reconnect, waitHost, pending, paused, stopping
    case done, failed, stopped, ended, cancelled
    case plan, planFirst, planNext, planDone

    static func checklist(completed: Int, total: Int) -> Self {
        if completed == 0 { return .plan }
        if completed == total { return .planDone }
        return completed == 1 ? .planFirst : .planNext
    }
}

extension Live.Activity {
    // The collapsed row describes the action. Command arguments, paths and
    // line breaks stay available in the expanded public tool title.
    var summary: String { presentation.title }

    var presentation: (title: String, motion: CodexMotion) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case "read", "edit":
            var path = name.replacingOccurrences(of: "\\", with: "/")
            for prefix in ["Read ", "Edit ", "Reading ", "Editing "] where path.hasPrefix(prefix) {
                path.removeFirst(prefix.count)
                break
            }
            let file = (path as NSString).lastPathComponent
            return (verb + " " + (file.isEmpty ? "文件" : file), kind == "read" ? .reading : .editing)
        case "execute":
            let words = name.split(whereSeparator: \.isWhitespace)
            guard let first = words.first else { return (verb + "命令", .tools) }
            let command = (String(first) as NSString).lastPathComponent
            if status == "in_progress" {
                if command == "rg" || command == "grep" { return ("正在搜索…", .search) }
                if command == "cat", let argument = words.dropFirst().first, !argument.hasPrefix("-") {
                    let path = String(argument).trimmingCharacters(in: CharacterSet(charactersIn: "'\";"))
                    let file = (path as NSString).lastPathComponent
                    if !file.isEmpty { return ("正在读取 " + file, .reading) }
                }
            }
            if command == "git", words.count > 1, words[1].allSatisfy({ $0.isLetter || $0 == "-" }), !words[1].hasPrefix("-") {
                return (verb + " git " + words[1], .tools)
            }
            if ["cd", "sh", "zsh", "bash", "cmd", "powershell", "pwsh", "env"].contains(command.lowercased())
                || !command.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) {
                return (verb + "命令", .tools)
            }
            return (verb + " " + command, .tools)
        case "search":
            // Codex ACP groups Open page, Find in page and Web search under one kind.
            let opening = name == "Open page" || name.hasPrefix("Open page: ")
            return (status == "in_progress" ? "正在搜索…" : verb + "搜索", opening ? .fetch : .search)
        case "fetch": return (verb + "网页内容", .fetch)
        default:
            let motion: CodexMotion = kind == "think" ? .thinking : .tools
            if let firstLine = name.split(whereSeparator: \.isNewline).first, !firstLine.isEmpty {
                let brief = firstLine.count > 32 ? String(firstLine.prefix(32)) + "…" : String(firstLine)
                return (verb.isEmpty ? brief : verb + " " + brief, motion)
            }
            return (verb + "操作", motion)
        }
    }
}

struct ChatProgress: Equatable {
    struct ThoughtSnippet: Equatable {
        let heading: String?
        let body: String
    }

    let title: String
    let icon: String
    var motion: CodexMotion? = nil
    var animated = false
    var live = false
    var steps: [Live.Activity] = []
    var thought: String? = nil
    var plan: [Live.PlanStep] = []
    var showLiveSteps = false

    var hasDetails: Bool {
        !steps.isEmpty || !(thought?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) || !plan.isEmpty
    }

    var hasLivePreview: Bool {
        live && (
            !(thought?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !plan.isEmpty
            || (showLiveSteps && !steps.isEmpty)
        )
    }

    var thoughtSnippet: ThoughtSnippet? {
        guard let raw = thought?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let paragraphs = raw.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = paragraphs.last else { return nil }
        let lines = last.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        if first.hasPrefix("**"), first.hasSuffix("**"), first.count > 4 {
            let heading = String(first.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            let rest = lines.dropFirst().joined(separator: "\n")
            return ThoughtSnippet(heading: heading, body: rest)
        }
        var heading: String?
        if paragraphs.count >= 2 {
            let prev = paragraphs[paragraphs.count - 2]
            if prev.hasPrefix("**"), prev.hasSuffix("**"), prev.count > 4, !prev.contains("\n") {
                heading = String(prev.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            }
        }
        return ThoughtSnippet(heading: heading, body: lines.suffix(4).joined(separator: "\n"))
    }

    enum ReplyDisplay { case processing, streaming, hidden }

    static func running(_ live: Live, reply: ReplyDisplay = .processing) -> Self? {
        guard live.running else { return nil }
        // Older groups stay in the turn snapshot for the final disclosure.
        let steps = (live.activity ?? []).filter { $0.beforeMessageId == nil }
        let trimmedThought = live.thought?.trimmingCharacters(in: .whitespacesAndNewlines)
        let thought = (trimmedThought?.isEmpty == false) ? trimmedThought : nil
        let plan = live.plan ?? []
        if live.compaction == "in_progress" {
            return Self(title: "正在压缩上下文…", icon: ChatCommand.compact.icon, motion: .compact, animated: true,
                        live: true, steps: steps, thought: thought, plan: plan)
        }
        let active = steps.filter { $0.status == "in_progress" }
        if active.count > 1 {
            return Self(title: "正在执行 \(active.count) 项操作", icon: "square.stack.3d.up", motion: .parallel, animated: true, live: true, steps: steps, thought: thought, plan: plan)
        }
        if let step = active.first {
            let action = step.presentation
            return Self(title: action.title, icon: step.icon, motion: action.motion, animated: true, live: true, steps: steps, thought: thought, plan: plan)
        }
        if let waiting = steps.last(where: { $0.status == "paused" || $0.status == "pending" }) {
            return Self(title: waiting.summary, icon: "clock", motion: waiting.status == "paused" ? .paused : .pending,
                        live: true, steps: steps, thought: thought, plan: plan)
        }
        switch live.phase {
        case "thinking": return Self(title: "正在思考…", icon: "sparkles", motion: .thinking, animated: true, live: true, steps: steps, thought: thought, plan: plan)
        case "answering" where reply == .hidden: return nil
        case "answering" where reply == .streaming:
            return Self(title: "正在回复…", icon: "text.bubble", motion: .working, animated: true,
                        live: true, steps: steps, thought: thought, plan: plan)
        default: return Self(title: "正在处理…", icon: "gearshape", motion: .working, animated: true, live: true, steps: steps, thought: thought, plan: plan)
        }
    }
}

// Only pace the collapsed Codex headline. The disclosure always reflects
// the latest snapshot, including operations completed between two polls.
struct CodexProgressTiming {
    typealias Instant = ContinuousClock.Instant
    private static let dwell: Duration = .seconds(2)
    private var shown: ChatProgress?
    private var holdUntil: Instant?
    private var replyUntil: Instant?
    private var toolReady: Instant?
    private var recent: Live.Activity?
    private(set) var deadline: Instant?

    mutating func receive(_ event: Live, after previous: Live?, now: Instant) {
        let newTurn = event.startsNewTurn(after: previous)
        if newTurn || !event.running { self = Self() }
        guard event.running else { return }
        let steps = event.activity ?? []
        if event.phase != "answering" {
            replyUntil = nil
        } else if previous != nil, let text = event.text, !text.isEmpty,
                  event.messageId != previous?.messageId || text != previous?.text {
            replyUntil = now + Self.dwell
        }
        if !newTurn, steps != previous?.activity {
            let finished = Set((previous?.activity ?? []).filter(Self.finished).map(\.id))
            if let last = steps.last(where: { Self.finished($0) && !finished.contains($0.id) }) {
                recent = last
            }
        }
        if steps.contains(where: { $0.status == "in_progress" }) {
            // Let a very short command finish before announcing it.
            if toolReady == nil { toolReady = newTurn ? now : now + .milliseconds(200) }
        } else {
            toolReady = nil
        }
        advance(event, now: now)
    }

    private static func finished(_ step: Live.Activity) -> Bool {
        ["completed", "failed", "cancelled"].contains(step.status)
    }

    mutating func advance(_ event: Live, now: Instant) {
        let streaming = replyUntil.map { now < $0 } ?? false
        guard var next = ChatProgress.running(event, reply: streaming ? .streaming : .processing) else {
            self = Self()
            return
        }
        let urgent = next.motion == .pending || next.motion == .paused || next.motion == .compact
        if urgent {
            shown = next
            holdUntil = nil
            recent = nil
            deadline = nil
            return
        }
        if let holdUntil, now < holdUntil {
            deadline = holdUntil
            return
        }
        if let toolReady, now < toolReady {
            deadline = toolReady
            return
        }
        let completion = toolReady == nil ? recent : nil
        if let step = completion {
            next = ChatProgress(title: step.summary, icon: step.icon, motion: .working, animated: true, live: true)
        }
        recent = nil
        if next.title != shown?.title || completion != nil {
            holdUntil = now + Self.dwell
        }
        shown = next
        // Wake once even when no further ACP events arrive. Text deltas
        // extend replyUntil without starting a new timer for every token.
        if let holdUntil, now < holdUntil {
            deadline = holdUntil
        } else if let replyUntil, now < replyUntil {
            if (deadline ?? now) <= now { deadline = replyUntil }
        } else {
            deadline = nil
        }
    }

    func progress(for event: Live) -> ChatProgress? {
        guard event.running, var result = shown ?? ChatProgress.running(event) else { return nil }
        result.steps = event.activity ?? []
        result.plan = event.plan ?? []
        result.thought = event.thought
        return result
    }
}

// Both agents can finish between two polls. Newer hosts retain the result for the
// lifetime of the lease. On older hosts, time only turns we saw start.
struct TurnStatus {
    private var started: Date?
    private(set) var completion: ChatProgress?
    var stopping: UInt64?

    // Read the latest snapshot even if details arrived after the outcome. Never
    // insert activity rows into the reply history or advance its cursor.
    func result(for live: Live?) -> ChatProgress? {
        guard let live, live.phase == "idle" else { return nil }
        var result = completion ?? ChatProgress(title: "本轮已结束", icon: "clock", motion: .ended)
        result.steps = live.activity ?? []
        result.thought = live.thought?.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.thought?.isEmpty == true { result.thought = nil }
        result.plan = live.plan ?? []
        return completion != nil || result.hasDetails ? result : nil
    }

    mutating func receive(_ event: Live, after previous: Live?, now: Date) {
        let changed = event.startsNewTurn(after: previous)
        if changed {
            started = previous == nil || !event.running ? nil : now
            stopping = nil
            completion = nil
        }
        guard event.phase == "idle" else { return }
        let justFinished = previous?.running == true || changed
        guard justFinished || (event.outcome != nil && event.outcome != previous?.outcome) else { return }
        let stopped = event.outcome == "stopped" || (event.outcome == nil && stopping != nil)
        let duration = event.elapsedMs.map { max(0, $0 / 1000) }
            ?? started.map { max(0, Int(now.timeIntervalSince($0))) }
        let elapsed = duration.map { $0 == 0 ? " · 用时不足 1 秒" : " · 用时 \($0) 秒" } ?? ""
        if stopped {
            completion = ChatProgress(title: "已停止" + elapsed, icon: "stop.circle",
                                      motion: event.compaction == "cancelled" ? .cancelled : .stopped)
        } else if event.outcome == "failed" {
            completion = ChatProgress(title: "执行失败" + elapsed, icon: "exclamationmark.circle", motion: .failed)
        } else if event.outcome == nil && event.turnId != nil {
            completion = ChatProgress(title: "本轮已结束" + elapsed, icon: "clock", motion: .ended)
        } else {
            completion = ChatProgress(title: "已完成" + elapsed, icon: "checkmark.circle", motion: .done)
        }
        started = nil
        stopping = nil
    }
}

// Live text is provisional. Never advance the history cursor, persist a row,
// or feed a streamed prefix back into a saved delta.
struct ReplyBuffer {
    private struct Fragment {
        let id: String
        var text: String
        let promptID: String?
        var finishedAt: Int?
    }
    private var fragments: [Fragment] = []
    var awaitingHistory: Bool { fragments.contains { $0.finishedAt != nil } }

    mutating func receive(_ event: Live, after previous: Live?, generation: Int, stopping: Bool) {
        let changed = event.startsNewTurn(after: previous)
        if changed { finish(generation) }
        if event.phase == "idle" {
            // A lease opened on an idle conversation must not resurrect an
            // unsaved partial from a previous connection.
            guard previous?.running == true || changed else { return }
            if stopping || event.outcome == "stopped" || event.outcome == "failed" {
                fragments.removeAll { $0.finishedAt == nil }
                return
            }
        }
        if let id = event.messageId, let text = event.text, !text.isEmpty {
            if let i = fragments.lastIndex(where: { $0.id == id }) {
                fragments[i].text = text
            } else if previous?.messageId != id || previous?.text != text {
                fragments.append(Fragment(id: id, text: text, promptID: event.promptMessageId))
                // Bound memory even if the host cannot read history for a long time.
                if fragments.count > 24 { fragments.removeFirst() }
            }
        }
        if event.phase == "idle" { finish(generation) }
    }

    private mutating func finish(_ generation: Int) {
        for i in fragments.indices where fragments[i].finishedAt == nil {
            fragments[i].finishedAt = generation
        }
    }

    // A request already in flight at idle cannot confirm that a final row is
    // missing. Allow one short follow-up read for a lagging history writer.
    mutating func reconcile(with history: [Message], generation: Int) {
        fragments.removeAll { fragment in
            if let saved = history.last(where: { $0.id == fragment.id }),
               saved.text.utf8.count >= fragment.text.utf8.count || !fragment.text.hasPrefix(saved.text) {
                return true
            }
            if let ended = fragment.finishedAt { return generation > ended }
            return false
        }
    }

    func overlay(on rows: inout [Message], hasLocalPrompt: (String) -> Bool) {
        var next = rows.endIndex
        for fragment in fragments.reversed() {
            if let i = rows.lastIndex(where: { $0.id == fragment.id }) {
                let saved = rows[i].text
                if fragment.text.utf8.count > saved.utf8.count && fragment.text.hasPrefix(saved) {
                    rows[i].text = fragment.text
                }
                next = i
            } else {
                // A queued prompt has no local bubble. Wait for its user row
                // instead of briefly showing the answer above the question.
                if let id = fragment.promptID, !hasLocalPrompt(id), !rows.contains(where: { $0.id == id }) { continue }
                rows.insert(Message(id: fragment.id, role: "assistant", text: fragment.text), at: next)
            }
        }
    }
}
