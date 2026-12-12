import SwiftUI
import CryptoKit
import AVFoundation

struct Message: Identifiable, Decodable, Equatable { let id, role: String; var text: String; var append: Bool?; var images: [String]? }
struct QueuedMessage: Identifiable, Decodable {
    let id, mode, text: String
    let image: String?
    let failed: Bool?
}
struct Writer: Decodable { var state: String; var lease: String?; var outbox: [QueuedMessage]?; var delivering: String? }
struct Batch: Decodable { let reset: Bool; let cursor: String; let changes: [Message]; let writer: Writer }
struct Option: Decodable, Identifiable {
    var id: String { configId }
    let configId, currentValue: String
    let options: [Choice]
    struct Choice: Decodable { let value, name: String }
    var label: String {
        switch id { case "model": "模型"; case "reasoning_effort": "思考程度"; default: "速度" }
    }
    func display(_ c: Choice) -> String {
        if id == "fast-mode" { return c.value == "on" ? "快速" : "普通" }
        if id == "reasoning_effort" {
            return ["low": "低", "medium": "中", "high": "高", "xhigh": "极高"][c.value] ?? c.name
        }
        return c.name
    }
}
struct Live: Decodable {
    struct Activity: Decodable, Identifiable { let id, title, status: String }
    let activity: [Activity]?
    let version: UInt64
    let phase: String
    let messageId: String?
    var text: String?
    let append: Bool?
    let epoch: UInt64?
    let options: [Option]?
}
private struct Pending: Codable { let requestId, text: String; var mode: String?; var image: DraftImage? }

@MainActor @Observable private final class Chat {
    let core: Connection
    let base: String
    private let pendingKey: String
    private let pendingFile: URL
    var image: DraftImage?
    var loadingImage = false
    var canSend: Bool { !action && !loadingImage && (core.chatDelivery || writer.state == "ready") && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || image != nil) }
    struct Timing { let duration: Int; let finished: Date }
    var timings: [String: Timing] = [:]
    private var turnStart: Date?
    private var precedingReplyID: String?
    var history: [Message] = []
    var writer = Writer(state: "loading")
    var live: Live?
    var pending: Pending?
    var draft = ""
    var action = false
    var waiting = false
    var notice: String?
    var syncError: String?
    var streamError: String?
    private var cursor = ""
    private var sent: Message?
    private var priorReplies: [Message] = []
    private var writeGeneration = 0
    var revision = 0
    init(core: Connection, id: String) {
        self.core = core
        base = "v1/sessions/\(id)/"
        let scope = core.record.credentials.ticket + "/" + id
        pendingKey = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        pendingFile = URL.applicationSupportDirectory.appending(path: "Unconfirmed", directoryHint: .isDirectory).appending(path: pendingKey)
        if let data = try? Data(contentsOf: pendingFile) { pending = try? JSONDecoder().decode(Pending.self, from: data) }
        if pending == nil { pending = Vault.load(pendingKey) }
    }
    var messages: [Message] {
        var result = history
        if let sent, !result.contains(where: { $0.id == sent.id }) { result.append(sent) }
        for preview in priorReplies where !result.contains(where: { $0.id == preview.id }) { result.append(preview) }
        guard let id = live?.messageId, let text = live?.text, !text.isEmpty else { return result }
        if let i = result.firstIndex(where: { $0.id == id }) {
            if text.hasPrefix(result[i].text) && text.utf8.count > result[i].text.utf8.count { result[i].text = text }
        } else { result.append(Message(id: id, role: "assistant", text: text)) }
        return result
    }
    func follow() async {
        while !Task.isCancelled {
            let generation = writeGeneration
            do {
                let batch: Batch = try await core.request(base + "updates", ["cursor": cursor])
                if batch.reset { history = [] }
                if !batch.changes.isEmpty {
                    var index = Dictionary(uniqueKeysWithValues: history.indices.map { (history[$0].id, $0) })
                    for change in batch.changes {
                        if let i = index[change.id] {
                            if change.append == true {
                                history[i].text += change.text
                                if let images = change.images { history[i].images = (history[i].images ?? []) + images }
                            } else { history[i] = change }
                        } else { index[change.id] = history.count; history.append(change) }
                    }
                    revision += 1
                }
                let savedIDs = Set(batch.changes.map(\.id))
                priorReplies.removeAll { savedIDs.contains($0.id) }
                cursor = batch.cursor
                if generation == writeGeneration { setWriter(batch.writer) }
                syncError = nil
            } catch {
                guard !Task.isCancelled else { return }
                syncError = "跟读中断，将自动重连。\(error.localizedDescription)"
            }
            try? await Task.sleep(for: .seconds(syncError == nil ? 3 : 5))
        }
    }
    func stream(lease: String) async {
        var version: UInt64 = 0
        while !Task.isCancelled && writer.lease == lease {
            do {
                let previous = live
                var event: Live = try await core.request(base + "live", ["lease": lease, "after": version,
                    "epoch": previous?.epoch ?? 0, "offset": previous?.text?.utf8.count ?? 0])
                guard writer.lease == lease else { return }
                if version != event.version {
                    if event.append == true { event.text = (previous?.text ?? "") + (event.text ?? "") }
                    if let previous, let id = previous.messageId, id != event.messageId,
                       let text = previous.text, !text.isEmpty, !history.contains(where: { $0.id == id }),
                       !priorReplies.contains(where: { $0.id == id }) {
                        priorReplies.append(Message(id: id, role: "assistant", text: text))
                    }
                    live = event
                    if event.phase == "idle", let began = turnStart, let id = event.messageId, id != precedingReplyID {
                        let now = Date()
                        timings[id] = Timing(duration: max(0, Int(now.timeIntervalSince(began))), finished: now)
                        turnStart = nil
                    }
                    revision += 1
                }
                version = event.version
                streamError = nil
                try await Task.sleep(for: .milliseconds(90))
            } catch {
                guard !Task.isCancelled else { return }
                streamError = "正在恢复实时连接"
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    private func setWriter(_ next: Writer) {
        if writer.lease != next.lease { live = nil; streamError = nil }
        writer = next
    }
    func takeover() async {
        guard !action else { return }
        action = true
        defer { action = false; waiting = false }
        let end = Date().addingTimeInterval(90)
        while !Task.isCancelled {
            do {
                let next: Writer = try await core.request(base + "takeover", [:])
                writeGeneration += 1
                setWriter(next)
                notice = nil
                return
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? OrbitFailure)?.code == "thread_active_writer", Date() < end {
                    waiting = true
                    try? await Task.sleep(for: .seconds(4))
                } else { notice = error.localizedDescription; return }
            }
        }
    }
    func perform(_ path: String, body: [String: Any] = [:]) async {
        guard !action, let lease = writer.lease else { return }
        action = true
        defer { action = false }
        var fields = body
        fields["lease"] = lease
        do {
            if path == "prompts" {
                let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard pending != nil || ((!text.isEmpty || image != nil) && text.utf8.count <= 32768) else {
                    notice = "请输入不超过 32 KB 的消息。"; return
                }
                let item = pending ?? Pending(requestId: UUID().uuidString, text: text, mode: core.chatDelivery ? (body["mode"] as? String ?? "queue") : nil, image: image)
                try FileManager.default.createDirectory(at: pendingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(item).write(to: pendingFile, options: [.atomic, .completeFileProtection])
                pending = item
                fields["text"] = item.text
                fields["requestId"] = item.requestId
                fields["mode"] = item.mode
                if let picture = item.image {
                    fields["image"] = ["type": "image", "mimeType": "image/jpeg", "data": picture.jpeg.base64EncodedString()]
                }
                struct Receipt: Decodable { let messageId, id, image: String? }
                if turnStart == nil { turnStart = Date(); precedingReplyID = live?.messageId }
                let ack: Receipt = try await core.request(base + path, fields)
                if let id = ack.messageId { sent = Message(id: id, role: "user", text: item.text) }
                if let id = ack.id, !(writer.outbox ?? []).contains(where: { $0.id == id }) {
                    writer.outbox = (writer.outbox ?? []) + [QueuedMessage(id: id, mode: item.mode ?? "queue", text: item.text, image: ack.image, failed: false)]
                }
                try? FileManager.default.removeItem(at: pendingFile)
                image = nil
                revision += 1
                Vault.remove(pendingKey)
                draft = ""
                pending = nil
                writeGeneration += 1
                writer.state = "busy"
            } else {
                let _: Bool = try await core.request(base + path, fields)
                if path == "release" { writeGeneration += 1; setWriter(Writer(state: "available")) }
            }
            notice = nil
        } catch {
            if let failure = error as? OrbitFailure, [400, 413, 429, 507].contains(failure.status), path == "prompts", let item = pending {
                draft = item.text; image = item.image; pending = nil
                try? FileManager.default.removeItem(at: pendingFile)
                Vault.remove(pendingKey)
            }
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }
}

struct ChatView: View {
    let conversation: Conversation
    let context: String
    let projectID: String
    @State private var preview: ProjectHTML?
    @State private var chat: Chat
    @State private var taking = false
    @State private var showOptions = false
    @State private var showQueue = false
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var phase
    init(core: Connection, conversation: Conversation, project: Project, host: String) {
        self.context = host + " · " + project.name
        self.projectID = project.id
        self.conversation = conversation
        _chat = State(initialValue: Chat(core: core, id: conversation.id))
    }
    var body: some View {
        VStack(spacing: 0) {
            Transcript(chat: chat)
                .environment(\.openURL, OpenURLAction { url in
                    guard let file = ProjectHTML(previewURL: url) else { return .systemAction }
                    preview = file
                    return .handled
                })
            controls.padding(.horizontal, 16).padding(.vertical, 6)
        }
        .overlayPreferenceValue(ComposerBounds.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    QuickPromptWheel(availableHeight: geometry[anchor].minY) { prompt in
                        if !chat.draft.isEmpty && !chat.draft.hasSuffix("\n") { chat.draft += "\n" }
                        chat.draft += prompt.text
                        composing = true
                    }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .toolbar(.hidden, for: .tabBar)
        .sheet(item: $preview) { file in
            HTMLPreview(core: chat.core, projectID: projectID, file: file)
        }
        .tint(.orange)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.title).font(.headline).lineLimit(1)
                    Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.accessibilityElement(children: .combine)
            }
            ToolbarItem(placement: .topBarTrailing) {
                if chat.writer.lease != nil {
                    Menu {
                        Button("会话设置", systemImage: "slider.horizontal.3") { showOptions = true }
                            .disabled((chat.live?.options ?? []).isEmpty)
                        Button("交还电脑", systemImage: "desktopcomputer") { Task { await chat.perform("release") } }
                            .disabled(chat.action || chat.writer.state != "ready")
                    } label: { Image(systemName: "ellipsis").frame(minWidth: 32) }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .task(id: phase) { if phase == .active { await chat.follow() } else { taking = false } }
        .task(id: taking) { if taking { await chat.takeover(); taking = false } }
        .task(id: "\(chat.writer.lease ?? "")-\(phase == .active)") {
            if phase == .active, chat.core.modern, let lease = chat.writer.lease { await chat.stream(lease: lease) }
        }
        .sheet(isPresented: $showQueue) {
            NavigationStack {
                List(chat.writer.outbox ?? []) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.text.isEmpty ? "图片" : item.text).lineLimit(3)
                        if let image = item.image { ConversationImage(core: chat.core, path: chat.base + "images/" + image) }
                        HStack {
                            Text(item.failed == true ? "投递未确认" : chat.writer.delivering == item.id ? "正在投递" : item.mode == "steer" ? "等待插队" : "排队中")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if item.failed == true {
                                Button("重试") { Task { await chat.perform("outbox", body: ["id": item.id, "action": "retry"]) } }
                            }
                            Button("移除") { Task { await chat.perform("outbox", body: ["id": item.id, "action": "remove"]) } }
                                .disabled(chat.writer.delivering == item.id)
                        }.buttonStyle(.borderless)
                    }
                }
                .navigationTitle("待发送消息").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showQueue = false } }
                .safeAreaInset(edge: .bottom) { if let notice = chat.notice { Text(notice).font(.footnote) } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOptions) {
            NavigationStack {
                Form {
                    ForEach(chat.live?.options ?? []) { option in
                        Picker(option.label, selection: Binding(get: { option.currentValue }, set: { value in
                            Task { await chat.perform("config", body: ["configId": option.id, "value": value]) }
                        })) {
                            ForEach(option.options, id: \.value) { c in Text(option.display(c)).tag(c.value) }
                        }.disabled(chat.action || chat.writer.state != "ready")
                    }
                    if chat.live?.options?.contains(where: { $0.id == "fast-mode" }) == true {
                        Text("快速模式会增加用量。").font(.footnote).foregroundStyle(.secondary)
                    }
                    if let notice = chat.notice { Text(notice) }
                }
                .navigationTitle("会话设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showOptions = false } }
            }.presentationDetents([.medium, .large])
        }
    }
    @ViewBuilder private var controls: some View {
        @Bindable var chat = chat
        VStack(alignment: .leading, spacing: 4) {
            if let note = chat.notice ?? chat.syncError ?? chat.streamError {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            switch chat.writer.state {
            case "available":
                Button { taking.toggle() } label: {
                    Label(taking ? (chat.waiting ? "等待电脑释放 · 取消" : "正在接手 · 取消") : "接着问", systemImage: taking ? "clock" : "arrow.turn.down.right")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            case "ready", "busy":
                if let queue = chat.writer.outbox, !queue.isEmpty {
                    Button { showQueue = true } label: {
                        Label(queue.contains(where: { $0.failed == true }) ? "投递未确认 · 查看待发送消息" : "待发送（\(queue.count)）", systemImage: "list.bullet")
                    }.font(.footnote)
                }
                if let pending = chat.pending {
                    Text(pending.text.isEmpty ? "图片" : pending.text).lineLimit(2)
                    Button("重试同一条") { Task { await chat.perform("prompts") } }
                        .disabled(chat.action || (!chat.core.chatDelivery && chat.writer.state != "ready"))
                } else {
                    if let pic = chat.image, let preview = UIImage(data: pic.jpeg) {
                        HStack {
                            Image(uiImage: preview).resizable().scaledToFit().frame(height: 56)
                            Button("移除图片") { chat.image = nil }.font(.footnote)
                        }
                    }
                    if chat.loadingImage { ProgressView("正在读取图片") }
                    HStack(alignment: .bottom, spacing: 3) {
                        if chat.core.chatDelivery {
                            ChatImagePicker(image: $chat.image, notice: $chat.notice, loading: $chat.loadingImage)
                        }
                        Button { showOptions = true } label: {
                            Image(systemName: "slider.horizontal.3").frame(width: 42, height: 44)
                        }.foregroundStyle(.secondary).accessibilityLabel("会话设置").disabled((chat.live?.options ?? []).isEmpty)
                        TextField("给 Codex 发消息", text: $chat.draft, axis: .vertical)
                            .focused($composing).accessibilityIdentifier("compose").lineLimit(1...6)
                            .padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
                        Button { composing = false; Task { await chat.perform("prompts") } } label: {
                            Image(systemName: chat.writer.state == "busy" && chat.core.chatDelivery ? "text.badge.plus" : "arrow.up").font(.body.bold()).foregroundStyle(.white)
                                .frame(width: 32, height: 32).background(Color(red: 0.98, green: 0.40, blue: 0.04), in: Circle())
                                .frame(width: 44, height: 44)
                        }.accessibilityLabel(chat.writer.state == "busy" && chat.core.chatDelivery ? "排队发送" : "发送").disabled(!chat.canSend)
                    }
                    .padding(.horizontal, 3)
                    .anchorPreference(key: ComposerBounds.self, value: .bounds) { $0 }
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 23))
                    .overlay { RoundedRectangle(cornerRadius: 23).strokeBorder(Color(uiColor: .separator)) }
                }
                if chat.writer.state == "busy" || ["thinking", "answering", "working"].contains(chat.live?.phase ?? "") {
                    Label(chat.live?.phase == "thinking" ? "正在思考" : chat.live?.phase == "answering" ? "正在回复" : "正在处理", systemImage: "waveform")
                        .font(.caption).foregroundStyle(.secondary)
                    if chat.core.chatDelivery {
                        HStack {
                            Text("发送键将加入队列").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("立即插队") {
                                composing = false
                                Task { await chat.perform("prompts", body: ["mode": "steer"]) }
                            }.disabled(!chat.canSend || chat.pending != nil)
                        }
                    }
                }
            case "readOnly": Label("只读 · 可在电脑管理页开启「允许提问」", systemImage: "eye").font(.footnote)
            case "occupied": Text("其他设备正在提问，仍可跟读").font(.footnote)
            default: ProgressView(chat.writer.state == "loading" ? "正在同步会话" : "正在连接会话")
            }
        }
    }
}

private struct ComposerBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let bounds = nextValue() { value = bounds }
    }
}

private struct BottomEdge: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
private struct Transcript: View {
    let chat: Chat
    @State private var follow = true
    @State private var reader = ReplyReader()
    @State private var first = true
    @State private var expanded = false
    @ViewBuilder private func messageImages(_ m: Message) -> some View {
        ForEach(Array((m.images ?? []).enumerated()), id: \.offset) { _, image in
            ConversationImage(core: chat.core, path: chat.base + "images/" + image)
        }
    }
    var body: some View {
        GeometryReader { size in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(chat.messages) { m in
                            if m.role == "user" {
                                HStack {
                                    Spacer(minLength: max(28, size.size.width * 0.12))
                                    VStack(alignment: .trailing) {
                                        messageImages(m)
                                        if !m.text.isEmpty { Text(m.text).textSelection(.enabled) }
                                    }
                                        .foregroundStyle(Color(red: 0.99, green: 0.84, blue: 0.72))
                                        .padding(.horizontal, 15).padding(.vertical, 10)
                                        .background(Color(red: 0.27, green: 0.13, blue: 0.055), in: RoundedRectangle(cornerRadius: 22))
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let timing = chat.timings[m.id] {
                                        Text("用时 \(timing.duration) 秒").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    messageImages(m)
                                    if !m.text.isEmpty { AnswerText(text: m.text).lineSpacing(4) }
                                    if !m.text.isEmpty {
                                        ReplyActions(message: m, finished: chat.timings[m.id]?.finished, reader: reader)
                                    }
                                }
                            }
                        }
                        if let steps = chat.live?.activity, !steps.isEmpty {
                            DisclosureGroup("工具活动（\(steps.count)）", isExpanded: $expanded) {
                                ForEach(steps) { step in
                                    Label(step.title, systemImage: step.status == "completed" ? "checkmark.circle" : step.status == "failed" ? "exclamationmark.circle" : "wrench")
                                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                                }
                            }.font(.subheadline)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(.horizontal, 21).padding(.vertical, 12)
                    .background(GeometryReader { content in Color.clear.preference(key: BottomEdge.self, value: content.frame(in: .named("chat")).maxY) })
                }
                .coordinateSpace(name: "chat").scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(BottomEdge.self) { follow = $0 < size.size.height + 100 }
                .onChange(of: chat.revision) { _, _ in
                    if first || follow { proxy.scrollTo("bottom", anchor: .bottom); first = false }
                }
                .overlay(alignment: .bottom) {
                    if !follow {
                        Button { proxy.scrollTo("bottom", anchor: .bottom) } label: {
                            Image(systemName: "arrow.down").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                        }.accessibilityLabel("回到最新消息").padding()
                    }
                }
            }
        }.onDisappear { reader.stop() }
    }
}

@MainActor @Observable private final class ReplyReader: NSObject, AVSpeechSynthesizerDelegate {
    let synth = AVSpeechSynthesizer()
    var active: String?
    private var utterance: AVSpeechUtterance?
    override init() { super.init(); synth.delegate = self }
    func stop() { utterance = nil; active = nil; synth.stopSpeaking(at: .immediate) }
    func toggle(_ message: Message) {
        let wasActive = active == message.id
        stop()
        guard !wasActive else { return }
        let next = AVSpeechUtterance(string: message.text)
        active = message.id
        utterance = next
        synth.speak(next)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.utterance === utterance { self.active = nil; self.utterance = nil } }
    }
}

private struct ReplyActions: View {
    let message: Message
    let finished: Date?
    let reader: ReplyReader
    @State private var copied = false
    var body: some View {
        HStack(spacing: 0) {
            Button { UIPasteboard.general.string = message.text; copied = true } label: {
                Image(systemName: copied ? "checkmark" : "square.on.square").frame(width: 34, height: 44)
            }.accessibilityLabel("复制回复")
            Button { reader.toggle(message) } label: {
                Image(systemName: reader.active == message.id ? "stop.fill" : "speaker.wave.2").frame(width: 34, height: 44)
            }.accessibilityLabel(reader.active == message.id ? "停止朗读" : "朗读回复")
            ShareLink(item: message.text) {
                Image(systemName: "square.and.arrow.up").frame(width: 34, height: 44)
            }.accessibilityLabel("分享回复")
            if let finished { Text(finished, style: .time).font(.caption).padding(.leading, 4) }
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .task(id: copied) {
            if copied { try? await Task.sleep(for: .seconds(2)); copied = false }
        }
    }
}
