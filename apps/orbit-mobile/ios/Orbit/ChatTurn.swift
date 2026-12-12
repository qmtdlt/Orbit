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

extension Live.Activity {
    // The collapsed row describes the action. Command arguments, paths and
    // line breaks stay available in the expanded public tool title.
    var summary: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case "read", "edit":
            var path = name.replacingOccurrences(of: "\\", with: "/")
            for prefix in ["Read ", "Edit ", "Reading ", "Editing "] where path.hasPrefix(prefix) {
                path.removeFirst(prefix.count)
                break
            }
            let file = (path as NSString).lastPathComponent
            return verb + " " + (file.isEmpty ? "文件" : file)
        case "execute":
            let words = name.split(whereSeparator: \.isWhitespace)
            guard let first = words.first else { return verb + "命令" }
            let command = (String(first) as NSString).lastPathComponent
            if status == "in_progress" {
                if command == "rg" || command == "grep" { return "正在搜索…" }
                if command == "cat", let argument = words.dropFirst().first, !argument.hasPrefix("-") {
                    let path = String(argument).trimmingCharacters(in: CharacterSet(charactersIn: "'\";"))
                    let file = (path as NSString).lastPathComponent
                    if !file.isEmpty { return "正在读取 " + file }
                }
            }
            if command == "git", words.count > 1, words[1].allSatisfy({ $0.isLetter || $0 == "-" }), !words[1].hasPrefix("-") {
                return verb + " git " + words[1]
            }
            if ["sh", "zsh", "bash", "cmd", "powershell", "pwsh", "env"].contains(command.lowercased())
                || !command.allSatisfy({ $0.isLetter || $0.isNumber || "-_.".contains($0) }) {
                return verb + "命令"
            }
            return verb + " " + command
        case "search": return status == "in_progress" ? "正在搜索…" : verb + "搜索"
        case "fetch": return verb + "网页内容"
        default:
            if let firstLine = name.split(whereSeparator: \.isNewline).first, !firstLine.isEmpty {
                let brief = firstLine.count > 32 ? String(firstLine.prefix(32)) + "…" : String(firstLine)
                return verb.isEmpty ? brief : verb + " " + brief
            }
            return verb + "操作"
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

    static func running(_ live: Live) -> Self? {
        guard live.running else { return nil }
        let steps = live.activity ?? []
        let trimmedThought = live.thought?.trimmingCharacters(in: .whitespacesAndNewlines)
        let thought = (trimmedThought?.isEmpty == false) ? trimmedThought : nil
        let plan = live.plan ?? []
        let active = steps.filter { $0.status == "in_progress" }
        if active.count > 1 {
            return Self(title: "正在执行 \(active.count) 项操作", icon: "square.stack.3d.up", animated: true, live: true, steps: steps, thought: thought, plan: plan)
        }
        if let step = active.first {
            return Self(title: step.summary, icon: step.icon, animated: true, live: true, steps: steps, thought: thought, plan: plan)
        }
        if let waiting = steps.last(where: { $0.status == "paused" || $0.status == "pending" }) {
            return Self(title: waiting.summary, icon: "clock", live: true, steps: steps, thought: thought, plan: plan)
        }
        switch live.phase {
        case "thinking": return Self(title: "正在思考…", icon: "sparkles", animated: true, live: true, steps: steps, thought: thought, plan: plan)
        case "answering": return nil
        default: return Self(title: "正在处理…", icon: "gearshape", animated: true, live: true, steps: steps, thought: thought, plan: plan)
        }
    }

    static func record(_ steps: [Live.Activity]) -> Self {
        Self(title: "执行记录 · \(steps.count) 项", icon: "list.bullet", steps: steps)
    }
}

// These rows belong only to the live turn. Never append them to history,
// where they would affect reply ordering, narration or the offline cache.
struct TranscriptProgress {
    private(set) var beforeReply: [String: ChatProgress] = [:]
    private(set) var trailing: ChatProgress?

    init(status: ChatProgress?, live: Live?, messages: [Message], showLiveSteps: Bool = false) {
        trailing = status
        if showLiveSteps { trailing?.showLiveSteps = true }
        guard let live else { return }
        let steps = live.activity ?? []
        let trimmedThought = live.thought?.trimmingCharacters(in: .whitespacesAndNewlines)
        let thought = (trimmedThought?.isEmpty == false) ? trimmedThought : nil
        let plan = live.plan ?? []
        guard !steps.isEmpty || thought != nil || !plan.isEmpty else { return }
        // Usually all referenced replies are near the end of a long transcript.
        var missing = Set(steps.compactMap(\.beforeMessageId))
        for message in messages.reversed() {
            if missing.isEmpty { break }
            if message.role == "assistant" { missing.remove(message.id) }
        }
        var grouped: [String: [Live.Activity]] = [:]
        var remaining: [Live.Activity] = []
        for step in steps {
            if let id = step.beforeMessageId, !missing.contains(id) {
                grouped[id, default: []].append(step)
            } else {
                remaining.append(step)
            }
        }
        beforeReply = grouped.mapValues(ChatProgress.record)
        let attachToReply = !live.running || live.phase == "answering"
        if attachToReply, (thought != nil || !plan.isEmpty),
           let replyID = live.messageId,
           messages.contains(where: { $0.id == replyID && $0.role == "assistant" }) {
            if var existing = beforeReply[replyID] {
                existing.thought = thought
                existing.plan = plan
                beforeReply[replyID] = existing
            } else {
                beforeReply[replyID] = ChatProgress(title: "思考过程", icon: "sparkles", thought: thought, plan: plan)
            }
            if trailing != nil {
                trailing?.steps = remaining
                trailing?.thought = nil
                trailing?.plan = []
            } else if live.phase == "answering", !remaining.isEmpty {
                trailing = .record(remaining)
            }
            return
        }
        if trailing != nil {
            trailing?.steps = remaining
            if thought != nil { trailing?.thought = thought }
            if !plan.isEmpty { trailing?.plan = plan }
        } else if live.phase == "answering", !remaining.isEmpty {
            // An older host has no tool ordering information. Keep a single
            // disclosure for finished steps without claiming to be streaming.
            trailing = .record(remaining)
        }
    }
}

// Codex can finish between two polls. Newer hosts retain the result for the
// lifetime of the lease. On older hosts, time only turns we saw start.
struct TurnStatus {
    private var started: Date?
    private(set) var completion: ChatProgress?
    var stopping: UInt64?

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
            completion = ChatProgress(title: "已停止" + elapsed, icon: "stop.circle")
        } else if event.outcome == "failed" {
            completion = ChatProgress(title: "执行失败" + elapsed, icon: "exclamationmark.circle")
        } else if event.outcome == nil && event.turnId != nil {
            completion = ChatProgress(title: "本轮已结束" + elapsed, icon: "clock")
        } else {
            completion = ChatProgress(title: "已完成" + elapsed, icon: "checkmark.circle")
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
