import SwiftUI

enum ChatCommand: String, CaseIterable {
    case compact, btw, goal, plan, review, status

    var title: String {
        switch self {
        case .compact: "压缩上下文"
        case .btw: "顺便问一下"
        case .goal: "追求目标"
        case .plan: "方案模式"
        case .review: "审查代码"
        case .status: "查看会话状态"
        }
    }

    var icon: String {
        switch self {
        case .compact: "arrow.down.right.and.arrow.up.left"
        case .btw: "bubble.left.and.bubble.right"
        case .goal: "scope"
        case .plan: "list.bullet.rectangle"
        case .review: "doc.text.magnifyingglass"
        case .status: "chart.bar"
        }
    }

    static func parse(_ input: String) -> (command: Self, argument: String)? {
        let text = input.drop(while: \.isWhitespace)
        guard text.first == "/" else { return nil }
        let parts = text.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let token = parts.first, let command = Self(rawValue: token.lowercased()) else { return nil }
        return (command, parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : "")
    }

    static func suggestions(for input: String, available: [String]) -> [Self] {
        let text = input.drop(while: \.isWhitespace)
        guard text.first == "/", !text.contains(where: \.isWhitespace) else { return [] }
        let prefix = text.dropFirst().lowercased()
        return allCases.filter { available.contains($0.rawValue) && $0.rawValue.hasPrefix(prefix) }
    }
}

struct ChatGoal: Decodable {
    let objective, status: String
    let tokensUsed, timeUsedSeconds: Int?

    var title: String {
        switch status {
        case "active": "目标进行中"
        case "paused": "目标已暂停"
        case "complete": "目标已完成"
        case "blocked": "目标受阻"
        case "limited": "目标受限"
        default: "当前目标"
        }
    }
}

enum ChatCommandSheet: Identifiable {
    case goal(clearDraft: String?), side(SideChat), status
    var id: String {
        switch self {
        case .goal: "goal"
        case .side: "side"
        case .status: "status"
        }
    }
}

extension Chat {
    var commandsEnabled: Bool { core.hostInfo["slashCommands"] == "1" || live?.commands != nil }
    var commandNames: [String] {
        guard commandsEnabled else { return [] }
        if writer.lease != nil { return live?.commands ?? [] }
        // Present a shortlist without acquiring a writer just for typing "/".
        guard writer.state == "available" else { return [] }
        return isAntigravity ? ["compact", "btw", "goal", "plan"] : ChatCommand.allCases.map(\.rawValue)
    }

    // nil continues through the normal durable queue. A side question never gets a
    // main-chat receipt, draft intent, model override, push notification or cursor.
    func handleCommand(_ text: String) -> Bool? {
        if text == "/", commandsEnabled { notice = "请选择一条命令。"; return false }
        guard let (command, argument) = ChatCommand.parse(text) else { return nil }
        let goalAction = command == .goal && ["pause", "resume", "clear"].contains(argument.lowercased())
        if !commandsEnabled {
            if command == .btw || goalAction {
                notice = "请更新这台电脑上的 Orbit Core 后再使用此命令。"
                return false
            }
            if command == .goal, live?.canSetGoal == true || canLoadCodexTools {
                guard !hasAttachments else { notice = "请先移除附件，目标只支持文字。"; return false }
                guard argument.utf16.count <= 4000 else { notice = "目标最多 4000 个字符。"; return false }
            }
            return nil
        }
        if let commands = live?.commands, !commands.contains(command.rawValue) {
            notice = "当前助手不支持 /\(command.rawValue)。"
            return false
        }
        if hasAttachments && (command != .plan || argument.isEmpty) {
            notice = "此命令不支持附件，请先移除附件。"
            return false
        }
        let original = draft
        switch command {
        case .btw:
            openControls {
                guard self.draft == original, !self.hasAttachments else { return }
                guard let lease = self.writer.lease, self.commandNames.contains("btw") else {
                    self.notice = "当前对话不支持旁问。"
                    return
                }
                let side = self.sideChat ?? SideChat(core: self.core, base: self.base, lease: lease)
                self.sideChat = side
                self.commandSheet = .side(side)
                if !argument.isEmpty {
                    guard side.draft.isEmpty, !side.writing, !side.running else {
                        side.notice = "请先处理当前旁问，新问题已保留在主输入框。"
                        return
                    }
                    side.draft = argument
                    side.ask()
                }
                self.draft = ""
                self.notice = nil
            }
            return true
        case .goal:
            if goalAction, isAntigravity {
                notice = "Antigravity 不支持此操作，可直接告诉助手停止当前目标。"
                return false
            }
            let clear = argument.lowercased() == "clear"
            if argument.isEmpty || clear {
                openControls {
                    guard self.draft == original else { return }
                    if clear && self.live?.goalActions?.contains("clear") != true {
                        self.notice = "当前对话不支持清除目标。"
                        return
                    }
                    if self.live?.goal != nil {
                        if !clear { self.draft = "" }
                        self.commandSheet = .goal(clearDraft: clear ? original : nil)
                    } else {
                        self.notice = clear ? "当前对话没有可清除的目标。" : "请在 /goal 后写下目标和完成条件。"
                    }
                }
                return clear
            }
            if goalAction {
                controlGoal(argument.lowercased(), fromDraft: original)
                return true
            }
            if !isAntigravity && argument.utf16.count > 4000 {
                notice = "目标最多 4000 个字符。"
                return false
            }
        case .compact, .status:
            if !argument.isEmpty && (command == .status || !isAntigravity) {
                notice = "/\(command.rawValue) 不支持附加文字。"
                return false
            }
        case .plan, .review:
            break
        }
        return nil
    }
}

struct ChatCommandMenu: View {
    let commands: [ChatCommand]
    let select: (ChatCommand) -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(commands, id: \.self) { command in
                    Button {
                        select(command)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: command.icon).frame(width: 22).foregroundStyle(.tint)
                            Text("/" + command.rawValue).font(.callout.monospaced().weight(.medium))
                            Spacer()
                            Text(command.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.quaternary).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.09), radius: 8, y: 2)
    }
}

@MainActor @Observable final class SideChat {
    struct Snapshot: Decodable {
        struct Row: Decodable {
            let role, text: String
        }
        let messages: [Row]
        let running: Bool
        let requestId, error: String?
    }

    let core: Connection
    let base: String
    let lease: String
    let layouts = AnswerLayouts()
    var draft = ""
    var notice: String?
    private(set) var snapshot: Snapshot?
    private(set) var writing = false
    private(set) var revision = 0
    private(set) var readError: String?
    @ObservationIgnored private(set) var writeTask: Task<Void, Never>?
    private var pending: (id: String, draft: String)?

    init(core: Connection, base: String, lease: String) {
        self.core = core
        self.base = base
        self.lease = lease
    }

    var running: Bool { snapshot?.running == true }
    var canAsk: Bool {
        !writing && !running && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func ask() {
        guard canAsk else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 32768 else { notice = "请输入不超过 32 KB 的问题。"; return }
        if pending?.draft != draft { pending = (UUID().uuidString, draft) }
        guard let pending else { return }
        perform("ask", id: pending.id, text: text)
    }

    func cancel(_ id: String) {
        guard snapshot?.requestId == id, running else { return }
        perform("cancel", id: id)
    }

    func clear(_ id: String) {
        guard snapshot?.requestId == id, !running else { return }
        perform("clear", id: id)
    }

    private func receive(_ next: Snapshot) {
        snapshot = next
        readError = nil
        // The writer can accept a question even if its HTTP response was lost.
        if let pending, next.requestId == pending.id {
            if draft == pending.draft { draft = "" }
            self.pending = nil
            notice = nil
        }
    }

    private func perform(_ action: String, id: String, text: String? = nil) {
        guard !writing else { return }
        writing = true
        notice = nil
        writeTask = Task {
            defer {
                writing = false
                revision += 1
            }
            var body = ["lease": lease, "action": action, "requestId": id]
            body["text"] = text
            do {
                let next: Snapshot = try await core.request(base + "side", body)
                if action == "clear" { pending = nil }
                receive(next)
            } catch { notice = error.localizedDescription }
        }
    }

    // A read that started before a mutation must not resurrect a cleared or
    // cancelled branch. Retrying reads never sends the question again.
    func follow() async {
        let start = revision
        while !Task.isCancelled, start == revision, !writing {
            do {
                let next: Snapshot = try await core.request(base + "side", ["lease": lease, "action": "read"])
                guard !Task.isCancelled, start == revision, !writing else { return }
                receive(next)
                guard running else { return }
                try await Task.sleep(for: .milliseconds(800))
            } catch {
                guard !Task.isCancelled, start == revision, !writing else { return }
                readError = error.localizedDescription
                if let error = error as? OrbitFailure, [401, 403, 404, 409].contains(error.status) { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

struct ChatCommandBar: View {
    @Bindable var chat: Chat
    @Environment(\.scenePhase) private var phase
    @State private var compaction: String?

    var body: some View {
        HStack(spacing: 8) {
            if let goal = chat.live?.goal {
                Button { chat.commandSheet = .goal(clearDraft: nil) } label: {
                    Label(goal.title + " · " + goal.objective, systemImage: "scope")
                        .lineLimit(1).frame(minHeight: 34)
                }
            }
            if let compaction {
                Text(compaction).lineLimit(1).foregroundStyle(.secondary)
            }
            if chat.live?.commandStatus != nil {
                Button { chat.commandSheet = .status } label: {
                    Label("会话状态", systemImage: ChatCommand.status.icon)
                        .lineLimit(1).frame(minHeight: 34)
                }
                .layoutPriority(1)
            }
            if let side = chat.sideChat, side.writing || side.snapshot?.requestId != nil || !side.draft.isEmpty {
                Button { chat.commandSheet = .side(side) } label: {
                    Label(side.running || side.writing ? "旁问中…" : "查看旁问", systemImage: "bubble.left.and.bubble.right")
                        .lineLimit(1).frame(minHeight: 34)
                }
                .layoutPriority(1)
                .task(id: "\(side.lease)-\(side.revision)-\(phase == .active)-\(chat.commandSheet?.id ?? "")") {
                    if phase == .active, chat.commandSheet?.id != "side", side.running || side.notice != nil {
                        await side.follow()
                    }
                }
            }
        }
        .font(.footnote.weight(.medium))
        .padding(.horizontal, 6)
        .task(id: chat.live?.compaction) {
            switch chat.live?.compaction {
            case "completed": compaction = "上下文已压缩"
            case "failed": compaction = "上下文压缩失败"
            case "cancelled": compaction = "已取消压缩"
            default: compaction = nil; return
            }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { compaction = nil }
        }
        .sheet(item: $chat.commandSheet) { sheet in
            switch sheet {
            case .goal(let clearDraft): GoalSheet(chat: chat, clearDraft: clearDraft)
            case .side(let side): SideChatSheet(side: side, isAntigravity: chat.isAntigravity)
            case .status:
                NavigationStack {
                    ScrollView {
                        Text(verbatim: chat.live?.commandStatus?.text ?? "正在更新会话状态…")
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle("会话状态")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { chat.commandSheet = nil } }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }
}

private struct GoalSheet: View {
    let chat: Chat
    let clearDraft: String?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            List {
                if let goal = chat.live?.goal {
                    Section {
                        Text(verbatim: goal.objective).textSelection(.enabled)
                        if let tokens = goal.tokensUsed { LabeledContent("已用 Token", value: tokens.formatted()) }
                        if let seconds = goal.timeUsedSeconds {
                            LabeledContent("运行时间", value: Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond)))
                        }
                    }
                    Section {
                        let actions = chat.live?.goalActions ?? []
                        if clearDraft == nil, actions.contains("pause"), goal.status == "active" {
                            Button("暂停目标") { control("pause") }
                        }
                        if clearDraft == nil, actions.contains("resume"), ["paused", "blocked", "limited"].contains(goal.status) {
                            Button("恢复目标") { control("resume") }
                        }
                        if actions.contains("clear") {
                            Button(clearDraft == nil ? "清除目标" : "确认清除目标", role: .destructive) {
                                if clearDraft == nil { confirmClear = true } else { control("clear") }
                            }
                        }
                    }
                    .disabled(chat.action)
                }
            }
            .navigationTitle(clearDraft == nil ? (chat.live?.goal?.title ?? "当前目标") : "清除当前目标？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(clearDraft == nil ? "完成" : "取消") { dismiss() } }
            .confirmationDialog("清除当前目标？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除目标", role: .destructive) { control("clear") }
            }
            .onChange(of: chat.live?.goal?.objective) { _, _ in dismiss() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func control(_ action: String) {
        chat.controlGoal(action, fromDraft: clearDraft)
        dismiss()
    }
}

private struct SideChatSheet: View {
    @Bindable var side: SideChat
    let isAntigravity: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @FocusState private var composing: Bool
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if isAntigravity {
                    Text("Antigravity 可能保留分支记录，清空仅重置面板。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                transcript
                if let notice = side.notice ?? side.readError ?? side.snapshot?.error {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .bottom) {
                    TextField("继续旁问", text: $side.draft, axis: .vertical)
                        .focused($composing)
                        .lineLimit(1...5)
                        .padding(.leading, 14)
                        .padding(.vertical, 11)
                    if side.writing {
                        ProgressView().frame(width: 44, height: 44)
                    } else if side.running, let id = side.snapshot?.requestId {
                        Button { side.cancel(id) } label: {
                            Image(systemName: "stop.circle.fill").font(.title).frame(width: 44, height: 44)
                        }.accessibilityLabel("停止旁问")
                    } else {
                        Button {
                            composing = false
                            side.ask()
                        } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityLabel("发送旁问")
                        .disabled(!side.canAsk)
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
                .padding(.bottom, 6)
            }
            .padding(.horizontal, 16)
            .navigationTitle("顺便问一下")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("收起") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("清空", role: .destructive) { confirmClear = true }
                        .disabled(side.running || side.writing || side.snapshot?.requestId == nil)
                        .confirmationDialog("清空旁问后，下次提问将从主对话重新开始。", isPresented: $confirmClear,
                                            titleVisibility: .visible, presenting: side.snapshot?.requestId) { id in
                            Button("清空旁问", role: .destructive) { side.clear(id) }
                        }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: "\(side.lease)-\(side.revision)-\(phase == .active)") {
            if phase == .active { await side.follow() }
        }
    }

    private var transcript: some View {
        let rows = side.snapshot?.messages ?? []
        return ScrollViewReader { scroll in
            let content = ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if rows.isEmpty {
                        Text("旁问会参考主对话的上下文，问答记录单独显示。收起后主任务和旁问都可以继续。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index]
                        if row.role == "user" {
                            Text(verbatim: row.text).textSelection(.enabled)
                                .padding(.horizontal, 14).padding(.vertical, 10)
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            AnswerText(text: row.text, core: side.core, sessionBase: side.base,
                                       layouts: side.layouts, isStreaming: side.running && index == rows.indices.last)
                        }
                    }
                    if side.running { ProgressView("正在回答…").controlSize(.small) }
                    Color.clear.frame(height: 1).id(TranscriptTarget.end)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            if #available(iOS 18.0, *) {
                content.modifier(FollowChatEdge(showingTools: false, proxy: scroll))
            } else {
                content.defaultScrollAnchor(.bottom)
            }
        }
    }
}
