import SwiftUI
import CryptoKit
import Combine

enum ChatSendMode: String, CaseIterable {
    case immediate = "steer"
    case queued = "queue"

    static let preferenceKey = "orbit.defaultSendMode"

    var title: String { self == .immediate ? "立刻发送" : "排队发送" }
    var alternate: Self { self == .immediate ? .queued : .immediate }
}

struct Message: Identifiable, Codable, Equatable { let id, role: String; var text: String; var append: Bool?; var images: [String]?; var files: [String]? }
private extension Message {
    var canReadAloud: Bool { role == "assistant" && !id.hasPrefix("tool-image/") && !text.isEmpty }
}

struct QueuedMessage: Identifiable, Decodable {
    struct FileRef: Decodable { let name: String }
    let id, mode, text: String
    let image: String?
    var images: [String]?
    var files: [FileRef]?
    var imageIDs: [String] { images ?? image.map { [$0] } ?? [] }
    let failed: Bool?
    var sendNow: Bool?
}
struct ReplySuggestion: Decodable {
    let replyId, text: String
}
struct ToolPermission: Decodable, Identifiable {
    let id, title: String
    let detail: String?
    let options: [Decision]
    struct Decision: Decodable { let optionId, name, kind: String }
}
struct Writer: Decodable {
    var permissions: [ToolPermission]?
    var suggestion: ReplySuggestion?
    var state: String
    var lease: String?
    var outbox: [QueuedMessage]?
    var delivering: String?
    var deliveringMessageId: String?
    var serialDelivery: Bool?
    var receipts: [String: String]?

    var waitingItems: [QueuedMessage] {
        var blocked = false
        return (outbox ?? []).filter { item in
            blocked = blocked || item.failed == true
            return blocked || item.mode == "queue"
        }
    }
}
struct Batch: Decodable { let reset: Bool; let cursor: String; let changes: [Message]; let writer: Writer }
struct Option: Decodable, Identifiable {
    var id: String { configId }
    let configId, currentValue: String
    let options: [Choice]
    struct Choice: Decodable { let value, name: String; let description: String? }
    var currentName: String {
        options.first { $0.value == currentValue }.map(display) ?? currentValue
    }
    var label: String {
        switch id { case "mode": "操作批准"; case "model": "模型"; case "reasoning_effort": "思考程度"; default: "速度" }
    }
    func display(_ c: Choice) -> String {
        if id == "mode" {
            return ["read-only": "只读", "workspace-write": "请求批准", "agent": "替我批准",
                    "agent-full-access": "完全访问"][c.value] ?? c.name
        }
        if id == "fast-mode" { return c.value == "on" ? "快速" : "普通" }
        if id == "reasoning_effort" {
            return ["low": "低", "medium": "中", "high": "高", "xhigh": "极高"][c.value] ?? c.name
        }
        return c.name
    }
}
struct Live: Decodable {
    var permissions: [ToolPermission]?
    struct Activity: Decodable, Identifiable, Equatable {
        let id, title, status: String
        let kind: String?

        var icon: String {
            switch kind {
            case "execute": "terminal"
            case "read": "doc.text"
            case "edit": "pencil"
            case "search": "magnifyingglass"
            case "fetch": "globe"
            default: "wrench"
            }
        }

        var caption: String {
            let verb = switch status {
            case "in_progress": kind == "execute" ? "正在运行" : "进行中"
            case "completed": kind == "execute" ? "已运行" : "已完成"
            case "failed": "失败"
            case "pending": "等待"
            case "paused": "已暂停"
            case "cancelled": "已取消"
            default: ""
            }
            let name = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            return verb.isEmpty ? name : verb + " " + name
        }
    }
    let activity: [Activity]?
    var latestActivityId: String?
    let version: UInt64
    let activeTurn: UInt64?
    let phase: String
    let messageId: String?
    var text: String?
    let append: Bool?
    let epoch: UInt64?
    let options: [Option]?
    let planMode, canSetGoal, canListPlugins: Bool?

    func overlayReply(on rows: inout [Message]) {
        // An interrupted stream can end without ever producing a history row.
        // Once idle, the persisted transcript alone determines what was kept.
        guard phase != "idle", let id = messageId, let text, !text.isEmpty else { return }
        if let index = rows.firstIndex(where: { $0.id == id }) {
            let saved = rows[index].text
            if text.hasPrefix(saved) && text.utf8.count > saved.utf8.count { rows[index].text = text }
        } else {
            rows.append(Message(id: id, role: "assistant", text: text))
        }
    }
}
private struct Pending: Codable {
    let requestId, text: String
    var mode: String?
    var image: DraftImage? // Pending sends saved by older clients.
    var images: [DraftImage]?
    var files: [DraftFile]?
    var pictures: [DraftImage] { images ?? image.map { [$0] } ?? [] }
}

private struct OutgoingMessage {
    let requestID: String
    let text: String
    let imageIDs: [String]
    let fileNames: [String]
    var afterID: String?
    let historyAnchor: String?
    var messageID: String?
    var id: String { messageID ?? "sending/" + requestID }
}

@MainActor @Observable private final class Chat {
    let core: Connection
    let base: String
    private let pendingKey: String
    private let pendingFile: URL
    var images: [DraftImage] = []
    var files: [DraftFile] = []
    var loadingAttachment = false
    var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }
    var hasDraft: Bool { hasAttachments || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canSend: Bool { hasDraft && !action && !loadingAttachment && writer.lease != nil && (writer.state == "ready" || (core.chatDelivery && writer.state == "busy")) }
    struct Timing { let duration: Int; let finished: Date }
    var timings: [String: Timing] = [:]
    private var turnStart: Date?
    var history: [Message] = []
    var writer = Writer(state: "loading")
    var live: Live?
    var pending: Pending?
    private var currentReplySuggestion: String? {
        guard !hasAttachments, !loadingAttachment, pending == nil, !action,
              writer.state == "ready", writer.lease != nil, live?.phase == "idle",
              syncError == nil, streamError == nil, outgoing.isEmpty,
              let suggestion = writer.suggestion, !suggestion.text.isEmpty,
              let last = history.last, last.role == "assistant", last.id == suggestion.replyId else { return nil }
        return suggestion.text
    }

    var suggestionText: String? {
        draft.isEmpty ? currentReplySuggestion : nil
    }

    func acceptSuggestionOnSpace(previous: String, input: String) {
        guard previous.isEmpty, draft == input, input.unicodeScalars.count == 1,
              input.unicodeScalars.first?.properties.generalCategory == .spaceSeparator,
              let suggestion = currentReplySuggestion else { return }
        draft = suggestion
    }

    var draft = ""
    var action = false
    var waiting = false
    var notice: String?
    var syncError: String?
    var streamError: String?
    var syncDisconnected = false
    var streamDisconnected = false
    private var cursor = ""
    private let sessionID: String
    private var restoredHistory = false
    private var outgoing: [OutgoingMessage] = []
    private var writeGeneration = 0
    let replyUpdates = PassthroughSubject<(baseline: Bool, rows: [Message]), Never>()
    var revision = 0
    init(core: Connection, id: String) {
        self.core = core
        sessionID = id
        base = "v1/sessions/\(id)/"
        let scope = core.record.credentials.ticket + "/" + id
        pendingKey = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        pendingFile = URL.applicationSupportDirectory.appending(path: "Unconfirmed", directoryHint: .isDirectory).appending(path: pendingKey)
        if let data = try? Data(contentsOf: pendingFile) { pending = try? JSONDecoder().decode(Pending.self, from: data) }
        if pending == nil { pending = Vault.load(pendingKey) }
    }
    var messages: [Message] {
        var result = history
        live?.overlayReply(on: &result)
        for item in outgoing where !result.contains(where: { $0.id == item.id }) {
            let anchor = item.afterID.flatMap { id in result.lastIndex { $0.id == id } }
                ?? item.historyAnchor.flatMap { id in result.lastIndex { $0.id == id } }
            let position = anchor.map { $0 + 1 } ?? 0
            result.insert(Message(id: item.id, role: "user", text: item.text, images: item.imageIDs, files: item.fileNames), at: position)
        }
        return result
    }

    private func showOutgoing(_ id: String, text: String, images: [String], files: [String]) {
        guard !outgoing.contains(where: { $0.requestID == id }) else { return }
        let anchor = messages.last?.id
        outgoing.append(OutgoingMessage(requestID: id, text: text, imageIDs: images, fileNames: files, afterID: anchor, historyAnchor: history.last?.id))
        revision += 1
    }

    private func resolveOutgoing(_ requestID: String, as messageID: String?) {
        guard let i = outgoing.firstIndex(where: { $0.requestID == requestID }) else { return }
        let oldID = outgoing[i].id
        let anchor = messageID ?? outgoing[i].afterID
        for j in outgoing.indices where outgoing[j].afterID == oldID { outgoing[j].afterID = anchor }
        if let messageID, !history.contains(where: { $0.id == messageID }) {
            outgoing[i].messageID = messageID
        } else {
            outgoing.remove(at: i)
        }
    }

    private func clearPending() {
        try? FileManager.default.removeItem(at: pendingFile)
        Vault.remove(pendingKey)
        pending = nil
    }
    func follow() async {
        var firstSync = true
        if !restoredHistory {
            let saved = await core.cache.transcript(sessionID)
            guard !Task.isCancelled, core.isPaired else { return }
            restoredHistory = true
            if let saved {
                history = saved.messages
                replyUpdates.send((true, saved.messages))
                cursor = saved.cursor
                revision += 1
            }
        }
        while !Task.isCancelled {
            let generation = writeGeneration
            do {
                let batch: Batch = try await core.request(base + "updates", ["cursor": cursor])
                guard !Task.isCancelled else { return }
                // Older hosts do not return delivery IDs. Only match new history rows
                // on those hosts, consuming one local send per matching user message.
                let legacyEchoes = batch.writer.receipts == nil && !outgoing.isEmpty
                let previousIDs = legacyEchoes ? Set(history.map(\.id)) : []
                let saveHistory = cursor != batch.cursor || !batch.changes.isEmpty || (batch.reset && !history.isEmpty)
                if batch.reset {
                    if batch.changes.isEmpty && !history.isEmpty { revision += 1 }
                    history = []
                }
                if !batch.changes.isEmpty {
                    var index = Dictionary(uniqueKeysWithValues: history.indices.map { (history[$0].id, $0) })
                    for change in batch.changes {
                        if let i = index[change.id] {
                            if change.append == true {
                                history[i].text += change.text
                                if let images = change.images { history[i].images = (history[i].images ?? []) + images }
                                if let files = change.files { history[i].files = (history[i].files ?? []) + files }
                            } else { history[i] = change }
                        } else { index[change.id] = history.count; history.append(change) }
                    }
                    let replies = batch.changes.compactMap { change in index[change.id].map { history[$0] } }
                    replyUpdates.send((firstSync, replies))
                    revision += 1
                }
                firstSync = false
                for item in outgoing {
                    let inFlight = batch.writer.delivering == item.requestID ? batch.writer.deliveringMessageId : nil
                    if let id = batch.writer.receipts?[item.requestID] ?? inFlight ?? item.messageID {
                        resolveOutgoing(item.requestID, as: id)
                    }
                }
                if legacyEchoes {
                    for row in batch.changes where row.role == "user" && !previousIDs.contains(row.id) {
                        if let item = outgoing.first(where: {
                            $0.messageID == nil && $0.text == row.text && $0.imageIDs == (row.images ?? []) && $0.fileNames == (row.files ?? [])
                        }) { resolveOutgoing(item.requestID, as: row.id) }
                    }
                }
                cursor = batch.cursor
                if generation == writeGeneration { setWriter(batch.writer) }
                if !action, let item = pending, batch.writer.receipts?[item.requestId] != nil {
                    clearPending()
                    draft = ""
                    images = []
                    files = []
                    notice = nil
                }
                syncError = nil
                syncDisconnected = false
                core.refreshHostAfterSync()
                if saveHistory { await core.cache.save(history, cursor: cursor, for: sessionID) }
            } catch {
                guard !Task.isCancelled, core.isPaired else { return }
                syncDisconnected = error is URLError
                if let failure = error as? OrbitFailure {
                    syncError = failure.code == "core_busy" ? "电脑正忙，稍后自动重试。" : failure.message
                    if failure.status == 404 || failure.status == 401 {
                        history = []
                        cursor = ""
                        setWriter(Writer(state: "loading"))
                        revision += 1
                        await core.cache.forgetTranscript(sessionID)
                        if failure.code == "session_missing" || failure.status == 401 { return }
                    }
                } else if let network = error as? URLError {
                    syncError = OrbitHTTP.connectionMessage(network) + "正在重连。"
                } else {
                    syncError = "无法读取同步结果。\(error.localizedDescription)"
                }
            }
            try? await Task.sleep(for: .seconds(syncDisconnected ? 2 : (syncError == nil ? 3 : 5)))
        }
    }
    func stream(lease: String) async {
        // Keep the visible fragment and byte offset across reconnects. setWriter
        // clears both when a different lease takes over.
        var version: UInt64 = 0
        while !Task.isCancelled && writer.lease == lease {
            do {
                let previous = live
                var event: Live = try await core.request(base + "live", ["lease": lease, "after": version,
                    "epoch": previous?.epoch ?? 0, "offset": previous?.text?.utf8.count ?? 0])
                guard !Task.isCancelled, writer.lease == lease else { return }
                if version != event.version {
                    if event.latestActivityId == nil, let steps = event.activity {
                        let changed = steps.last { step in
                            previous?.activity?.contains(step) != true
                        }
                        event.latestActivityId = changed?.id ?? previous?.latestActivityId
                    }
                    if event.append == true { event.text = (previous?.text ?? "") + (event.text ?? "") }
                    live = event
                    if event.phase != "idle", let id = event.messageId, let text = event.text, !text.isEmpty,
                       previous?.messageId != id || previous?.text != text {
                        replyUpdates.send((false, [Message(id: id, role: "assistant", text: text)]))
                    }
                    if event.phase == "idle" {
                        if let began = turnStart, let id = event.messageId {
                            let now = Date()
                            timings[id] = Timing(duration: max(0, Int(now.timeIntervalSince(began))), finished: now)
                        }
                        turnStart = nil
                    } else if previous?.phase == "idle" {
                        turnStart = Date()
                    } else if let old = previous?.activeTurn, let current = event.activeTurn, old != current {
                        turnStart = Date()
                    }
                    revision += 1
                }
                version = event.version
                streamError = nil
                streamDisconnected = false
                try await Task.sleep(for: .milliseconds(90))
            } catch {
                guard !Task.isCancelled, core.isPaired, writer.lease == lease else { return }
                streamDisconnected = error is URLError
                if let network = error as? URLError {
                    streamError = OrbitHTTP.connectionMessage(network) + "正在恢复实时回复。"
                    // Reconfirm the current snapshot without waiting a full idle poll.
                    version = 0
                } else {
                    streamError = (error as? OrbitFailure)?.message ?? "无法读取实时回复，正在重试。"
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    private func setWriter(_ next: Writer) {
        if writer.lease != next.lease {
            live = nil
            streamError = nil
            streamDisconnected = false
            turnStart = nil
        }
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
    var permissions: [ToolPermission] {
        guard writer.lease != nil else { return [] }
        if let live { return live.permissions ?? [] }
        return writer.permissions ?? []
    }
    var responding = false
    func respond(to request: ToolPermission, option: String) async {
        guard !responding, let lease = writer.lease,
              permissions.contains(where: { $0.id == request.id }) else { return }
        responding = true
        defer { responding = false }
        do {
            let _: Bool = try await core.request(base + "permission", ["lease": lease, "id": request.id, "optionId": option])
            guard writer.lease == lease else { return }
            writeGeneration += 1
            live?.permissions?.removeAll { $0.id == request.id }
            writer.permissions?.removeAll { $0.id == request.id }
            notice = nil
        } catch { notice = error.localizedDescription }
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
                guard pending != nil || ((!text.isEmpty || hasAttachments) && text.utf8.count <= 32768) else {
                    notice = "请输入不超过 32 KB 的消息。"; return
                }
                if pending == nil && live?.canSetGoal == true && text.split(whereSeparator: \.isWhitespace).first == "/goal" {
                    let objective = text.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !hasAttachments else { notice = "请先移除附件，目标只支持文字。"; return }
                    guard objective.utf16.count <= 4000 else {
                        notice = "目标最多 4000 个字符。"; return
                    }
                }
                let requestedMode = body["mode"] as? String ?? ChatSendMode.immediate.rawValue
                let mode = writer.serialDelivery == true ? ChatSendMode.queued.rawValue : requestedMode
                let item = pending ?? Pending(requestId: UUID().uuidString, text: text,
                                              mode: core.chatDelivery ? mode : nil, images: images, files: files)
                try FileManager.default.createDirectory(at: pendingFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(item).write(to: pendingFile, options: [.atomic, .completeFileProtection])
                pending = item
                let showInTranscript = item.mode != "queue" || writer.state == "ready"
                if showInTranscript {
                    let imageIDs = item.pictures.map { SHA256.hash(data: $0.jpeg).map { String(format: "%02x", $0) }.joined() }
                    showOutgoing(item.requestId, text: item.text, images: imageIDs, files: item.files?.map(\.name) ?? [])
                }
                fields["text"] = item.text
                fields["requestId"] = item.requestId
                fields["mode"] = item.mode
                let blocks = item.pictures.map { ["type": "image", "mimeType": "image/jpeg", "data": $0.jpeg.base64EncodedString()] }
                if blocks.count == 1 { fields["image"] = blocks[0] }
                if blocks.count > 1 { fields["images"] = blocks }
                if let files = item.files, !files.isEmpty {
                    fields["files"] = files.map { ["name": $0.name, "data": $0.data.base64EncodedString()] }
                }
                struct Receipt: Decodable { let messageId, id, image: String?; let images: [String]?; let files: [QueuedMessage.FileRef]? }
                let ack: Receipt = try await core.request(base + path, fields)
                if let id = ack.messageId { resolveOutgoing(item.requestId, as: id) }
                if !showInTranscript, item.mode == "queue", let id = ack.id, writer.receipts?[id] == nil,
                   !(writer.outbox ?? []).contains(where: { $0.id == id }) {
                    writer.outbox = (writer.outbox ?? []) + [QueuedMessage(id: id, mode: item.mode ?? "steer", text: item.text, image: ack.image, images: ack.images, files: ack.files, failed: false)]
                }
                clearPending()
                images = []
                files = []
                revision += 1
                draft = ""
                writeGeneration += 1
                writer.state = "busy"
            } else {
                let _: Bool = try await core.request(base + path, fields)
                if path == "config", let key = body["configId"] as? String, ["model", "reasoning_effort"].contains(key), let value = body["value"] as? String {
                    UserDefaults.standard.set(value, forKey: "orbit.last." + key)
                }
                if path == "release" { writeGeneration += 1; setWriter(Writer(state: "available")) }
                if path == "outbox", body["action"] as? String == "remove", let id = body["id"] as? String {
                    resolveOutgoing(id, as: nil)
                }
                if path == "outbox", body["action"] as? String == "sendNow",
                   let id = body["id"] as? String, let index = writer.outbox?.firstIndex(where: { $0.id == id }) {
                    writer.outbox?[index].sendNow = true
                    writeGeneration += 1
                }
            }
            notice = nil
        } catch {
            if let failure = error as? OrbitFailure, [400, 413, 429, 507].contains(failure.status), path == "prompts", let item = pending {
                resolveOutgoing(item.requestId, as: nil)
                draft = item.text; images = item.pictures; files = item.files ?? []
                clearPending()
            }
            if !Task.isCancelled { notice = error.localizedDescription }
        }
    }
}

struct ChatView: View {
    @AppStorage(ChatSendMode.preferenceKey) private var sendMode = ChatSendMode.immediate
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var chatAccent: Color {
        colorScheme == .dark ? .orange : Color(red: 0.67, green: 0.29, blue: 0.04)
    }
    let conversation: Conversation
    let context: String
    let projectID: String
    let creationFields: [String: String]?
    let created: (Conversation) -> Void
    @State private var openedFromCreate: Bool
    @State private var createAttempt = 0
    @State private var creationError: String?
    @Environment(RecentHistory.self) private var recentHistory
    @State private var preview: ProjectHTML?
    @State private var chat: Chat
    @State private var taking = false
    @State private var showApprovalSettings = false
    @State private var showPermissions = false
    @State private var showOptions = false
    @State private var showQueue = false
    @State private var showAttachments = false
    @State private var showPlugins = false
    @State private var reader = ReplyReader()
    @State private var dictation = ChatDictation()
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var phase
    init(core: Connection, conversation: Conversation, project: Project, host: String, creationFields: [String: String]? = nil, created: @escaping (Conversation) -> Void = { _ in }) {
        _openedFromCreate = State(initialValue: creationFields != nil)
        self.creationFields = creationFields
        self.created = created
        self.context = host + " · " + project.name
        self.projectID = project.id
        self.conversation = conversation
        _chat = State(initialValue: Chat(core: core, id: conversation.id))
    }
    var body: some View {
        VStack(spacing: 0) {
            Transcript(chat: chat, reader: reader, dictating: dictation.phase != .idle)
                .contentShape(Rectangle())
                .onTapGesture { composing = false }
                .environment(\.openURL, OpenURLAction { url in
                    guard let file = ProjectHTML(previewURL: url) else { return .systemAction }
                    preview = file
                    return .handled
                })
            controls.padding(.horizontal, 11).padding(.vertical, 6)
        }
        .overlayPreferenceValue(ComposerBounds.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let bounds = geometry[anchor]
                    QuickPromptWheel(availableHeight: bounds.minY) { prompt in
                        if !chat.draft.isEmpty && !chat.draft.hasSuffix("\n") { chat.draft += "\n" }
                        chat.draft += prompt.text
                        composing = true
                    }
                    .accessibilityHidden(showAttachments)
                    if chat.core.chatDelivery && creationFields == nil {
                        attachments(bounds: bounds, size: geometry.size)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onChange(of: phase) { _, phase in
            if phase == .background || (phase == .inactive && dictation.phase != .authorizing) {
                dictation.cancel()
            }
        }
        .task(id: conversation.id) {
            if creationFields == nil { recentHistory.open(host: chat.core.record.originKey, project: projectID, conversation: conversation.id) }
            if !chat.core.modern { _ = try? await chat.core.refreshHost() }
        }
        .sheet(item: $preview) { file in
            HTMLPreview(core: chat.core, projectID: projectID, file: file)
        }
        .sheet(isPresented: $showPlugins) {
            ChatPluginsSheet(load: {
                guard let lease = chat.writer.lease else { throw OrbitFailure(message: "请先接手这段对话。") }
                return try await chat.core.request(chat.base + "plugins", ["lease": lease])
            }, select: { reference in
                if !chat.draft.isEmpty && chat.draft.last?.isWhitespace == false { chat.draft += " " }
                chat.draft += reference + " "
                composing = true
            })
        }
        .tint(chatAccent)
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
                        Button("交还电脑", systemImage: "desktopcomputer") { Task { await chat.perform("release") } }
                            .disabled(chat.action || chat.writer.state != "ready")
                    } label: { Image(systemName: "ellipsis").frame(minWidth: 32) }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .task(id: "\(phase == .active)-\(createAttempt)") {
            guard phase == .active else { taking = false; return }
            if let creationFields {
                creationError = nil
                do {
                    let row: Conversation = try await chat.core.request("v1/projects/\(projectID)/sessions", creationFields)
                    try Task.checkCancellation()
                    let connected = Chat(core: chat.core, id: row.id)
                    connected.draft = chat.draft
                    chat = connected
                    created(row)
                } catch {
                    if !Task.isCancelled { creationError = error.localizedDescription }
                    return
                }
            }
        }
        // Replacing the connection restarts only reads. Creating a session is
        // a separate operation, with its own request ID and retry action.
        .task(id: "\(phase == .active)-\(creationFields == nil)-\(chat.core.refreshGeneration)") {
            if phase == .active, creationFields == nil { await chat.follow() }
        }
        .task(id: taking) { if taking { await chat.takeover(); taking = false } }
        .task(id: "\(chat.writer.lease ?? "")-\(phase == .active)-\(chat.core.modern)-\(chat.core.refreshGeneration)") {
            if phase == .active, chat.core.modern, let lease = chat.writer.lease { await chat.stream(lease: lease) }
        }
        .sheet(isPresented: $showQueue) {
            NavigationStack {
                List(chat.writer.waitingItems) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        if !item.text.isEmpty { Text(item.text).lineLimit(3) }
                        ForEach(Array((item.files ?? []).enumerated()), id: \.offset) { _, file in
                            Label(file.name, systemImage: "paperclip")
                        }
                        ForEach(Array(item.imageIDs.enumerated()), id: \.offset) { _, image in
                            ConversationImage(core: chat.core, path: chat.base + "images/" + image)
                        }
                        HStack {
                            Text(item.failed == true ? "投递未确认" : chat.writer.delivering == item.id ? "正在投递" : item.mode == "steer" || item.sendNow == true ? "等待插队" : "排队中")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            if item.failed == true {
                                Button("重试") { Task { await chat.perform("outbox", body: ["id": item.id, "action": "retry"]) } }
                            } else if chat.core.outboxSendNow, chat.writer.serialDelivery != true, item.mode == "queue", item.sendNow != true, chat.writer.delivering != item.id {
                                Button("立刻发送") { Task { await chat.perform("outbox", body: ["id": item.id, "action": "sendNow"]) } }
                                    .disabled(chat.action)
                            }
                            Button("移除") { Task { await chat.perform("outbox", body: ["id": item.id, "action": "remove"]) } }
                                .disabled(chat.writer.delivering == item.id)
                        }.buttonStyle(.borderless)
                    }
                }
                .navigationTitle("待发送消息").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showQueue = false } }
                .safeAreaInset(edge: .bottom) { if let notice = chat.notice { Text(notice).font(.footnote) } }
                .task {
                    if !chat.core.outboxSendNow { _ = try? await chat.core.refreshHost() }
                }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showApprovalSettings) {
            NavigationStack {
                Form {
                    permissionSettings
                    if let notice = chat.notice { Text(notice).font(.footnote) }
                }
                .navigationTitle(projectID.hasPrefix("agy-") ? "Antigravity 操作批准" : "Codex 操作批准")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showApprovalSettings = false } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showPermissions) {
            NavigationStack {
                List {
                    if let note = chat.notice { Text(note).foregroundStyle(.secondary) }
                    ForEach(chat.permissions) { request in
                        Section {
                            if let detail = request.detail {
                                Text(verbatim: detail).font(.footnote.monospaced()).textSelection(.enabled)
                            }
                            ForEach(request.options, id: \.optionId) { choice in
                                Button {
                                    Task { await chat.respond(to: request, option: choice.optionId) }
                                } label: {
                                    Label(choice.name, systemImage: choice.kind.hasPrefix("reject") ? "xmark" : "hand.raised")
                                }
                            }
                            if !request.options.contains(where: { $0.kind.hasPrefix("reject") }) {
                                Button("取消这项操作") { Task { await chat.respond(to: request, option: "") } }
                            }
                        } header: { Text(verbatim: request.title) }
                    }
                    if chat.permissions.isEmpty { Text("没有待批准的操作") }
                }
                .disabled(chat.responding)
                .navigationTitle("待批准操作").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showPermissions = false } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showOptions) {
            NavigationStack {
                Form {
                    ForEach((chat.live?.options ?? []).filter { $0.id != "mode" }) { option in
                        Picker(option.label, selection: Binding(get: { option.currentValue }, set: { value in
                            Task { await chat.perform("config", body: ["configId": option.id, "value": value]) }
                        })) {
                            ForEach(option.options, id: \.value) { c in Text(option.display(c)).tag(c.value) }
                        }.disabled(chat.action || chat.writer.state != "ready")
                    }
                    if chat.live?.options?.contains(where: { $0.id == "fast-mode" }) == true {
                        Text("快速模式会增加用量。").font(.footnote).foregroundStyle(.secondary)
                    }
                    NavigationLink("操作批准") {
                        Form {
                            permissionSettings
                            if let notice = chat.notice { Text(notice) }
                        }.navigationTitle("操作批准")
                    }
                    if let notice = chat.notice { Text(notice) }
                }
                .navigationTitle("会话设置").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showOptions = false } }
            }.presentationDetents([.medium, .large])
        }
    }
    @ViewBuilder private var permissionSettings: some View {
        Section("操作批准") {
            if let mode = chat.live?.options?.first(where: { $0.id == "mode" }) {
                ForEach(mode.options, id: \.value) { choice in
                    Button {
                        Task { await chat.perform("config", body: ["configId": mode.id, "value": choice.value]) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(mode.display(choice))
                                let hint = ["workspace-write": "写入工作区外的文件或联网前询问",
                                            "read-only": "修改文件或联网前询问",
                                            "agent": "由 Codex 审查，可能有风险时询问",
                                            "agent-full-access": "可访问电脑上的文件和网络，风险较高"][choice.value] ?? choice.description
                                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if mode.currentValue == choice.value { Image(systemName: "checkmark") }
                        }
                    }.tint(choice.value == "agent-full-access" ? .orange : .primary)
                     .disabled(chat.action || chat.writer.state != "ready")
                }
                Link("了解 Codex 操作批准", destination: URL(string: "https://developers.openai.com/codex/agent-approvals-security")!)
            } else if projectID.hasPrefix("agy-") {
                Text("遵循 Antigravity 在电脑上的权限规则。需要你决定时，聊天页会显示待批准操作。")
                Link("Antigravity 权限说明", destination: URL(string: "https://antigravity.google/docs/ide/extensions/acp/#permissions")!)
            } else {
                Text("电脑尚未提供可切换的批准模式。").foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var controls: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let note = chat.notice ?? chat.syncError ?? chat.streamError {
                HStack {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                    if chat.syncDisconnected || chat.streamDisconnected {
                        Button("立即重连") { chat.core.reconnect() }
                            .font(.footnote.weight(.semibold)).fixedSize()
                            .frame(minHeight: 44)
                    }
                }
            }
            if !chat.permissions.isEmpty {
                Button { composing = false; showPermissions = true } label: {
                    Label("待批准操作（\(chat.permissions.count)）", systemImage: "hand.raised.fill")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.borderedProminent)
            }
            switch chat.writer.state {
            case "available":
                Button { taking.toggle() } label: {
                    Label(taking ? (chat.waiting ? "等待电脑释放 · 取消" : "正在接手 · 取消") : "接着问", systemImage: taking ? "clock" : "arrow.turn.down.right")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            case "loading" where !openedFromCreate, "opening" where !openedFromCreate:
                if chat.syncError == nil { ProgressView("正在同步会话") }
            case "loading", "opening", "ready", "busy":
                if let creationError {
                    Button(creationError + " · 重试") { createAttempt += 1 }
                } else if chat.writer.lease == nil && openedFromCreate {
                    Text(creationFields == nil ? "正在同步会话" : "正在创建会话").font(.footnote).foregroundStyle(.secondary)
                }
                let queue = chat.writer.waitingItems
                if !queue.isEmpty {
                    Button { showQueue = true } label: {
                        Label(queue.contains(where: { $0.failed == true }) ? "投递未确认 · 查看待发送消息" : "待发送（\(queue.count)）", systemImage: "list.bullet")
                    }.font(.footnote)
                }
                if chat.pending != nil && chat.action {
                    ProgressView("正在发送")
                } else if let pending = chat.pending {
                    Text(pending.text.isEmpty ? pending.files?.first?.name ?? "图片" : pending.text).lineLimit(2)
                    Button("重试同一条") { Task { await chat.perform("prompts") } }
                        .disabled(chat.action || (!chat.core.chatDelivery && chat.writer.state != "ready"))
                } else {
                    composer
                }
            case "readOnly": Label("只读 · 可在电脑管理页开启「允许提问」", systemImage: "eye").font(.footnote)
            case "occupied": Text("其他设备正在提问，仍可跟读").font(.footnote)
            default: ProgressView(chat.writer.state == "loading" ? "正在同步会话" : "正在连接会话")
            }
        }
    }

    private func attachments(bounds: CGRect, size: CGSize) -> some View {
        @Bindable var chat = chat
        return ChatAttachmentPicker(bounds: bounds, size: size, limit: chat.core.multiImage ? 9 : 1,
                                    allowFiles: chat.core.chatFiles, isOpen: $showAttachments, images: $chat.images,
                                    files: $chat.files, notice: $chat.notice, loading: $chat.loadingAttachment,
                                    planMode: chat.live?.planMode, canChangePlan: canChangePlan,
                                    togglePlan: togglePlan, choosePlugin: chat.live?.canListPlugins == true ? { showPlugins = true } : nil,
                                    pursueGoal: chat.live?.canSetGoal == true ? {
            guard !chat.hasAttachments else { chat.notice = "请先移除附件，目标只支持文字。"; return }
            if chat.draft.split(whereSeparator: \.isWhitespace).first != "/goal" {
                chat.draft = "/goal " + chat.draft
            }
            composing = true
        } : nil)
    }

    private var canChangePlan: Bool {
        !chat.action && chat.writer.state == "ready" && (chat.writer.outbox ?? []).isEmpty
    }

    private func togglePlan() {
        guard let enabled = chat.live?.planMode, canChangePlan else { return }
        Task { await chat.perform("config", body: ["configId": "collaboration_mode", "value": enabled ? "default" : "plan"]) }
    }

    private var composer: some View {
        @Bindable var chat = chat
        let options = chat.live?.options ?? []
        let model = options.first { $0.id == "model" }?.currentName
        let effort = options.first { $0.id == "reasoning_effort" }?.currentName
        let stopTurn = !chat.hasDraft && !chat.action && !chat.loadingAttachment ? chat.live?.activeTurn : nil
        let listening = dictation.phase != .idle
        let voiceInput = !composing && chat.draft.isEmpty
        let enabled = !listening && (chat.canSend || stopTurn != nil)

        return VStack(alignment: .leading, spacing: 0) {
            if chat.live?.planMode == true {
                Button(action: togglePlan) {
                    Label("方案模式", systemImage: "list.bullet").font(.footnote.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(chatAccent.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain).padding(.leading, 8).padding(.top, 4)
                .accessibilityHint("关闭方案模式").disabled(!canChangePlan)
            }
            if chat.loadingAttachment {
                ProgressView("正在读取附件")
                    .font(.footnote)
                    .padding(10)
            } else if chat.hasAttachments {
                DraftAttachmentsView(images: $chat.images, files: $chat.files, side: verticalSizeClass == .compact ? 64 : 110)
            }

            let suggestion = chat.suggestionText
            ZStack(alignment: .topLeading) {
                if listening {
                    VStack(alignment: .leading, spacing: 3) {
                        if !dictation.preview.isEmpty {
                            Text(verbatim: dictation.preview).lineLimit(4)
                        }
                        Text(dictation.hint)
                            .font(.footnote)
                            .foregroundStyle(dictation.cancelling ? Color.red : .secondary)
                    }
                } else if let suggestion {
                    (Text(verbatim: suggestion) + Text("  按空格接受").font(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextField(suggestion == nil ? (voiceInput ? "按住说话，松开转文字" : "在 \(chat.core.name) 上工作") : "",
                          text: $chat.draft, axis: .vertical)
                    .onChange(of: chat.draft) { previous, input in
                        chat.acceptSuggestionOnSpace(previous: previous, input: input)
                    }
                    .focused($composing)
                    .accessibilityIdentifier("compose")
                    .accessibilityLabel("消息")
                    .accessibilityHint(suggestion.map { "建议：\($0)。按空格接受。" } ?? "")
                    .lineLimit(1...6)
                    .opacity(listening ? 0 : 1)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
            .onTapGesture { composing = true }
            .overlay {
                if voiceInput {
                    DictationTouchSurface(type: {
                        if dictation.phase == .idle { composing = true }
                    }, begin: {
                        guard phase == .active else { return }
                        chat.notice = nil
                        dictation.begin(stopReading: reader.stop, onText: { text in
                            if self.chat.draft.isEmpty { self.chat.draft = text }
                        }, onNotice: { self.chat.notice = $0 })
                    }, drag: { cancel in
                        if dictation.phase == .recording { dictation.cancelling = cancel }
                    }, release: { dictation.release(cancelled: $0) })
                    .accessibilityHidden(true)
                    .onDisappear { dictation.cancel() }
                }
            }

            HStack(spacing: 0) {
                if chat.core.chatDelivery && creationFields == nil {
                    Button { showAttachments.toggle() } label: {
                        Image(systemName: "plus").font(.title2).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("添加附件").accessibilityIdentifier("添加图片")
                    .disabled(chat.loadingAttachment || chat.action)
                }
                if model != nil || effort != nil {
                    Button { showOptions = true } label: {
                        HStack(spacing: 4) {
                            if let model { Text(model).fontWeight(.medium) }
                            if let effort { Text(effort).foregroundStyle(.secondary) }
                        }
                        .font(.subheadline).lineLimit(1)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("会话设置")
                    .accessibilityValue([model, effort].compactMap { $0 }.joined(separator: "，"))
                }

                Spacer(minLength: 0)

                if let speed = options.first(where: { $0.id == "fast-mode" }) {
                    Button { showOptions = true } label: {
                        Image(systemName: speed.currentValue == "on" ? "bolt.fill" : "bolt")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("调整速度")
                    .accessibilityValue(speed.currentName)
                }
                if chat.writer.lease != nil {
                    Button { composing = false; showApprovalSettings = true } label: {
                        Image(systemName: "gearshape").frame(width: 44, height: 44)
                    }.accessibilityLabel("操作批准设置")
                }
                Button {
                    composing = false
                    if let stopTurn {
                        Task { await chat.perform("stop", body: ["turn": stopTurn]) }
                    } else {
                        Task { await chat.perform("prompts", body: ["mode": sendMode.rawValue]) }
                    }
                } label: {
                    Image(systemName: stopTurn == nil ? "arrow.up" : "stop.fill")
                        .font(.body.bold())
                        .foregroundStyle(enabled ? Color(uiColor: .systemBackground) : .secondary)
                        .frame(width: 32, height: 32)
                        .background(enabled ? chatAccent : Color(uiColor: .tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(stopTurn == nil ? "发送" : "停止回复")
                .contextMenu {
                    if chat.core.chatDelivery && chat.writer.serialDelivery != true && chat.canSend {
                        let alternate = sendMode.alternate
                        Button(alternate.title, systemImage: alternate == .immediate ? "arrow.up" : "list.bullet") {
                            composing = false
                            Task { await chat.perform("prompts", body: ["mode": alternate.rawValue]) }
                        }
                    }
                }
                .disabled(!enabled)
            }
            .buttonStyle(.plain)
            .disabled(listening)
            .padding(.horizontal, 2)
        }
        .padding(.vertical, 2)
        .anchorPreference(key: ComposerBounds.self, value: .bounds) { $0 }
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Color(uiColor: .separator)).allowsHitTesting(false) }
        .onChange(of: chat.hasAttachments) { _, hasAttachments in
            if hasAttachments { composing = true }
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
// Keep the physical bottom edge anchored as an image replaces its loader.
// An edge position also works when the last message is outside a lazy stack's viewport.
@available(iOS 18.0, *)
private struct FollowChatEdge: ViewModifier {
    @Binding var follow: Bool
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var userScrolling = false

    func body(content: Content) -> some View {
        content.scrollPosition($position)
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting { userScrolling = true }
                if phase == .idle && userScrolling {
                    follow = context.geometry.contentSize.height - context.geometry.visibleRect.maxY < 80
                    userScrolling = false
                    if follow { position.scrollTo(edge: .bottom) }
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentSize.height - geo.visibleRect.maxY
            } action: { _, distance in
                if userScrolling { follow = distance < 80 }
                else if follow && distance > 2 { position.scrollTo(edge: .bottom) }
            }
            .onChange(of: follow) { _, enabled in
                if enabled && !userScrolling { position.scrollTo(edge: .bottom) }
            }
    }
}

private extension View {
    @ViewBuilder func followChatEdge(_ follow: Binding<Bool>, proxy: ScrollViewProxy, height: CGFloat, revision: Int) -> some View {
        if #available(iOS 18.0, *) { modifier(FollowChatEdge(follow: follow)) }
        else {
            onPreferenceChange(BottomEdge.self) { follow.wrappedValue = $0 < height + 100 }
                .onChange(of: revision) { _, _ in
                    if follow.wrappedValue { proxy.scrollTo("bottom", anchor: .bottom) }
                }
        }
    }
}
struct ReplyNarration {
    private var spoken: [String: String] = [:]
    private(set) var pending: [Message] = []

    mutating func observe(_ rows: [Message], baseline: Bool = false) {
        for row in rows where row.canReadAloud {
            let previous = spoken[row.id] ?? ""
            guard row.text != previous, row.text.hasPrefix(previous) else { continue }
            if let index = pending.firstIndex(where: { $0.id == row.id }) {
                // History may still carry an earlier prefix of the live reply.
                if !pending[index].text.hasPrefix(row.text) { pending[index] = row }
            } else if baseline {
                spoken[row.id] = row.text
            } else {
                pending.append(row)
            }
        }
    }

    mutating func pop() -> Message? {
        guard !pending.isEmpty else { return nil }
        var reply = pending.removeFirst()
        let prefix = spoken.updateValue(reply.text, forKey: reply.id) ?? ""
        reply.text = String(reply.text.dropFirst(prefix.count))
        return reply
    }
}

private struct Transcript: View {
    let chat: Chat
    let reader: ReplyReader
    let dictating: Bool
    @State private var follow = true
    @AppStorage("orbit.autoRead") private var autoRead = false
    @Environment(\.scenePhase) private var phase
    @State private var narration = ReplyNarration()
    @State private var visible = false

    private func resetSpeech() {
        reader.stop()
        narration = ReplyNarration()
        narration.observe(chat.messages, baseline: true)
    }
    @ViewBuilder private func messageImages(_ m: Message) -> some View {
        ForEach(Array((m.images ?? []).enumerated()), id: \.offset) { index, image in
            ConversationImage(core: chat.core, path: chat.base + "images/" + image,
                              thumbnailBounds: m.role == "user" ? CGSize(width: 220, height: 176) : CGSize(width: 260, height: 200),
                              localJPEG: chat.pending.flatMap { m.id == "sending/" + $0.requestId && $0.pictures.indices.contains(index) ? $0.pictures[index].jpeg : nil })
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
                                    VStack(alignment: .trailing, spacing: 6) {
                                        messageImages(m)
                                        ForEach(Array((m.files ?? []).enumerated()), id: \.offset) { _, name in
                                            Label(name, systemImage: "paperclip").font(.subheadline)
                                                .padding(.horizontal, 12).padding(.vertical, 8)
                                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                                        }
                                        if !m.text.isEmpty {
                                            Text(verbatim: m.text)
                                                .foregroundStyle(.primary)
                                                .padding(.horizontal, 15).padding(.vertical, 10)
                                                .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 22))
                                                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22))
                                                .contextMenu {
                                                    Button("复制", systemImage: "doc.on.doc") {
                                                        UIPasteboard.general.string = m.text
                                                    }
                                                }
                                        }
                                    }
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let timing = chat.timings[m.id] {
                                        Text("用时 \(timing.duration) 秒").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    messageImages(m)
                                    if !m.text.isEmpty { AnswerText(text: m.text, core: chat.core, sessionBase: chat.base).lineSpacing(4) }
                                    if m.canReadAloud {
                                        ReplyActions(message: m, finished: chat.timings[m.id]?.finished, reader: reader, dictating: dictating)
                                    }
                                }
                            }
                        }
                        if let live = chat.live, let steps = live.activity,
                           let latest = steps.first(where: { $0.id == live.latestActivityId }) ?? steps.last {
                            ToolActivityView(steps: steps, latest: latest)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(.horizontal, 21).padding(.vertical, 12)
                    .background(GeometryReader { content in Color.clear.preference(key: BottomEdge.self, value: content.frame(in: .named("chat")).maxY) })
                }
                .coordinateSpace(name: "chat").scrollDismissesKeyboard(.interactively)
                .followChatEdge($follow, proxy: proxy, height: size.size.height, revision: chat.revision)
                .overlay(alignment: .bottom) {
                    if !follow {
                        Button {
                            follow = true
                            if #unavailable(iOS 18.0) { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                        }.accessibilityLabel("回到最新消息").padding()
                    }
                }
            }
        }
        .onAppear { visible = true; resetSpeech() }
        .onReceive(chat.replyUpdates) { update in
            guard visible, autoRead, phase == .active else { return }
            narration.observe(update.rows, baseline: update.baseline)
        }
        .task(id: reader.active == nil && !dictating ? narration.pending.first : nil) {
            guard visible, autoRead, phase == .active, reader.active == nil, !dictating,
                  let first = narration.pending.first else { return }
            // Coalesce arriving tokens before handing a phrase to the speech engine.
            if first.text.last?.isPunctuation != true {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
            guard !Task.isCancelled, reader.active == nil, let line = narration.pop() else { return }
            reader.toggle(id: line.id, text: line.text)
        }
        .onChange(of: autoRead) { resetSpeech() }
        .onChange(of: phase) { resetSpeech() }
        .onDisappear { visible = false; resetSpeech() }
        .alert("无法朗读", isPresented: Binding(get: { reader.error != nil }, set: { if !$0 { reader.error = nil } })) {
            Button("好") { reader.error = nil }
        } message: { Text(reader.error ?? "") }
    }
}

private struct ToolActivityView: View {
    let steps: [Live.Activity]
    let latest: Live.Activity
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    activityLine(latest)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(latest.caption)
            .accessibilityValue("\(expanded ? "已展开" : "已折叠")，\(steps.count) 条工具活动")
            .accessibilityIdentifier("tool-activity-summary")

            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(steps) { step in
                        activityLine(step)
                            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                    }
                }
                .padding(.leading, 16)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
                .padding(.leading, 8)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func activityLine(_ step: Live.Activity) -> some View {
        HStack(spacing: 8) {
            Image(systemName: step.icon).frame(width: 16).accessibilityHidden(true)
            Text(step.caption).lineLimit(1).truncationMode(.tail)
        }
    }
}

private struct ReplyActions: View {
    let message: Message
    let finished: Date?
    let reader: ReplyReader
    let dictating: Bool
    @State private var copied = false
    var body: some View {
        HStack(spacing: 0) {
            Button { UIPasteboard.general.string = message.text; copied = true } label: {
                Image(systemName: copied ? "checkmark" : "square.on.square").frame(width: 34, height: 44)
            }.accessibilityLabel("复制回复")
            Button { reader.toggle(id: message.id, text: message.text) } label: {
                Image(systemName: reader.active == message.id ? "stop.fill" : "speaker.wave.2").frame(width: 34, height: 44)
            }.accessibilityLabel(reader.active == message.id ? "停止朗读" : "朗读回复")
                .disabled(dictating)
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
