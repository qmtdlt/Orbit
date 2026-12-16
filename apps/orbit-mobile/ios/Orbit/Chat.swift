import SwiftUI
import CryptoKit
import Combine
import Darwin

enum ChatSendMode: String, CaseIterable {
    case immediate = "steer"
    case queued = "queue"

    static let preferenceKey = "orbit.defaultSendMode"

    var title: String { self == .immediate ? "立刻发送" : "排队发送" }
    var alternate: Self { self == .immediate ? .queued : .immediate }

    // Mirror Core's queuedMessage.waitsForIdle for the send hint and queue controls.
    static func requiresIdle(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "/",
              let name = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace).first else { return false }
        return name.first != "$" && !name.contains("/") && !name.contains("\\")
    }
}

struct Message: Identifiable, Codable, Equatable { let id, role: String; var text: String; var append: Bool?; var images: [String]?; var files: [String]? }
private extension Message {
    var canReadAloud: Bool { role == "assistant" && !id.hasPrefix("tool-image/") && !text.isEmpty }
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
    var outboxVersion: String?

    mutating func reuseOutbox(from previous: Writer) {
        guard let version = previous.outboxVersion, version == outboxVersion,
              previous.lease == lease, lease != nil || (previous.state == "available" && state == "available") else { return }
        outbox = previous.outbox
        receipts = previous.receipts
    }

    func hasAccepted(_ requestID: String) -> Bool {
        receipts?[requestID] != nil || outbox?.contains(where: { $0.id == requestID }) == true
    }

    func allowsSubmission(chatDelivery: Bool) -> Bool {
        state == "available" || (lease != nil && (state == "ready" || (chatDelivery && state == "busy")))
    }

    var waitingItems: [QueuedMessage] {
        var blocked = false
        return (outbox ?? []).filter { item in
            blocked = blocked || item.failed == true
            return blocked || item.mode == "queue"
        }
    }

    func settingsForNextPrompt(_ selections: [String: String], options: [Option]) -> [String: String]? {
        let changed = selections.contains { id, value in
            options.first(where: { $0.id == id })?.currentValue != value
        }
        // A later queued message must still use the displayed values if a
        // previous message changes the writer before this one is delivered.
        guard changed || outbox?.contains(where: { $0.settings != nil }) == true else { return nil }
        var settings = selections
        for option in options where PromptIntent.supported.contains(option.id) && settings[option.id] == nil {
            // Antigravity uses its approval mode for /plan. A following queued
            // prompt must not silently switch back to the pre-command value.
            if option.id == "mode", option.options.contains(where: { $0.value == "plan" }),
               outbox?.contains(where: { ChatCommand.parse($0.text)?.command == .plan }) == true { continue }
            if !option.currentValue.isEmpty { settings[option.id] = option.currentValue }
        }
        return settings.isEmpty ? nil : settings
    }
}
struct Batch: Decodable {
    let reset: Bool
    let cursor: String
    let changes: [Message]
    var writer: Writer
    var truncated: Bool?
}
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
                    "agent-full-access": "完全访问",
                    "default": "默认", "accept-edits": "自动允许编辑",
                    "auto": "自动批准", "plan": "方案模式"][c.value] ?? c.name
        }
        if id == "fast-mode" { return c.value == "on" ? "快速" : "普通" }
        if id == "reasoning_effort" {
            return ["none": "无", "low": "低", "medium": "中", "high": "高", "xhigh": "极高", "max": "最高"][c.value] ?? c.name
        }
        return c.name
    }
}
// Apply at most one change per snapshot. A model switch can replace the other choices.
struct SessionRestore {
    private static let order = ["model", "reasoning_effort", "fast-mode", "mode"]
    private var attempted: Set<String>
    var baseline: [String: String]

    init(attempted: Set<String> = [], baseline: [String: String] = [:]) {
        self.attempted = attempted
        self.baseline = baseline
    }

    var started: Bool { !attempted.isEmpty }

    mutating func next(_ saved: [String: String], options: [Option]) -> (id: String, value: String)? {
        for id in Self.order {
            guard let value = saved[id], !attempted.contains(id),
                  let option = options.first(where: { $0.id == id }), option.currentValue != value,
                  option.options.contains(where: { $0.value == value }) else { continue }
            attempted.insert(id)
            return (id, value)
        }
        return nil
    }

    func missing(_ saved: [String: String], options: [Option]) -> [String] {
        Self.order.filter { id in
            guard let value = saved[id] else { return false }
            return options.first(where: { $0.id == id })?.currentValue != value
        }
    }
}

struct Live: Decodable {
    var permissions: [ToolPermission]?
    struct Activity: Decodable, Identifiable, Equatable {
        let id, title, status: String
        let kind: String?
        var beforeMessageId: String?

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

        var verb: String {
            switch status {
            case "in_progress":
                switch kind {
                case "execute": "正在运行"
                case "read": "正在读取"
                case "edit": "正在编辑"
                case "search": "正在搜索"
                case "fetch": "正在获取"
                default: "正在执行"
                }
            case "completed": kind == "execute" ? "已运行" : "已完成"
            case "failed": "失败"
            case "pending": "等待"
            case "paused": "已暂停"
            case "cancelled": "已取消"
            default: ""
            }
        }

        var caption: String { verb.isEmpty ? title : verb + " " + title }
    }
    struct PlanStep: Decodable, Equatable {
        let content, status: String
    }
    struct CommandStatus: Decodable {
        let messageId, text: String
    }
    var activity: [Activity]?
    var activityVersion: UInt64?
    let version: UInt64
    let activeTurn: UInt64?
    let turnId: UInt64?
    let elapsedMs: Int?
    let outcome: String?
    let promptMessageId: String?
    let phase: String
    let messageId: String?
    var text: String?
    let append: Bool?
    let epoch: UInt64?
    var options: [Option]?
    let planMode, canSetGoal, canListPlugins: Bool?
    var thought: String?
    var thoughtVersion: UInt64?
    var plan: [PlanStep]?
    var planVersion: UInt64?
    var commands, goalActions: [String]?
    var compaction: String?
    var goal: ChatGoal?
    var commandStatus: CommandStatus?
}
struct PendingPrompt: Decodable, Sendable {
    let requestId, text: String
    var mode: String?
    var settings: [String: String]?
    var image: DraftImage? // Pending sends saved by older clients.
    var images: [DraftImage]?
    var files: [DraftFile]?
    var pictures: [DraftImage] { images ?? image.map { [$0] } ?? [] }

    static func read(_ url: URL) async -> Self? {
        await Task.detached(priority: .userInitiated) { () -> PendingPrompt? in
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return nil }
            let manifest = directory.boolValue ? url.appendingPathComponent("prompt.json") : url
            guard let data = try? Data(contentsOf: manifest),
                  var item = try? JSONDecoder().decode(PendingPrompt.self, from: data) else { return nil }
            if directory.boolValue, var files = item.files {
                for i in files.indices where files[i].video != nil {
                    let source = VideoSource()
                    if (try? FileManager.default.linkItem(at: url.appendingPathComponent("video-\(i)"), to: source.url)) != nil {
                        files[i].video?.source = source
                    }
                }
                item.files = files
            }
            return item
        }.value
    }

    // Reuse the same Base64 strings for the protected file and the HTTP body.
    // The on-disk names match DraftImage and DraftFile, including the legacy jpeg key.
    struct Encoded: Encodable, Sendable {
        struct Picture: Encodable, Sendable {
            let jpeg, originalMIME: String
            var block: [String: String] { ["type": "image", "mimeType": originalMIME, "data": jpeg] }
        }
        struct File: Encodable, Sendable {
            let name, data: String
            let video: DraftVideo?

            var fields: [String: Any] {
                if let video { return ["name": name, "video": ["id": video.id, "size": video.size] as [String: Any]] }
                return ["name": name, "data": data]
            }
        }

        let requestId, text: String
        let mode: String?
        let settings: [String: String]?
        let images: [Picture]
        let files: [File]

        func fields(lease: String, mode: String?) -> [String: Any] {
            var fields: [String: Any] = ["lease": lease, "text": text, "requestId": requestId]
            fields["mode"] = mode
            fields["settings"] = settings
            if images.count == 1 { fields["image"] = images[0].block }
            if images.count > 1 { fields["images"] = images.map(\.block) }
            if !files.isEmpty { fields["files"] = files.map(\.fields) }
            return fields
        }
    }

    func prepare(savingTo url: URL?, forUpload: Bool = true) async throws -> (body: Encoded, imageIDs: [String]) {
        try await Task.detached(priority: .userInitiated) {
            let encoded = Encoded(requestId: requestId, text: text, mode: mode, settings: settings,
                                  images: pictures.map { .init(jpeg: $0.data.base64EncodedString(), originalMIME: $0.mimeType) },
                                  files: (files ?? []).map { .init(name: $0.name, data: $0.data.base64EncodedString(), video: $0.video) })
            if let url {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .withoutEscapingSlashes
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let manifest = try encoder.encode(encoded)
                if encoded.files.contains(where: { $0.video != nil }) {
                    try encoded.saveVideoPackage(manifest, to: url)
                } else {
                    try manifest.write(to: url, options: [.atomic, .completeFileProtection])
                }
            }
            let ids = forUpload ? pictures.map { image in
                SHA256.hash(data: image.data).map { String(format: "%02x", $0) }.joined()
            } : []
            return (encoded, ids)
        }.value
    }
}

// An edited queue entry carries its own one-shot choices. They must not
// overwrite the next-turn selection or be cleared by a writer lease change.
struct PromptIntent {
    static let supported: Set<String> = ["model", "reasoning_effort", "fast-mode", "mode"]
    let mode: ChatSendMode?
    var settings: [String: String]

    init(_ prompt: PendingPrompt) {
        mode = prompt.mode.flatMap(ChatSendMode.init(rawValue:))
        settings = prompt.settings ?? [:]
    }

    func validate(options: [Option]) throws {
        let switchingModel = settings["model"].map { model in
            model != options.first(where: { $0.id == "model" })?.currentValue
        } ?? false
        for (id, value) in settings {
            // These choices are replaced on model change. Core validates
            // them against the new model before actually executing the prompt.
            if switchingModel && (id == "reasoning_effort" || id == "fast-mode") { continue }
            guard Self.supported.contains(id), let option = options.first(where: { $0.id == id }),
                  option.currentValue == value || option.options.contains(where: { $0.value == value }) else {
                throw OrbitFailure(message: "此消息的发送设置已不可用，请检查模型、思考程度、速度和操作批准后重发。")
            }
        }
    }
}

private typealias Pending = PendingPrompt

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

@MainActor @Observable final class Chat {
    let core: Connection
    let base: String
    private let pendingKey: String
    private let pendingFile: URL
    var images: [DraftImage] = []
    var files: [DraftFile] = []
    var loadingAttachment = false
    private(set) var editingQueueID: String?
    fileprivate var recoveredEdit: Pending?
    private var editFile: URL { pendingFile.appendingPathExtension("edit") }
    private var firstFile: URL { pendingFile.appendingPathExtension("first") }
    @ObservationIgnored private var checkEdit = true
    @ObservationIgnored private var queuedEditID: String?
    var sessionUnavailable = false
    var visibleQueue: [QueuedMessage] {
        let items = writer.waitingItems
        let shownInTranscript = Set(outgoing.map(\.requestID))
        let deliveringMessage = writer.deliveringMessageId
        return items.filter { item in
            if item.failed == true { return true }
            if shownInTranscript.contains(item.id) { return false }
            if item.id == writer.delivering, let message = deliveringMessage,
               history.contains(where: { $0.id == message && $0.role == "user" }) {
                return false
            }
            return true
        }
    }
    @ObservationIgnored private let queueCache = NSCache<NSString, QueuedAttachments>()
    var hasAttachments: Bool { !images.isEmpty || !files.isEmpty }
    var queueOnly: Bool { needsNewTurn || sessionID.hasPrefix("agy-") || writer.serialDelivery == true || ChatSendMode.requiresIdle(draft) }
    var hasDraft: Bool { hasAttachments || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canSend: Bool { hasDraft && canSubmit }
    var canSubmit: Bool {
        pending == nil && !action && !loadingAttachment && writer.allowsSubmission(chatDelivery: core.chatDelivery)
    }
    var canOpenSettings: Bool { writer.lease != nil || (writer.state == "available" && core.modern) }
    var canLoadCodexTools: Bool { writer.state == "available" && core.modern && !sessionID.hasPrefix("agy-") }
    var finishedAt: [String: Date] = [:]
    private var turn = TurnStatus()
    private var previews = ReplyBuffer()
    private var confirmedNetwork: Int?
    private var awaitingStart: String?
    @ObservationIgnored private var historyPass = 0
    @ObservationIgnored private var historyRequested = false
    @ObservationIgnored private var historyWait: Task<Void, Never>?
    let layouts = AnswerLayouts()
    var history: [Message] = []
    var writer = Writer(state: "loading")
    var live: Live?
    var commandSheet: ChatCommandSheet?
    var sideChat: SideChat?
    var isAntigravity: Bool { sessionID.hasPrefix("agy-") }
    private let preferences: SessionPreferences
    private var initialSettings: [String: String]?
    private var draftIntent: PromptIntent?
    private var nextSettings: [String: String] {
        guard let pending = core.nextTurnSettings[sessionID], pending.lease == writer.lease else { return [:] }
        return pending.values
    }
    var composerOptions: [Option] {
        let selections = draftIntent?.settings ?? nextSettings
        return (live?.options ?? []).map { option in
            guard let value = selections[option.id] else { return option }
            return Option(configId: option.id, currentValue: value, options: option.options)
        }
    }
    var needsNewTurn: Bool {
        if let draftIntent { return draftIntent.mode == .queued || !draftIntent.settings.isEmpty }
        return !nextSettings.isEmpty && writer.settingsForNextPrompt(nextSettings, options: live?.options ?? []) != nil
    }
    var canSelectSettings: Bool {
        writer.lease != nil && !action && (writer.state == "ready" || writer.state == "busy")
    }
    var settingsHint: String? {
        guard writer.state == "busy" || live?.running == true else { return nil }
        if core.hostInfo["queuedSettings"] != "1" {
            return "修改会在空闲后生效。更新电脑端 Orbit Core 后可带新设置排队发送。"
        }
        return "修改后，下一条消息会排队发送。当前任务和已排队的消息不受影响。"
    }

    func selectSetting(_ id: String, value: String) async {
        guard canSelectSettings, let lease = writer.lease,
              let option = composerOptions.first(where: { $0.id == id }), option.currentValue != value,
              option.options.contains(where: { $0.value == value }) else { return }
        if var intent = draftIntent {
            intent.settings[id] = value
            intent.settings = writer.settingsForNextPrompt(intent.settings, options: live?.options ?? []) ?? intent.settings
            draftIntent = intent
            return
        }
        let choice = preferences.beginChoice(id, value: value, options: composerOptions)
        if writer.state == "ready", live?.running != true {
            await perform("config", body: ["configId": id, "value": value], choice: choice)
            return
        }
        var selections = nextSettings
        if let choice {
            preferences.confirmChoice(choice)
            selections.merge(choice.fields) { _, new in new }
        } else {
            selections[id] = value
        }
        core.nextTurnSettings[sessionID] = (lease, selections)
        // Editing speed alone must not pull a different approval mode from another chat.
        restoreSettings = SessionRestore(baseline: restoreSettings?.baseline ?? [:])
    }

    private var restoreSettings: SessionRestore?
    private var configuring = false
    private(set) var settingsGeneration = 0
    var restoringSettings: Bool {
        if configuring { return true }
        guard let restoreSettings, core.modern || core.hostInfo.isEmpty, live?.running != true else { return false }
        // Core may report busy during a config write, before the next snapshot confirms it.
        return writer.state == "ready" || (restoreSettings.started && writer.outbox?.isEmpty != false)
    }
    fileprivate private(set) var pending: Pending?
    private(set) var sending = false
    var videoProgress: Double?

    func cancelVideoUpload() {
        guard videoProgress != nil else { return }
        writeTask?.cancel()
    }
    private(set) var rejected = false
    private var liveConfirmed: Bool {
        confirmedNetwork == core.readGeneration && streamError == nil
    }
    var stoppableTurn: UInt64? {
        guard liveConfirmed, live?.running == true, turn.stopping == nil else { return nil }
        return live?.activeTurn
    }
    func progress(in messages: [Message]) -> TranscriptProgress {
        guard writer.lease != nil, syncError == nil, streamError == nil,
              permissions.isEmpty, pending == nil || (!isAntigravity && live?.running == true) else { return .init() }
        if core.modern && !liveConfirmed {
            return .init(ChatProgress(title: live == nil ? "正在同步状态…" : "正在重新连接…",
                                      icon: "arrow.triangle.2.circlepath", motion: live == nil ? .sync : .reconnect))
        }
        if turn.stopping != nil {
            return .init(ChatProgress(title: "正在停止…", icon: "stop.circle", motion: .stopping))
        }
        if let live, live.running {
            if isAntigravity { return .init(ChatProgress.antigravity(live)) }
            return .init(codex: live, messages: messages)
        }
        if awaitingStart != nil {
            return .init(ChatProgress(title: "正在投递…", icon: "paperplane", motion: .send))
        }
        if !core.modern && writer.state == "busy" && writer.waitingItems.isEmpty {
            return .init(ChatProgress(title: "等待电脑回复…", icon: "clock", motion: .waitHost))
        }
        return .init(liveConfirmed ? turn.result(for: live) : turn.completion)
    }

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
    private var otherAction = false
    var action: Bool { closed || sending || otherAction || restoringSettings }
    private var closed = false
    private(set) var openingWriter = false
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var creation: Task<Conversation, Error>?
    @ObservationIgnored private var needsCreatedLease: Bool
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
    init(core: Connection, id: String, creationFields: [String: String]? = nil) {
        self.core = core
        sessionID = id
        needsCreatedLease = creationFields != nil
        initialSettings = creationFields
        preferences = SessionPreferences(host: core.record, agent: id.hasPrefix("agy-") ? .antigravity : .codex)
        base = "v1/sessions/\(id)/"
        let file = core.unconfirmed.file(for: id)
        pendingFile = file
        pendingKey = file.lastPathComponent
        queueCache.totalCostLimit = 32 << 20
        queueCache.countLimit = 24
    }
    var messages: [Message] {
        var result = history
        previews.overlay(on: &result) { id in
            outgoing.contains { $0.messageID == id }
        }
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
        // A local Codex command can have a receipt without a durable user row.
        // Let history provide the bubble for commands that do get persisted.
        let command = (!isAntigravity && ChatSendMode.requiresIdle(outgoing[i].text))
            || messageID?.hasPrefix("orbit-plan-") == true
        let confirmedID = command ? nil : messageID
        let anchor = confirmedID ?? outgoing[i].afterID
        for j in outgoing.indices where outgoing[j].afterID == oldID { outgoing[j].afterID = anchor }
        if let messageID = confirmedID, !history.contains(where: { $0.id == messageID }) {
            outgoing[i].messageID = messageID
        } else {
            outgoing.remove(at: i)
        }
    }

    private func clearPending(accepted: Bool = false) {
        defer {
            pending = nil
            rejected = false
        }
        // A late response from a dismissed view must not erase a newer send.
        if let current = core.pendingRequestIDs[sessionID], current != pending?.requestId { return }
        core.pendingRequestIDs[sessionID] = nil
        core.unsavedPrompts[sessionID] = nil
        // A 202 only means Core queued the first prompt. Keep a draft until
        // the adapter actually publishes a user row, even across Core restarts.
        let command = pending.flatMap { ChatCommand.parse($0.text) }
        let planToggle = command?.command == .plan && command?.argument.isEmpty == true
        if accepted, isAntigravity, commandsEnabled, command?.command == .plan {
            // Core resolves the mode when this command reaches the queue head.
            // Don't replay a previous selection when the queue drains.
            restoreSettings?.baseline["mode"] = nil
            if let mode = nextSettings["mode"], mode == pending?.settings?["mode"] {
                core.nextTurnSettings[sessionID]?.values["mode"] = nil
            }
        }
        let localStatus = !isAntigravity && command?.command == .status
        if accepted, history.isEmpty, !planToggle, !localStatus {
            // Same directory, so rename atomically replaces a stale recovery copy.
            // If the move fails, preserve the source for the next reconciliation.
            if Darwin.rename(pendingFile.path, firstFile.path) != 0 {
                // A video package can replace a legacy file (or a nonempty package).
                guard (try? FileManager.default.replaceItemAt(firstFile, withItemAt: pendingFile)) != nil else { return }
            }
        } else {
            try? FileManager.default.removeItem(at: pendingFile)
        }
        Vault.remove(pendingKey)
    }
    // Wake the single cursor reader rather than starting competing reads.
    private func requestHistory() {
        historyRequested = true
        historyWait?.cancel()
    }

    func follow() async {
        await core.closingChats[sessionID]?.value
        guard !Task.isCancelled, !closed else { return }
        var firstSync = true
        var unlistedCount = 0
        var historyLimited = false
        if !restoredHistory {
            let savedPending = await Pending.read(pendingFile)
            let saved = await core.cache.transcript(sessionID)
            if let saved { await layouts.prepare(saved.messages) }
            guard !Task.isCancelled, core.isPaired else { return }
            restoredHistory = true
            if let unsaved = core.unsavedPrompts[sessionID] {
                pending = unsaved
                rejected = true
                notice = Self.saveFailure
            } else {
                pending = savedPending ?? Vault.load(pendingKey)
            }
            if let saved {
                history = saved.messages
                replyUpdates.send((true, saved.messages))
                cursor = saved.cursor
                revision += 1
            }
        }
        var checkGrant = pending != nil || core.unconfirmed.hasPendingMessage(for: sessionID)
        while !Task.isCancelled {
            let generation = writeGeneration
            let canRecoverEdit = (checkEdit || queuedEditID != nil) && !core.queueEditsInFlight.contains(sessionID)
            historyRequested = false
            historyPass += 1
            let pass = historyPass
            do {
                if checkGrant {
                    // A ticket can remain valid while its write grant changes.
                    // Check before reconciling receipts or exposing a recovered edit.
                    try await core.refreshHost(force: true)
                    guard core.isPaired, !Task.isCancelled else { return }
                    checkGrant = false
                }
                // Only echo a version advertised by this writer. Use the
                // original snapshot if a local queue edit races the response.
                let previous = writer
                var fields = ["cursor": cursor]
                fields["outboxVersion"] = previous.outboxVersion
                var batch: Batch
                if historyLimited {
                    // Do not keep replaying an unreadable transcript. Preserve
                    // the cached history while still following writer changes.
                    let status: Writer = try await core.request(base + "writer")
                    batch = Batch(reset: false, cursor: cursor, changes: [], writer: status)
                } else {
                    do {
                        batch = try await core.request(base + "updates", fields)
                    } catch let failure as OrbitFailure where failure.status == 400 && previous.outboxVersion != nil {
                        // A downgraded Core rejects unknown fields.
                        batch = try await core.request(base + "updates", ["cursor": cursor])
                    }
                    batch.writer.reuseOutbox(from: previous)
                }
                if let scope = core.record.writeScope, (scope == "read") != (batch.writer.state == "readOnly") {
                    // A permission change can arrive in updates before /host.
                    // Renew the grant namespace before reusing a pending draft.
                    try await core.refreshHost(force: true)
                }
                if !batch.changes.isEmpty { await layouts.prepare(batch.changes) }
                guard !Task.isCancelled, core.isPaired else { return }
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
                unlistedCount = 0
                sessionUnavailable = false
                if batch.changes.contains(where: { $0.role == "user" }) {
                    try? FileManager.default.removeItem(at: firstFile)
                }
                previews.reconcile(with: history, generation: pass)
                for item in outgoing {
                    if batch.writer.outbox?.contains(where: { $0.id == item.requestID && $0.failed == true }) == true {
                        resolveOutgoing(item.requestID, as: nil)
                        continue
                    }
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
                if generation == writeGeneration && !openingWriter {
                    needsCreatedLease = false
                    setWriter(batch.writer)
                }
                if !action, let item = pending, batch.writer.hasAccepted(item.requestId) {
                    clearPending(accepted: true)
                    notice = nil
                }
                syncError = historyLimited ? "会话历史超过读取上限，仍可查看队列状态。" : nil
                if batch.truncated == true && batch.reset { notice = "会话较长，已加载最近的消息。" }
                syncDisconnected = false
                core.refreshHostAfterSync()
                if saveHistory { await core.cache.save(history, cursor: cursor, for: sessionID) }
                if canRecoverEdit, generation == writeGeneration,
                   batch.writer.lease != nil || batch.writer.state == "available",
                   let receipts = batch.writer.receipts,
                   queuedEditID == nil || batch.writer.outbox?.contains(where: { $0.id == queuedEditID }) != true {
                    let edit = await Pending.read(editFile)
                    guard !Task.isCancelled, core.isPaired else { return }
                    if generation == writeGeneration && !core.queueEditsInFlight.contains(sessionID) {
                        checkEdit = false
                        queuedEditID = nil
                        if let edit {
                            let id = edit.requestId
                            if receipts[id] != nil || batch.writer.delivering == id {
                                discardEdit()
                            } else if batch.writer.outbox?.contains(where: { $0.id == id }) == true {
                                // A cancelled remove may still be in transit. Check again
                                // once the row disappears without decoding attachments per poll.
                                queuedEditID = id
                            } else {
                                recoveredEdit = edit
                            }
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled, core.isPaired else { return }
                syncDisconnected = error is URLError
                if let failure = error as? OrbitFailure {
                    if failure.code == "history_limit" && !historyLimited {
                        historyLimited = true
                        continue
                    }
                    syncError = failure.code == "core_busy" ? "电脑正忙，稍后自动重试。" : failure.message
                    if failure.status == 404 || failure.status == 401 {
                        guard generation == writeGeneration else { continue }
                        writeGeneration += 1
                        setWriter(Writer(state: "loading"))
                        sessionUnavailable = failure.status == 404
                        if sessionUnavailable && unlistedCount == 0 {
                            Task { _ = try? await core.refreshHost(force: true) }
                        }
                        if failure.status == 401 { return }
                        if failure.code == "session_missing" {
                            history = []
                            cursor = ""
                            revision += 1
                            await core.cache.forgetTranscript(sessionID)
                            return
                        }
                        // A catalog miss is ambiguous, especially just after a restart.
                        // Preserve the cursor, the visible history and any unsent text.
                        unlistedCount += 1
                        syncError = "电脑暂时找不到这个会话。"
                        // After a lost first receipt the durable row can precede
                        // catalog visibility. Keep the same request ID throughout.
                        let firstUnconfirmed = pending != nil || FileManager.default.fileExists(atPath: firstFile.path)
                        if unlistedCount >= (firstUnconfirmed ? 9 : 3) { return }
                    }
                } else if let network = error as? URLError {
                    syncError = OrbitHTTP.connectionMessage(network) + "正在重连。"
                } else {
                    syncError = "无法读取同步结果，正在重试。"
                }
            }
            guard !Task.isCancelled else { return }
            if historyRequested && syncError == nil { continue }
            let settling = live?.phase == "idle" && writer.state == "busy" && writer.delivering != nil
            let retrySeconds = unlistedCount > 0 ? min(10, unlistedCount * 2) : (syncDisconnected ? 2 : 5)
            let delay: Duration = syncError != nil ? .seconds(retrySeconds)
                : (previews.awaitingHistory || settling ? .milliseconds(450) : .seconds(3))
            let wait = Task<Void, Never> { try? await Task.sleep(for: delay) }
            historyWait = wait
            await withTaskCancellationHandler { await wait.value } onCancel: { wait.cancel() }
        }
    }
    private enum RestoreStep { case finished, refresh, warning(String) }

    private func restoreNextSetting(lease: String, event: Live) async -> RestoreStep {
        guard var restore = restoreSettings, !Task.isCancelled, writer.lease == lease,
              writer.state == "ready", !event.running,
              permissions.isEmpty, !configuring else { return .finished }
        let selected = nextSettings
        let options = event.options ?? []
        if isAntigravity, options.contains(where: { $0.id == "mode" && $0.currentValue == "plan" }) {
            // An existing plan belongs to this conversation. Only an explicit
            // new selection may replace it, not another chat's default mode.
            restore.baseline["mode"] = nil
        }
        let saved = restore.baseline.merging(selected) { _, new in new }
        guard let change = restore.next(saved, options: options) else {
            restoreSettings = nil
            let missing = restore.missing(saved, options: options)
            if !selected.isEmpty {
                if let approval = selected["mode"], !missing.contains("mode") {
                    preferences.rememberApproval(approval)
                }
                core.nextTurnSettings[sessionID] = nil
            }
            if !missing.isEmpty {
                let labels = ["model": "模型", "reasoning_effort": "思考程度", "fast-mode": "速度", "mode": "操作批准"]
                let names = missing.compactMap { labels[$0] }
                var message = "未能应用" + names.joined(separator: "、") + "，请检查会话设置。"
                if missing.contains("mode"), let mode = options.first(where: { $0.id == "mode" }) {
                    message += "操作批准当前为「\(mode.currentName)」。"
                }
                return .warning(message)
            }
            return .finished
        }
        restoreSettings = restore
        configuring = true
        defer { configuring = false }
        do {
            let _: Bool = try await core.request(base + "config", ["lease": lease, "configId": change.id, "value": change.value])
        } catch {
            // A lost response can still mean the change took effect. Check the actual value below.
            guard !Task.isCancelled else { return .finished }
        }
        guard writer.lease == lease else { return .finished }
        requestHistory()
        return .refresh
    }

    func stream(lease: String) async {
        // Keep the visible fragment and byte offset across reconnects. setWriter
        // clears both when a different lease takes over.
        confirmedNetwork = nil
        var version: UInt64 = 0
        while !Task.isCancelled && writer.lease == lease {
            do {
                let previous = live
                if confirmedNetwork != core.readGeneration { version = 0 }
                var fields: [String: Any] = ["lease": lease, "after": version,
                    "epoch": previous?.epoch ?? 0, "offset": previous?.text?.utf8.count ?? 0]
                // Only send the optional revisions to hosts that advertised them.
                if let revision = previous?.activityVersion { fields["activityVersion"] = revision }
                if let revision = previous?.thoughtVersion { fields["thoughtVersion"] = revision }
                if let revision = previous?.planVersion { fields["planVersion"] = revision }
                var event: Live = try await core.request(base + "live", fields)
                guard !Task.isCancelled, writer.lease == lease else { return }
                if previous?.version != event.version {
                    if event.append == true { event.text = (previous?.text ?? "") + (event.text ?? "") }
                    if let revision = event.activityVersion, revision == previous?.activityVersion, event.activity == nil {
                        event.activity = previous?.activity
                    }
                    if let revision = event.thoughtVersion, revision == previous?.thoughtVersion, event.thought == nil {
                        event.thought = previous?.thought
                    }
                    if let revision = event.planVersion, revision == previous?.planVersion, event.plan == nil {
                        event.plan = previous?.plan
                    }
                    let now = Date()
                    let changed = event.startsNewTurn(after: previous)
                    let ending = event.phase == "idle" && (previous?.running == true || changed)
                    let interrupted = event.outcome == nil && turn.stopping != nil && !changed
                    if event.running || ending { awaitingStart = nil }
                    if event.running {
                        core.activity.started(sessionID, cursor: cursor)
                    } else if ending, writer.waitingItems.allSatisfy({ $0.id == writer.delivering || $0.failed == true }) {
                        core.activity.ended(sessionID, completed: !interrupted && event.outcome != "stopped" && event.outcome != "failed")
                    }
                    previews.receive(event, after: previous, generation: historyPass + 1, stopping: interrupted)
                    turn.receive(event, after: previous, now: now)
                    live = event
                    if event.running, let id = event.messageId, let text = event.text, !text.isEmpty,
                       previous?.messageId != id || previous?.text != text {
                        replyUpdates.send((false, [Message(id: id, role: "assistant", text: text)]))
                    }
                    if ending, let id = event.messageId, !interrupted, event.outcome != "stopped", event.outcome != "failed" {
                        finishedAt[id] = now
                    }
                    if changed || ending || event.messageId != previous?.messageId || event.promptMessageId != previous?.promptMessageId
                        || (event.phase == "idle" && event.text != previous?.text) {
                        requestHistory()
                    }
                    revision += 1
                }
                version = event.version
                // Long polls also return unchanged snapshots while a tool is running.
                if confirmedNetwork != core.readGeneration { confirmedNetwork = core.readGeneration }
                if streamError != nil { streamError = nil; streamDisconnected = false }
                if !sending, !otherAction {
                    switch await restoreNextSetting(lease: lease, event: event) {
                    case .refresh: version = 0; continue
                    case .warning(let message): notice = message
                    case .finished: break
                    }
                }
                try await Task.sleep(for: .milliseconds(90))
            } catch {
                guard !Task.isCancelled, core.isPaired, writer.lease == lease else { return }
                if (error as? OrbitFailure)?.status == 501 {
                    // A history-only adapter cannot supply settings. Keep its composer usable.
                    restoreSettings = nil
                }
                if let failure = error as? OrbitFailure, [403, 409].contains(failure.status) {
                    // A rejected lease cannot recover by repeating the same live poll.
                    writeGeneration += 1
                    // A deferred close may finish after the user has reopened
                    // this chat. Keep its composer in place while refreshing.
                    setWriter(Writer(state: failure.status == 409 ? "opening" : "loading"))
                    requestHistory()
                    return
                }
                confirmedNetwork = nil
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
        for item in writer.outbox ?? [] where next.receipts?[item.id] != nil {
            queueCache.removeObject(forKey: item.id as NSString)
        }
        if writer.lease != next.lease {
            if core.nextTurnSettings[sessionID]?.lease != next.lease {
                core.nextTurnSettings[sessionID] = nil
            }
            // Only the first lease of a newly created chat may inherit the
            // local model defaults. A resumed chat belongs to its own writer.
            let baseline = preferences.restoreFields(creation: initialSettings)
            if next.lease != nil { initialSettings = nil }
            let hasSettings = !baseline.isEmpty || core.nextTurnSettings[sessionID] != nil
            restoreSettings = next.lease != nil && hasSettings ? SessionRestore(baseline: baseline) : nil
            queueCache.removeAllObjects()
            commandSheet = nil
            sideChat = nil
            live = nil
            streamError = nil
            streamDisconnected = false
            turn = TurnStatus()
            previews = ReplyBuffer()
            confirmedNetwork = nil
            awaitingStart = nil
        } else if let id = awaitingStart, !action {
            if next.state == "ready" || next.outbox?.contains(where: { $0.id == id && $0.failed == true }) == true {
                awaitingStart = nil
            }
        }
        // The idle event can arrive before history reports an empty queue. Wake the long poll.
        if writer.state == "busy", next.state == "ready", restoreSettings != nil, !configuring {
            settingsGeneration += 1
        }
        writer = next
        if next.state == "busy", next.outbox?.first?.failed != true, live == nil || !core.modern {
            core.activity.started(sessionID, cursor: cursor)
        } else if next.state == "ready" || next.state == "available" || next.outbox?.first?.failed == true {
            // A resumed chat can miss the whole turn while the app is suspended.
            if core.activity.viewing == sessionID {
                core.activity.ended(sessionID, completed: false)
            }
        }
    }
    // Reading history and editing a draft never start a writer. The first write
    // must respect the same approval policy as an already connected conversation.
    private func acquireWriter(forTools: Bool = false) async throws -> String {
        if let lease = writer.lease { return lease }
        guard writer.state == "available" else { throw OrbitFailure(message: "对话状态已变化，请稍后重试。") }
        openingWriter = true
        defer {
            openingWriter = false
            writeGeneration += 1
            requestHistory()
        }
        let next: Writer = try await core.request(base + "takeover", [:])
        setWriter(next)
        guard let lease = next.lease else { throw OrbitFailure(message: "正在连接对话，请稍后重试。") }
        if core.modern && (forTools || restoringSettings) {
            // This request can outlive the view when Send is followed by Close.
            // Don't wait for a SwiftUI stream task to apply the preferences.
            while true {
                let snapshot: Live = try await core.request(base + "live", ["lease": lease, "after": 0])
                switch await restoreNextSetting(lease: lease, event: snapshot) {
                case .refresh: continue
                case .warning(let message):
                    if !forTools { throw OrbitFailure(message: message) }
                    notice = message
                case .finished: break
                }
                if !snapshot.running { live = snapshot }
                break
            }
        }
        return lease
    }

    private func reportWriteError(_ error: Error) {
        switch (error as? OrbitFailure)?.code {
        case "session_occupied":
            setWriter(Writer(state: "occupied"))
            notice = nil
        case "thread_active_writer":
            notice = "电脑上的 Codex 正在使用此对话，请稍后重试。"
        default:
            notice = error.localizedDescription
        }
        requestHistory()
    }

    func openControls(_ show: @escaping () -> Void) {
        guard !closed, !openingWriter else { return }
        if writer.lease != nil { show(); return }
        guard canOpenSettings, !action else { return }
        notice = nil
        otherAction = true
        writeTask = Task {
            defer { otherAction = false }
            do {
                _ = try await acquireWriter(forTools: true)
                guard !closed else { return }
                show()
            } catch { reportWriteError(error) }
        }
    }

    // Core creates the writer independently of the HTTP response. Keep the
    // request alive across view cancellation so a late result can be released.
    func createSession(projectID: String, fields: [String: String]) async throws -> Conversation {
        guard !closed else { throw CancellationError() }
        if let creation { return try await creation.value }
        let request = SessionPreferences.requestFields(fields, capabilities: core.hostInfo)
        let task = Task<Conversation, Error> {
            try await core.request("v1/projects/\(projectID)/sessions", request)
        }
        creation = task
        do { return try await task.value }
        catch { creation = nil; throw error }
    }

    // Called only when the route is closed or replaced. Switching tabs, opening
    // a preview and locking the phone are not explicit closes.
    func close() {
        guard !closed else { return }
        closed = true
        let sideWrite = sideChat?.writeTask
        commandSheet = nil
        sideChat = nil
        if let creation {
            Task {
                if let row = try? await creation.value {
                    Chat(core: core, id: row.id, creationFields: [:]).close()
                }
            }
        }
        guard writer.lease != nil || sending || otherAction || needsCreatedLease else { return }
        guard core.closingChats[sessionID] == nil else { return }
        core.closingChats[sessionID] = Task {
            defer { core.closingChats[sessionID] = nil }
            await writeTask?.value
            await sideWrite?.value
            guard core.isPaired else { return }
            var lease = writer.lease
            if lease == nil && needsCreatedLease {
                // A newly created session already owns a writer, even before
                // the first history request has returned its lease.
                if core.hostInfo["writerStatus"] == "1" {
                    let status: Writer? = try? await core.request(base + "writer")
                    lease = status?.lease
                } else {
                    let batch: Batch? = try? await core.request(base + "updates", ["cursor": ""])
                    lease = batch?.writer.lease
                }
            }
            guard let lease else { return }
            var fields: [String: Any] = ["lease": lease]
            if core.hostInfo["releaseWhenIdle"] == "1" { fields["whenIdle"] = true }
            let _: Bool? = try? await core.request(base + "release", fields)
        }
    }
    var permissions: [ToolPermission] {
        guard writer.lease != nil else { return [] }
        if liveConfirmed, let live { return live.permissions ?? [] }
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

    func queuedPreview(_ item: QueuedMessage) -> Data? {
        queueCache.object(forKey: item.id as NSString)?.images.first?.data
    }

    func discardEdit() {
        try? FileManager.default.removeItem(at: editFile)
        queuedEditID = nil
        recoveredEdit = nil
    }

    fileprivate func restore(_ edit: Pending) {
        draft = edit.text
        images = edit.pictures
        files = edit.files ?? []
        draftIntent = PromptIntent(edit)
        discardEdit()
        notice = nil
    }

    func copyDraft(to next: Chat) async {
        if hasDraft {
            next.draft = draft
            next.images = images
            next.files = files
            next.draftIntent = draftIntent
        } else if let item = pending {
            next.draft = item.text
            next.images = item.pictures
            next.files = item.files ?? []
            next.draftIntent = PromptIntent(item)
        } else if let item = await Pending.read(firstFile) {
            next.draft = item.text
            next.images = item.pictures
            next.files = item.files ?? []
            next.draftIntent = PromptIntent(item)
        }
    }

    func finishDraftTransfer() {
        // A newer draft took precedence. Keep the old unconfirmed send recoverable.
        if hasDraft && pending != nil { return }
        if let current = core.pendingRequestIDs[sessionID], current != pending?.requestId { return }
        clearPending()
        try? FileManager.default.removeItem(at: firstFile)
    }

    // Editing takes a message out of Core's queue. Never remove it until all
    // attachments are available, or populate the composer before Core agrees.
    func updateQueue(_ operation: QueueAction, id: String) async -> Bool {
        guard !action, pending == nil, !loadingAttachment else { return false }
        guard writer.waitingItems.contains(where: { $0.id == id }), writer.delivering != id else {
            notice = "消息已开始投递或已移出队列。"
            requestHistory()
            return false
        }
        otherAction = true
        var edit: Pending?
        let changesMembership = operation == .edit || operation == .remove
        if changesMembership, !core.queueEditsInFlight.insert(sessionID).inserted {
            otherAction = false
            notice = "上一次队列操作正在确认，请稍后重试。"
            return false
        }
        defer {
            if changesMembership { core.queueEditsInFlight.remove(sessionID) }
            otherAction = false
            editingQueueID = nil
            requestHistory()
        }
        do {
            // A restarted Core can expose our durable queue before a writer
            // exists. It stays paused until an explicit retry, even on takeover.
            let lease = try await acquireWriter()
            guard !closed, writer.lease == lease, writer.delivering != id,
                  let item = writer.waitingItems.first(where: { $0.id == id }) else {
                throw OrbitFailure(message: "消息状态已更新，请重新确认队列。")
            }
            if operation == .edit {
                editingQueueID = id
                let restored: QueuedAttachments
                if let cached = queueCache.object(forKey: id as NSString) {
                    restored = cached
                } else {
                    restored = try await QueuedAttachments.load(item, core: core, base: base, lease: lease)
                }
                try Task.checkCancellation()
                guard writer.lease == lease, writer.delivering != id,
                      writer.outbox?.contains(where: { $0.id == id }) == true else {
                    throw OrbitFailure(message: "消息状态已更新，无法取回。")
                }
                let backup = Pending(requestId: id, text: item.text, mode: item.mode, settings: item.settings,
                                     images: restored.images, files: restored.files)
                edit = backup
                queuedEditID = nil
                _ = try await backup.prepare(savingTo: editFile, forUpload: false)
                guard core.isPaired else {
                    if !core.awaitingRenewal { discardEdit() }
                    throw CancellationError()
                }
                try Task.checkCancellation()
                guard writer.lease == lease else { throw OrbitFailure(message: "连接已更新，请重新确认队列。") }
            }
            let accepted: Bool = try await core.request(base + "outbox", ["lease": lease, "id": id, "action": operation.command])
            guard accepted else { throw OrbitFailure(message: "电脑未确认队列操作。") }
            writeGeneration += 1
            writer.outboxVersion = nil
            switch operation {
            case .edit, .remove:
                writer.outbox?.removeAll { $0.id == id }
                queueCache.removeObject(forKey: id as NSString)
                resolveOutgoing(id, as: nil)
                if operation == .remove {
                    if queuedEditID == id || recoveredEdit?.requestId == id {
                        discardEdit()
                    } else if queuedEditID == nil,
                              let saved = await Pending.read(editFile), saved.requestId == id {
                        discardEdit()
                    }
                }
                if history.isEmpty, let first = await Pending.read(firstFile), first.requestId == id {
                    try? FileManager.default.removeItem(at: firstFile)
                }
                if let edit {
                    if Task.isCancelled || closed || !core.isPaired { checkEdit = true }
                    else { restore(edit) }
                }
            case .sendNow:
                if let index = writer.outbox?.firstIndex(where: { $0.id == id }) {
                    var promoted = item
                    promoted.sendNow = true
                    writer.outbox?.remove(at: index)
                    writer.outbox?.insert(promoted, at: 0)
                }
            case .retry:
                core.activity.started(sessionID, cursor: cursor)
                if let index = writer.outbox?.firstIndex(where: { $0.id == id }) {
                    writer.outbox?[index].failed = false
                    writer.outbox?[index].settingsFailed = false
                }
            }
            notice = nil
            return true
        } catch {
            if edit != nil {
                checkEdit = true
                writeGeneration += 1
            }
            if !Task.isCancelled { notice = error.localizedDescription }
            return false
        }
    }

    // Goal controls can run during a turn. They must never wait in the prompt queue.
    func controlGoal(_ operation: String, fromDraft: String? = nil) {
        guard !action, core.isPaired else { return }
        otherAction = true
        notice = nil
        writeTask = Task {
            defer { otherAction = false }
            do {
                let lease = try await acquireWriter(forTools: true)
                guard !closed, writer.lease == lease else { return }
                guard live?.goalActions?.contains(operation) == true else {
                    notice = "当前对话不支持这项目标操作。"
                    return
                }
                let accepted: Bool = try await core.request(base + "goal", ["lease": lease, "action": operation])
                guard !closed, writer.lease == lease else { return }
                guard accepted else { notice = "电脑未确认目标操作。"; return }
                if let fromDraft, draft == fromDraft { draft = "" }
                requestHistory()
            } catch { reportWriteError(error) }
        }
    }

    // Capture and detach this draft at the tap, before any capability lookup
    // or network suspension. Only the composer owns subsequent edits.
    func send(_ requested: ChatSendMode) -> Bool {
        guard canSend, core.isPaired else { return false }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 32768 else {
            notice = "请输入不超过 32 KB 的消息。"; return false
        }
        if let handled = handleCommand(text) { return handled }
        let mode = queueOnly ? ChatSendMode.queued : (draftIntent?.mode ?? requested)
        let selected = draftIntent?.settings ?? nextSettings
        let settings: [String: String]?
        if let draftIntent, !draftIntent.settings.isEmpty {
            settings = draftIntent.settings
        } else {
            settings = mode == .queued ? writer.settingsForNextPrompt(selected, options: live?.options ?? []) : nil
        }
        if settings != nil && !core.hostInfo.isEmpty && (!core.chatDelivery || core.hostInfo["queuedSettings"] != "1") {
            notice = "当前电脑端不支持带新设置排队，请等本轮结束后发送，或更新 Orbit Core。"
            return false
        }
        let item = Pending(requestId: UUID().uuidString, text: text,
                           mode: core.chatDelivery || core.hostInfo.isEmpty ? mode.rawValue : nil,
                           settings: settings, images: images, files: files)
        guard core.pendingRequestIDs[sessionID] == nil else {
            notice = "上一条消息还在确认，请稍后重试。"
            return false
        }
        pending = item
        let original = draft
        draftIntent = nil
        draft = ""
        images = []
        files = []
        beginSending(item, original: original)
        return true
    }

    func retry(_ id: String) {
        guard !action, core.isPaired, writer.allowsSubmission(chatDelivery: core.chatDelivery),
              core.pendingRequestIDs[sessionID] == nil || core.pendingRequestIDs[sessionID] == id,
              let item = pending, item.requestId == id else { return }
        beginSending(item, original: nil)
    }

    func discardRejected(_ id: String) {
        guard rejected, !action, pending?.requestId == id else { return }
        clearPending()
        notice = nil
    }

    private func beginSending(_ item: Pending, original: String?) {
        core.pendingRequestIDs[sessionID] = item.requestId
        sending = true
        rejected = false
        notice = nil
        writeTask = Task { await deliver(item, original: original) }
    }

    private static let saveFailure = "待发送消息尚未保存，请检查可用空间后重试。"

    private func deliver(_ item: Pending, original: String?) async {
        defer { sending = false }
        // close() waits for this task before releasing the lease. No network
        // request may start until a new (or previously unsaved) prompt is durable.
        let needsSave = original != nil || core.unsavedPrompts[sessionID]?.requestId == item.requestId
        let prepared: (body: Pending.Encoded, imageIDs: [String])
        do {
            prepared = try await item.prepare(savingTo: needsSave ? pendingFile : nil)
        } catch {
            guard core.isPaired, core.pendingRequestIDs[sessionID] == item.requestId else { return }
            if !closed && draft.isEmpty && !hasAttachments && !loadingAttachment {
                draft = original ?? item.text
                draftIntent = PromptIntent(item)
                images = item.pictures
                files = item.files ?? []
                core.pendingRequestIDs[sessionID] = nil
                core.unsavedPrompts[sessionID] = nil
                pending = nil
            } else {
                // Keep a separate retryable copy, including across a quick close/reopen.
                core.unsavedPrompts[sessionID] = item
                rejected = true
            }
            notice = Self.saveFailure
            return
        }
        guard core.isPaired else {
            // Unpairing may have removed the directory during background encoding.
            if needsSave && !core.awaitingRenewal { try? FileManager.default.removeItem(at: pendingFile) }
            return
        }
        guard core.pendingRequestIDs[sessionID] == item.requestId else { return }
        core.unsavedPrompts[sessionID] = nil
        var submitted = false
        do {
            // A cold-start chat can acquire its lease before /host returns.
            if core.hostInfo.isEmpty || original == nil { try await core.refreshHost(force: true) }
            if original == nil, core.hostInfo["writerStatus"] == "1" {
                // A previous response can be lost just before ticket renewal.
                // Reconcile the original ID before sending a retry or taking a lease.
                let status: Writer = try await core.request(base + "writer")
                guard core.isPaired else { return }
                writeGeneration += 1
                setWriter(status)
                if status.hasAccepted(item.requestId) {
                    resolveOutgoing(item.requestId, as: status.receipts?[item.requestId])
                    clearPending(accepted: true)
                    requestHistory()
                    return
                }
            }
            // A legacy pending draft may have been saved before side chats existed.
            if ChatCommand.parse(item.text)?.command == .btw {
                rejected = true
                notice = "旁问不能发到主对话，请核对后移除这条待确认消息。"
                return
            }
            if item.settings != nil && (!core.chatDelivery || core.hostInfo["queuedSettings"] != "1") {
                throw OrbitFailure(message: "电脑不支持这条消息的设置，请更新 Orbit Core。")
            }
            let lease = try await acquireWriter()
            guard writer.lease == lease, core.isPaired else { requestHistory(); return }
            if original != nil, item.settings != nil {
                let options: [Option]
                if let current = live?.options, liveConfirmed {
                    options = current
                } else {
                    let current: Live = try await core.request(base + "live", ["lease": lease, "after": 0])
                    options = current.options ?? []
                }
                try PromptIntent(item).validate(options: options)
                guard writer.lease == lease, core.isPaired else { requestHistory(); return }
            }
            if let files = item.files, files.contains(where: { $0.video != nil }) {
                try await uploadVideos(files, lease: lease)
                guard writer.lease == lease, core.isPaired, core.pendingRequestIDs[sessionID] == item.requestId else {
                    requestHistory()
                    return
                }
            }
            let mode = core.chatDelivery ? item.mode : nil
            let showInTranscript = mode != "queue" || (writer.state == "ready" && live?.running != true)
            if showInTranscript {
                if live?.running != true {
                    awaitingStart = item.requestId
                    turn = TurnStatus()
                }
                showOutgoing(item.requestId, text: item.text, images: prepared.imageIDs, files: item.files?.map(\.name) ?? [])
            }
            let fields = prepared.body.fields(lease: lease, mode: mode)
            struct Receipt: Decodable { let messageId, id, image: String?; let images: [String]?; let files: [QueuedMessage.FileRef]? }
            submitted = true
            let ack: Receipt = try await core.request(base + "prompts", fields)
            guard writer.lease == lease else { requestHistory(); return }
            if let id = ack.messageId { resolveOutgoing(item.requestId, as: id) }
            if !showInTranscript, mode == "queue", let id = ack.id, writer.receipts?[id] == nil {
                if !item.pictures.isEmpty || item.files?.isEmpty == false {
                    let attachments = QueuedAttachments(images: item.pictures, files: item.files ?? [])
                    if attachments.byteCount <= queueCache.totalCostLimit {
                        queueCache.setObject(attachments, forKey: id as NSString, cost: attachments.byteCount)
                    }
                }
                if !(writer.outbox ?? []).contains(where: { $0.id == id }) {
                    writer.outboxVersion = nil
                    writer.outbox = (writer.outbox ?? []) + [QueuedMessage(id: id, mode: "queue", text: item.text, image: ack.image, images: ack.images, files: ack.files, failed: false, settings: item.settings)]
                }
            }
            clearPending(accepted: true)
            revision += 1
            writeGeneration += 1
            writer.state = "busy"
            core.activity.started(sessionID, cursor: cursor)
            requestHistory()
        } catch {
            awaitingStart = nil
            // An unsuccessful first connection cannot have submitted a prompt.
            // A retry may already have reached Core. Preserve its original ID.
            guard core.isPaired else { return }
            let status = (error as? OrbitFailure)?.status ?? 0
            if (error as? OrbitFailure)?.code == "request_withdrawn" {
                resolveOutgoing(item.requestId, as: nil)
                clearPending()
                notice = "这条消息已撤回，未重复发送。"
                requestHistory()
                return
            }
            let safeToEdit = submitted ? [400, 413, 429, 507].contains(status) : original != nil
            if !closed && safeToEdit {
                resolveOutgoing(item.requestId, as: nil)
                // A definitive rejection can be edited in place only if the
                // composer is still empty. Never replace the next draft.
                if draft.isEmpty && !hasAttachments && !loadingAttachment {
                    draft = original ?? item.text
                    draftIntent = PromptIntent(item)
                    images = item.pictures
                    files = item.files ?? []
                    clearPending()
                } else {
                    rejected = true
                }
            }
            if !Task.isCancelled { reportWriteError(error) }
            else if !submitted, item.files?.contains(where: { $0.video != nil }) == true {
                notice = "已取消本次视频上传。"
            }
        }
    }

    func perform(_ path: String, body: [String: Any] = [:], choice: SessionPreferences.Choice? = nil) async {
        guard core.isPaired, !action, let lease = writer.lease else { return }
        if path == "stop" {
            guard let id = body["turn"] as? UInt64, id == stoppableTurn else { return }
            turn.stopping = id
        }
        otherAction = true
        defer { otherAction = false }
        var fields = body
        fields["lease"] = lease
        do {
            let accepted: Bool = try await core.request(base + path, fields)
            if path == "stop" { requestHistory() }
            if path == "config", let key = body["configId"] as? String, let value = body["value"] as? String {
                guard accepted else { throw OrbitFailure(message: "电脑未确认设置，请重试。") }
                if key == "mode" { preferences.rememberApproval(value) }
                if let choice { preferences.confirmChoice(choice) }
                guard writer.lease == lease else { return }
                // The acknowledgement can arrive before the live event. A
                // second tap must see the first confirmed value immediately.
                if let options = live?.options, let index = options.firstIndex(where: { $0.id == key }) {
                    live?.options?[index] = Option(configId: key, currentValue: value, options: options[index].options)
                }
                if key == "model", let choice {
                    // Recheck dependent choices even if the live update preceded the acknowledgement.
                    restoreSettings = SessionRestore(attempted: ["model"], baseline: choice.fields)
                    settingsGeneration += 1
                }
            }
            notice = nil
        } catch {
            if path == "stop", writer.lease == lease { turn.stopping = nil }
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
    @Environment(\.orbitDevicePane) private var pane
    private let initialCreation: [String: String]?
    @State private var recoveryCreation: [String: String]?
    private var creationFields: [String: String]? { recoveryCreation ?? initialCreation }
    @State private var confirmRecovery = false
    let created: (Conversation, Chat) -> Void
    @State private var openedFromCreate: Bool
    @State private var createAttempt = 0
    @State private var creationError: String?
    @Environment(RecentHistory.self) private var recentHistory
    @State private var preview: ProjectHTML?
    let chat: Chat
    @State private var transcriptGeneration = 0
    private enum OptionsOrigin { case toolbar, model, speed }
    @State private var showApprovalSettings = false
    @State private var optionsOrigin: OptionsOrigin?
    @State private var replacement: QueuedMessage?
    @State private var editTask: Task<Void, Never>?
    @State private var showAttachments = false
    @State private var showClipboardSheet = false
    @State private var clipDraft = ClipboardDraftModel()
    @Environment(SharedClipboard.self) private var clipboard
    @State private var showPlugins = false
    @State private var reader = ReplyReader()
    @State private var dictation = ChatDictation()
    @FocusState private var composing: Bool
    @Environment(\.scenePhase) private var phase
    init(chat: Chat, conversation: Conversation, project: Project, host: String,
         creationFields: [String: String]? = nil,
         created: @escaping (Conversation, Chat) -> Void) {
        _openedFromCreate = State(initialValue: creationFields != nil)
        self.initialCreation = creationFields
        self.created = created
        self.context = host + " · " + project.name
        self.projectID = project.id
        self.conversation = conversation
        self.chat = chat
    }
    var body: some View {
        VStack(spacing: 0) {
            Transcript(chat: chat, reader: reader, dictating: dictation.phase != .idle,
                       maxColumnWidth: pane.chatColumnWidth)
                .id("\(chat.base)#\(transcriptGeneration)")
                .contentShape(Rectangle())
                .onTapGesture { composing = false }
                .environment(\.openURL, OpenURLAction { url in
                    guard let file = ProjectHTML(previewURL: url) else { return .systemAction }
                    preview = file
                    return .handled
                })
            controls.padding(.horizontal, 11).padding(.vertical, 6)
                .frame(maxWidth: pane.chatColumnWidth)
        }
        .overlayPreferenceValue(ComposerBounds.self) { anchor in
            if let anchor {
                GeometryReader { geometry in
                    let bounds = geometry[anchor]
                    let wheelInset = pane.isSidebar ? max(0, (geometry.size.width - pane.chatColumnWidth) / 2 - 36) : 0
                    let commands = ChatCommand.suggestions(for: chat.draft, available: chat.commandNames)
                    if composing, !commands.isEmpty, !showAttachments, chat.editingQueueID == nil, bounds.minY > 50 {
                        ChatCommandMenu(commands: commands) { command in
                            chat.draft = "/" + command.rawValue + " "
                            chat.notice = nil
                            composing = true
                        }
                        .frame(width: min(bounds.width, 380), height: min(bounds.minY - 6, CGFloat(commands.count) * 44))
                        .frame(width: bounds.width, height: bounds.minY - 6, alignment: .bottomLeading)
                        .offset(x: bounds.minX)
                    } else {
                        QuickPromptWheel(availableHeight: bounds.minY, trailingInset: wheelInset) { prompt in
                            if !chat.draft.isEmpty && !chat.draft.hasSuffix("\n") { chat.draft += "\n" }
                            chat.draft += prompt.text
                            composing = true
                        }
                        .disabled(chat.editingQueueID != nil)
                        .accessibilityHidden(showAttachments)
                    }
                    if chat.core.chatDelivery && creationFields == nil {
                        attachments(bounds: bounds, size: geometry.size)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .onDisappear {
            editTask?.cancel()
            dictation.cancel()
        }
        .onChange(of: ObjectIdentifier(chat)) { _, _ in dictation.cancel() }
        .onChange(of: pane.coversChat) { _, covered in
            if covered {
                composing = false
                showAttachments = false
                showApprovalSettings = false
                optionsOrigin = nil
                dictation.cancel()
            }
        }
        .onChange(of: phase) { _, phase in
            // Permission sheets temporarily make the scene inactive.
            if phase == .background || (phase == .inactive && dictation.phase == .recording) {
                dictation.interrupt()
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
                guard let lease = chat.writer.lease else { throw OrbitFailure(message: "对话状态已变化，请重新打开插件。") }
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
                VStack(alignment: pane.isSidebar ? .center : .leading, spacing: 2) {
                    let id = VisitID(host: chat.core.record.originKey, item: conversation.id)
                    Text(recentHistory.conversationTitle(for: id, fallback: conversation.title))
                        .font(.headline).lineLimit(1)
                    Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.accessibilityElement(children: .combine)
            }
            ToolbarItem(placement: .topBarTrailing) {
                if chat.canOpenSettings || !chat.history.isEmpty {
                    Menu {
                        if chat.canOpenSettings {
                            Button("会话设置", systemImage: "slider.horizontal.3") {
                                chat.openControls { optionsOrigin = .toolbar }
                            }
                        }
                        Button("重新显示消息", systemImage: "arrow.clockwise") {
                            composing = false
                            transcriptGeneration += 1
                        }
                    } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .hoverEffect(.highlight)
                    .popover(isPresented: optionsPopover(.toolbar)) {
                        optionsContent.frame(minWidth: 340, idealWidth: 360, minHeight: 340, idealHeight: 440)
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .task(id: "\(phase == .active)-\(createAttempt)") {
            guard phase == .active else { return }
            if let creationFields {
                creationError = nil
                do {
                    let row = try await chat.createSession(projectID: projectID, fields: creationFields)
                    try Task.checkCancellation()
                    let connected = Chat(core: chat.core, id: row.id, creationFields: creationFields)
                    let recovering = recoveryCreation == nil ? nil : chat
                    if let recovering {
                        await recovering.copyDraft(to: connected)
                        try Task.checkCancellation()
                        openedFromCreate = true
                        recoveryCreation = nil
                    } else {
                        connected.draft = chat.draft
                    }
                    created(row, connected)
                    if let recovering, recovering.base != connected.base { recovering.finishDraftTransfer() }
                } catch {
                    if !Task.isCancelled { creationError = error.localizedDescription }
                    return
                }
            }
        }
        // Replacing the connection restarts only reads. Creating a session is
        // a separate operation, with its own request ID and retry action.
        .task(id: "\(chat.base)-\(phase == .active)-\(creationFields == nil)-\(chat.core.refreshGeneration)") {
            if phase == .active, creationFields == nil { await chat.follow() }
        }
        .task(id: "\(chat.writer.lease ?? "")-\(chat.openingWriter)-\(phase == .active)-\(chat.core.modern)-\(chat.core.refreshGeneration)-\(chat.settingsGeneration)") {
            if phase == .active, !chat.openingWriter, chat.core.modern, let lease = chat.writer.lease { await chat.stream(lease: lease) }
        }
        .alert("在当前项目新建会话？", isPresented: $confirmRecovery) {
            Button("新建会话") {
                recoveryCreation = chat.core.newSessionFields(agent: projectID.hasPrefix("agy-") ? .antigravity : .codex)
                createAttempt += 1
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会带上本机草稿或尚未确认的首条消息，不会自动发送。请先确认原任务是否已在电脑执行。")
        }
        .alert("替换当前草稿？", isPresented: Binding(get: { replacement != nil }, set: { if !$0 { replacement = nil } }),
               presenting: replacement) { item in
            Button("替换草稿", role: .destructive) { applyQueueAction(.edit, item) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("取回排队消息后，输入框中原有的文字和附件会被替换。")
        }
        .alert("已找回排队消息", isPresented: Binding(get: { chat.recoveredEdit != nil }, set: { if !$0 { chat.recoveredEdit = nil } }),
               presenting: chat.recoveredEdit) { edit in
            Button(chat.hasDraft ? "替换草稿" : "放入输入框") { chat.restore(edit); composing = true }
            Button("放弃这条消息", role: .destructive) { chat.discardEdit() }
        } message: { _ in
            Text("上次编辑中断，这条消息已移出队列。")
        }
        .sheet(isPresented: Binding(get: { showApprovalSettings && !pane.isSidebar }, set: { if !$0 { showApprovalSettings = false } })) {
            approvalSettingsContent
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: Binding(get: { optionsOrigin != nil && !pane.isSidebar }, set: { if !$0 { optionsOrigin = nil } })) {
            optionsContent
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showClipboardSheet) {
            let remote = clipboard.remote
            let reason = remote.flatMap { clipDraft.problem($0, chat: chat, clipboard: clipboard, creating: creationFields != nil) }
            NavigationStack {
                ClipboardView(
                    clipboard: clipboard,
                    insertReason: reason,
                    onInsert: remote.map { item in
                        {
                            showClipboardSheet = false
                            clipDraft.take(item, chat: chat, clipboard: clipboard, creating: creationFields != nil,
                                           phase: phase, focused: composing, fromSheet: true) {
                                composing = true
                            }
                        }
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { showClipboardSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .tint(chatAccent)
        }
    }

    private func optionsPopover(_ origin: OptionsOrigin) -> Binding<Bool> {
        Binding(
            get: { pane.isSidebar && optionsOrigin == origin },
            set: { if !$0 && optionsOrigin == origin { optionsOrigin = nil } }
        )
    }

    private var approvalSettingsContent: some View {
        NavigationStack {
            Form {
                permissionSettings
                if let notice = chat.notice {
                    Section {
                        Text(notice).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(projectID.hasPrefix("agy-") ? "Antigravity 操作批准" : "Codex 操作批准")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { showApprovalSettings = false } }
        }
        .tint(chatAccent)
    }

    private var optionsContent: some View {
        let modelOptions = chat.composerOptions.filter { $0.id != "mode" }
        return NavigationStack {
            Form {
                Section {
                    if modelOptions.isEmpty {
                        Text("电脑尚未提供可切换的模型设置。").foregroundStyle(.secondary)
                    } else {
                        ForEach(modelOptions) { option in
                            Picker(option.label, selection: Binding(get: { option.currentValue }, set: { value in
                                Task { await chat.selectSetting(option.id, value: value) }
                            })) {
                                ForEach(option.options, id: \.value) { c in Text(option.display(c)).tag(c.value) }
                            }.disabled(!chat.canSelectSettings)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if chat.live?.options?.contains(where: { $0.id == "fast-mode" }) == true {
                            Text("快速模式会增加用量。")
                        }
                        if let hint = chat.settingsHint {
                            Text(hint)
                        }
                    }
                }
                if let notice = chat.notice {
                    Section {
                        Text(notice).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("会话设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { optionsOrigin = nil } }
        }
        .tint(chatAccent)
    }
    @ViewBuilder private var permissionSettings: some View {
        let isAntigravity = projectID.hasPrefix("agy-")
        let mode = chat.composerOptions.first(where: { $0.id == "mode" })
        Section {
            if let mode {
                ForEach(mode.options, id: \.value) { choice in
                    Button {
                        Task { await chat.selectSetting(mode.id, value: choice.value) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.display(choice))
                                let hint = [
                                    "workspace-write": "写入工作区外的文件或联网前询问",
                                    "read-only": "修改文件或联网前询问",
                                    "agent": "由 Codex 审查，可能有风险时询问",
                                    "agent-full-access": "可访问电脑上的文件和网络，风险较高",
                                    "default": "编辑文件和运行命令前，按电脑上的权限规则询问",
                                    "accept-edits": "自动批准工作区内的文件修改，运行命令前仍询问",
                                    "auto": "自动批准文件修改和安全命令，不可逆操作前询问",
                                    "plan": "执行任务前先制定完整方案",
                                ][choice.value] ?? choice.description
                                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            if mode.currentValue == choice.value { Image(systemName: "checkmark") }
                        }
                    }
                    .tint(choice.value == "agent-full-access" ? .orange : .primary)
                    .disabled(!chat.canSelectSettings)
                }
            } else if isAntigravity {
                Text("当前电脑端未提供可切换的模式，将遵循 Antigravity 在电脑上的权限规则。需要你决定时，聊天页会直接弹出待批准操作。")
                    .foregroundStyle(.secondary)
            } else {
                Text("电脑尚未提供可切换的批准模式。").foregroundStyle(.secondary)
            }
        } header: {
            Text("操作批准")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if mode != nil {
                    Text("此选择会用于这台电脑上同一助手的所有项目，包括新建和重新打开的对话。")
                }
                if mode != nil, let hint = chat.settingsHint {
                    Text(hint)
                }
                if isAntigravity {
                    Link(destination: URL(string: "https://antigravity.google/docs/ide/extensions/acp/#permissions")!) {
                        Label("Antigravity 权限说明", systemImage: "arrow.up.right.square")
                            .font(.footnote)
                    }
                } else if mode != nil {
                    Link(destination: URL(string: "https://developers.openai.com/codex/agent-approvals-security")!) {
                        Label("了解 Codex 操作批准", systemImage: "arrow.up.right.square")
                            .font(.footnote)
                    }
                }
            }
        }
    }
    @ViewBuilder private var controls: some View {
        if dictation.phase == .idle {
            chatControls
        } else {
            // Keep cancel and retry reachable even if the writer disconnects.
            ChatDictationBar(dictation: dictation, accent: chatAccent, canSend: chat.canSubmit,
                             stop: { finishDictation() }, send: { finishDictation(send: true) },
                             recognizeLocally: { finishDictation(onDevice: true) })
                .padding(.vertical, 2)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(uiColor: .separator)).allowsHitTesting(false) }
        }
    }

    private func finishDictation(send: Bool = false, onDevice: Bool = false) {
        let target = chat
        let original = target.draft
        let lease = target.writer.lease
        let mode = sendMode
        dictation.finish(using: target.core, onDevice: onDevice) { text in
            guard target === chat else { return }
            let unchanged = target.draft == original && target.writer.lease == lease
            if target.draft.last?.isWhitespace == false { target.draft += "\n" }
            target.draft += text
            guard send else { return }
            guard unchanged, phase == .active, target.send(mode) else {
                if target.notice == nil { target.notice = "文字已放入草稿，请确认后发送。" }
                return
            }
            composing = false
        }
    }

    private var chatControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let note = chat.streamError ?? chat.syncError ?? (chat.writer.state == "occupied" ? "其他设备正在使用此对话，暂时无法发送" : chat.notice) {
                HStack {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                    if chat.syncDisconnected || chat.streamDisconnected {
                        Button("立即重连") { chat.core.reconnect() }
                            .font(.footnote.weight(.semibold)).fixedSize()
                            .frame(minHeight: 44)
                    }
                }
            }
            if let request = chat.permissions.first {
                InlinePermissionCard(
                    request: request,
                    totalCount: chat.permissions.count,
                    responding: chat.responding,
                    accent: chatAccent
                ) { optionId in
                    Task { await chat.respond(to: request, option: optionId) }
                }
                .id(request.id)
            }
            switch chat.writer.state {
            case "loading" where chat.sessionUnavailable:
                if let creationError {
                    Button(creationError + " · 重试新建") { createAttempt += 1 }
                    Button("返回原会话") { recoveryCreation = nil; self.creationError = nil }
                } else if recoveryCreation != nil {
                    ProgressView("正在创建会话")
                } else {
                    HStack(spacing: 24) {
                        Button("重新同步") { chat.core.reconnect() }
                        Button("新建会话") { confirmRecovery = true }
                            .disabled(chat.action || chat.loadingAttachment || chat.core.hostInfo["mode"] != "prompt")
                    }.frame(minHeight: 44)
                }
            case "loading" where !openedFromCreate:
                if chat.syncError == nil { ProgressView("正在同步会话") }
            case "loading", "opening", "ready", "busy", "available", "occupied":
                if let creationError {
                    Button(creationError + " · 重试") { createAttempt += 1 }
                } else if chat.writer.state == "loading" && openedFromCreate {
                    Text(creationFields == nil ? "正在同步会话" : "正在创建会话").font(.footnote).foregroundStyle(.secondary)
                }
                ClipboardSuggestionPill(chat: chat, clipboard: clipboard, model: clipDraft, accent: chatAccent,
                                        focused: composing && !showClipboardSheet && !showAttachments,
                                        creating: creationFields != nil) {
                    composing = true
                }
                ChatCommandBar(chat: chat)
                    .id(ObjectIdentifier(chat))
                VStack(alignment: .leading, spacing: 0) {
                    let queue = chat.visibleQueue
                    let showsPendingRow = chat.pending != nil && !chat.sending
                    if !queue.isEmpty { queueView(queue, attachedToComposer: !showsPendingRow) }
                    if let progress = chat.videoProgress {
                        HStack {
                            ProgressView(value: progress) {
                                Text("正在上传原视频 \(progress, format: .percent.precision(.fractionLength(0)))")
                            }
                            Button("取消") { chat.cancelVideoUpload() }.frame(minHeight: 44)
                        }
                        .font(.footnote)
                        .padding(.horizontal, 10)
                    }
                    if let pending = chat.pending, !chat.sending {
                        HStack {
                            Text(verbatim: pending.text.isEmpty ? pending.files?.first?.name ?? "图片" : pending.text)
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Button("重试同一条") { chat.retry(pending.requestId) }
                                .disabled(!chat.writer.allowsSubmission(chatDelivery: chat.core.chatDelivery))
                            if chat.rejected {
                                Button("移除", role: .destructive) { chat.discardRejected(pending.requestId) }
                            }
                        }
                        .font(.footnote).frame(minHeight: 44)
                        .disabled(chat.action)
                    }
                    composer.disabled(chat.editingQueueID != nil)
                }
                .anchorPreference(key: ComposerBounds.self, value: .bounds) { $0 }
            case "readOnly": Label("只读 · 请在管理端的「设备与授权」检查权限", systemImage: "eye").font(.footnote)
            default: ProgressView(chat.writer.state == "loading" ? "正在同步会话" : "正在连接会话")
            }
        }
    }

    private func queueView(_ items: [QueuedMessage], attachedToComposer: Bool) -> some View {
        let compact = verticalSizeClass == .compact || composing
        return ChatQueueView(items: items, delivering: chat.writer.delivering, editing: chat.editingQueueID,
                      canGuide: chat.core.outboxSendNow && chat.writer.serialDelivery != true,
                      rowLimit: compact ? 1 : (chat.hasAttachments ? 2 : 4),
                      attachedToComposer: attachedToComposer,
                      thumbnail: { item, id in
            ConversationImage(core: chat.core, path: chat.base + "images/" + id,
                              localData: chat.queuedPreview(item), compact: true)
        }, select: { operation, item in
            if operation == .edit && chat.hasDraft {
                replacement = item
            } else {
                applyQueueAction(operation, item)
            }
        })
        .disabled(chat.action || chat.pending != nil || chat.loadingAttachment)
        .task {
            if !chat.core.outboxSendNow { _ = try? await chat.core.refreshHost() }
        }
    }

    private func applyQueueAction(_ operation: QueueAction, _ item: QueuedMessage) {
        if operation == .edit {
            guard editTask == nil else { return }
            editTask = Task {
                defer { editTask = nil }
                if await chat.updateQueue(.edit, id: item.id), !Task.isCancelled { composing = true }
            }
        } else {
            Task { _ = await chat.updateQueue(operation, id: item.id) }
        }
    }

    private func attachments(bounds: CGRect, size: CGSize) -> some View {
        @Bindable var chat = chat
        let loadTools = chat.canLoadCodexTools
        return ChatAttachmentPicker(bounds: bounds, size: size, limit: chat.core.multiImage ? 9 : 1,
                                    allowFiles: chat.core.chatFiles,
                                    allowVideos: !chat.isAntigravity && chat.core.hostInfo["chatVideoChunks"] == "1",
                                    isOpen: $showAttachments, images: $chat.images,
                                    files: $chat.files, notice: $chat.notice, loading: $chat.loadingAttachment,
                                    planMode: loadTools ? false : chat.live?.planMode, canChangePlan: canChangePlan,
                                    togglePlan: togglePlan, showClipboard: !clipboard.localKey.isEmpty ? {
            if let captured = clipDraft.cursor(chat: chat, focused: composing, allowAnyKind: true, clipboard: clipboard) {
                clipDraft.selectedRange = captured
            }
            showClipboardSheet = true
        } : nil, choosePlugin: loadTools || chat.live?.canListPlugins == true ? choosePlugin : nil,
                                    pursueGoal: loadTools || chat.live?.canSetGoal == true ? {
            guard !chat.hasAttachments else { chat.notice = "请先移除附件，目标只支持文字。"; return }
            if chat.draft.split(whereSeparator: \.isWhitespace).first != "/goal" {
                chat.draft = "/goal " + chat.draft
            }
            composing = true
        } : nil)
    }

    private func choosePlugin() {
        chat.openControls {
            guard chat.live?.canListPlugins == true else { chat.notice = "当前对话不支持插件。"; return }
            showPlugins = true
        }
    }

    private var canChangePlan: Bool {
        !chat.action && (chat.canLoadCodexTools || chat.writer.state == "ready") && (chat.writer.outbox ?? []).isEmpty
    }

    private func togglePlan() {
        guard canChangePlan else { return }
        let turnOn = chat.live?.planMode != true
        chat.openControls {
            guard let current = chat.live?.planMode else { chat.notice = "当前对话不支持方案模式。"; return }
            guard current != turnOn else { return }
            Task { await chat.perform("config", body: ["configId": "collaboration_mode", "value": turnOn ? "plan" : "default"]) }
        }
    }

    private var sendHint: String? {
        guard chat.pending == nil, chat.hasDraft, chat.core.chatDelivery else { return nil }
        if chat.commandsEnabled, let command = ChatCommand.parse(chat.draft) {
            if command.command == .btw { return "独立旁问" }
            if command.command == .goal && (command.argument.isEmpty || ["pause", "resume", "clear"].contains(command.argument.lowercased())) {
                return "管理目标"
            }
        }
        if chat.needsNewTurn {
            return chat.core.hostInfo["queuedSettings"] == "1" ? "排队发送" : "等待空闲"
        }
        guard chat.live?.running == true else { return nil }
        return chat.queueOnly || sendMode == .queued ? "排队发送" : "补充当前任务"
    }

    private var composer: some View {
        @Bindable var chat = chat
        let options = chat.composerOptions
        let model = options.first { $0.id == "model" }?.currentName
        let effort = options.first { $0.id == "reasoning_effort" }?.currentName
        let stopTurn = !chat.hasDraft && !chat.action && !chat.loadingAttachment ? chat.stoppableTurn : nil
        let enabled = chat.canSend || stopTurn != nil
        let compactDraft = verticalSizeClass == .compact || (composing && !chat.visibleQueue.isEmpty)

        return VStack(alignment: .leading, spacing: 0) {
            if chat.isAntigravity, options.contains(where: { $0.id == "mode" && $0.currentValue == "plan" }) {
                Button { showApprovalSettings = true } label: {
                    Label("方案模式", systemImage: "list.bullet")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(chatAccent.opacity(0.12), in: Capsule())
                        .frame(minHeight: 34)
                }
                .buttonStyle(.plain).padding(.leading, 8).padding(.top, 2)
            } else if chat.live?.planMode == true {
                Button(action: togglePlan) {
                    HStack(spacing: 5) {
                        Image(systemName: "list.bullet")
                        Text("方案模式")
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(chatAccent.opacity(0.12), in: Capsule())
                    .frame(minHeight: 34)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain).padding(.leading, 8).padding(.top, 2)
                .accessibilityHint("关闭方案模式").disabled(!canChangePlan)
            }
            if chat.loadingAttachment {
                ProgressView("正在读取附件")
                    .font(.footnote)
                    .padding(10)
            } else if chat.hasAttachments {
                DraftAttachmentsView(images: $chat.images, files: $chat.files, side: compactDraft ? 64 : 110)
            }

            ClipboardComposer(chat: chat, clipboard: clipboard, model: clipDraft, focus: $composing, compact: compactDraft)

            HStack(spacing: 0) {
                if chat.core.chatDelivery && creationFields == nil {
                    Button { showAttachments.toggle() } label: {
                        Image(systemName: "plus").font(.title2).frame(width: 44, height: 44)
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .hoverEffect(.highlight)
                    .accessibilityLabel("添加附件").accessibilityIdentifier("添加图片")
                    .disabled(chat.loadingAttachment || chat.editingQueueID != nil)
                }
                if model != nil || effort != nil || (chat.canOpenSettings && chat.core.modern) {
                    Button { chat.openControls { optionsOrigin = .model } } label: {
                        HStack(spacing: 4) {
                            if model == nil && effort == nil {
                                Text("会话设置").foregroundStyle(.secondary)
                            }
                            if let model { Text(model).fontWeight(.medium) }
                            if let effort { Text(effort).foregroundStyle(.secondary) }
                        }
                        .font(.subheadline).lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .hoverEffect(.highlight)
                    .popover(isPresented: optionsPopover(.model)) {
                        optionsContent.frame(minWidth: 340, idealWidth: 360, minHeight: 340, idealHeight: 440)
                    }
                    .accessibilityLabel("会话设置")
                    .accessibilityValue([model, effort].compactMap { $0 }.joined(separator: "，"))
                }

                Spacer(minLength: 0)

                if let sendHint {
                    Text(verbatim: sendHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 4)
                        .layoutPriority(1)
                }
                Button {
                    guard phase == .active else { return }
                    composing = false
                    showAttachments = false
                    chat.notice = nil
                    dictation.begin(stopReading: reader.stop, onNotice: { chat.notice = $0 })
                } label: {
                    Image(systemName: "mic").font(.title3)
                        .frame(width: 44, height: 44)
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .hoverEffect(.highlight)
                .accessibilityLabel("开始录音")
                .accessibilityHint("点停止可编辑文字，点箭头转写后发送")
                .disabled(chat.loadingAttachment || creationFields != nil)
                if let speed = options.first(where: { $0.id == "fast-mode" }) {
                    Button { optionsOrigin = .speed } label: {
                        Image(systemName: speed.currentValue == "on" ? "bolt.fill" : "bolt")
                            .font(.title3)
                            .scaleEffect(0.9) // Match the visible height of the adjacent shield.
                            .frame(width: 44, height: 44)
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .hoverEffect(.highlight)
                    .popover(isPresented: optionsPopover(.speed)) {
                        optionsContent.frame(minWidth: 340, idealWidth: 360, minHeight: 340, idealHeight: 440)
                    }
                    .accessibilityLabel("调整速度")
                    .accessibilityValue(speed.currentName)
                }
                if chat.canOpenSettings {
                    let modeName = options.first(where: { $0.id == "mode" })?.currentName
                    Button {
                        composing = false
                        chat.openControls { showApprovalSettings = true }
                    } label: {
                        Image(systemName: "exclamationmark.shield")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(colorScheme == .dark ? Color(red: 1, green: 0.62, blue: 0.42) : chatAccent)
                            .frame(width: 44, height: 44)
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .hoverEffect(.highlight)
                    .popover(isPresented: Binding(get: { pane.isSidebar && showApprovalSettings }, set: { if !$0 { showApprovalSettings = false } })) {
                        approvalSettingsContent.frame(minWidth: 340, idealWidth: 360, minHeight: 320, idealHeight: 420)
                    }
                    .accessibilityLabel("操作批准设置")
                    .accessibilityValue(modeName ?? "")
                }
                Button {
                    if let stopTurn {
                        composing = false
                        Task { await chat.perform("stop", body: ["turn": stopTurn]) }
                    } else if chat.send(sendMode) {
                        composing = false
                    }
                } label: {
                    Group {
                        if chat.sending || chat.restoringSettings || chat.openingWriter {
                            ProgressView().controlSize(.small).tint(chatAccent)
                        } else {
                            Image(systemName: stopTurn == nil ? "arrow.up" : "stop.fill")
                                .font(stopTurn == nil ? .title3.weight(.semibold) : .body.bold())
                                .foregroundStyle(enabled ? Color(uiColor: .systemBackground) : .secondary)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .background(enabled ? chatAccent : Color(uiColor: .tertiarySystemFill), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                }
                .hoverEffect(.highlight)
                .accessibilityLabel(chat.restoringSettings ? "正在恢复会话设置" : (chat.sending ? "正在发送" : (stopTurn == nil ? "发送" : "停止回复")))
                .accessibilityHint(sendHint ?? "")
                .contextMenu {
                    if chat.core.chatDelivery && !chat.queueOnly && chat.canSend {
                        let alternate = sendMode.alternate
                        Button(alternate.title, systemImage: alternate == .immediate ? "arrow.up" : "list.bullet") {
                            if chat.send(alternate) { composing = false }
                        }
                    }
                }
                .disabled(!enabled)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 2)
        }
        .padding(.vertical, 2)
        .background {
            Button("快捷键发送") {
                _ = chat.send(sendMode)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(dictation.phase != .idle || !chat.canSend)
            .hidden()
        }
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(uiColor: .separator)).allowsHitTesting(false) }
        .onChange(of: chat.hasAttachments) { _, hasAttachments in
            if hasAttachments { composing = true }
        }
    }
}

private struct InlinePermissionCard: View {
    let request: ToolPermission
    let totalCount: Int
    let responding: Bool
    let accent: Color
    let choose: (String) -> Void

    @State private var expanded = false

    private struct ActionItem: Identifiable {
        let optionId: String
        let name: String
        let kind: String
        var id: String { optionId.isEmpty ? "__cancel__" : optionId }
        var isReject: Bool { kind.hasPrefix("reject") || optionId.isEmpty }
    }

    private var actions: [ActionItem] {
        var items = request.options.map { ActionItem(optionId: $0.optionId, name: $0.name, kind: $0.kind) }
        if !items.contains(where: \.isReject) {
            items.append(ActionItem(optionId: "", name: "取消这项操作", kind: "reject_once"))
        }
        return items
    }

    private var primaryAllowID: String? {
        actions.first(where: { $0.kind == "allow_once" })?.id
            ?? actions.first(where: { !$0.isReject })?.id
    }

    private var detailText: String? {
        guard let raw = request.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw
    }

    private var detailIsLong: Bool {
        guard let detailText else { return false }
        return detailText.count > 140 || detailText.filter(\.isNewline).count >= 3
    }

    private var useHorizontalButtons: Bool {
        actions.count == 2 && actions.allSatisfy { $0.name.count <= 14 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(verbatim: request.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if responding {
                    ProgressView().controlSize(.small)
                } else if totalCount > 1 {
                    Text("1/\(totalCount)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .accessibilityLabel("共 \(totalCount) 项待批准")
                }
            }

            if let detailText {
                VStack(alignment: .leading, spacing: 4) {
                    Group {
                        if expanded {
                            ScrollView {
                                Text(verbatim: detailText)
                                    .font(.footnote.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 180)
                        } else {
                            Text(verbatim: detailText)
                                .font(.footnote.monospaced())
                                .lineLimit(4)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(8)
                    .background(Color(uiColor: .tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if detailIsLong {
                        Button(expanded ? "收起详情" : "展开完整内容") {
                            withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                        }
                        .font(.caption.weight(.medium))
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                    }
                }
            }

            if useHorizontalButtons {
                let ordered = actions.filter(\.isReject) + actions.filter { !$0.isReject }
                HStack(spacing: 8) {
                    ForEach(ordered) { item in
                        decisionButton(item)
                    }
                }
            } else {
                let ordered = actions.filter { $0.id == primaryAllowID }
                    + actions.filter { $0.id != primaryAllowID && !$0.isReject }
                    + actions.filter(\.isReject)
                VStack(spacing: 6) {
                    ForEach(ordered) { item in
                        decisionButton(item)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(accent.opacity(0.35))
                .allowsHitTesting(false)
        }
        .disabled(responding)
        .accessibilityIdentifier("inline-permission-card")
    }

    @ViewBuilder
    private func decisionButton(_ item: ActionItem) -> some View {
        if item.id == primaryAllowID {
            Button {
                choose(item.optionId)
            } label: {
                Text(verbatim: item.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(OrbitProminentButtonStyle(tint: accent))
        } else if item.isReject {
            Button(role: .destructive) {
                choose(item.optionId)
            } label: {
                Text(verbatim: item.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.bordered)
        } else {
            Button {
                choose(item.optionId)
            } label: {
                Text(verbatim: item.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.bordered)
            .tint(accent)
        }
    }
}

private struct ComposerBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let bounds = nextValue() { value = bounds }
    }
}

// Move only full groups to history. At least one group stays in the
// stable tail as the live reply and tool rows change.
struct TranscriptPages {
    static let groupSize = 6
    let historyCount: Int
    let tail: Range<Int>

    init(count: Int) {
        historyCount = max(0, count / Self.groupSize - 1)
        tail = historyCount * Self.groupSize ..< count
    }

    func history(_ page: Int) -> Range<Int> {
        let start = page * Self.groupSize
        return start ..< (start + Self.groupSize)
    }
}

private let followDistance: CGFloat = 80

@available(iOS 18.0, *)
struct TranscriptScrollMetrics: Equatable {
    let awayFromBottom: Bool
    let needsAlignment: Bool

    init(_ geometry: ScrollGeometry) {
        // A translucent navigation bar can make the visible rect taller than
        // the container. Compare both edges in scroll content coordinates.
        let height = geometry.contentSize.height
        let remaining = height - geometry.visibleRect.maxY
        let scrollable = height > geometry.containerSize.height
        awayFromBottom = scrollable && remaining >= followDistance
        needsAlignment = (scrollable && (remaining > 12 || remaining < -1)) ||
            abs(geometry.contentOffset.x + geometry.contentInsets.leading) > 1
    }
}

// Keep the scroll destination distinct from message IDs and inline image paths.
enum TranscriptTarget: Hashable { case end }

private struct LatestMessageButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .overlay { Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .contentShape(Circle())
        }.hoverEffect(.lift).accessibilityLabel("回到最新消息").padding()
    }
}

@available(iOS 18.0, *)
struct FollowChatEdge: ViewModifier {
    let showingTools: Bool
    let proxy: ScrollViewProxy
    var resumeLive: (() -> Void)? = nil
    @State private var metrics: TranscriptScrollMetrics?
    @State private var following = true
    @State private var userScrolling = false
    @State private var idle = true

    private var pinBottom: Bool { following && !userScrolling && !showingTools }
    private var needsRealignment: Bool {
        pinBottom && idle && metrics?.needsAlignment == true
    }

    private func jumpToEnd() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(TranscriptTarget.end, anchor: .bottom)
        }
    }

    func body(content: Content) -> some View {
        content
            // A jump targets the last page once. Keep the bottom edge fixed during
            // the resize itself, without retaining a lazy row as the position.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(pinBottom ? .bottom : nil, for: .sizeChanges)
            .onScrollGeometryChange(for: TranscriptScrollMetrics.self) { geometry in
                TranscriptScrollMetrics(geometry)
            } action: { _, current in
                metrics = current
            }
            .onScrollPhaseChange { _, phase, context in
                idle = phase == .idle
                if phase == .interacting { userScrolling = true }
                guard phase == .idle, userScrolling else { return }
                userScrolling = false
                // Only a completed drag can opt out of following. A keyboard
                // resize or a new reply must not bring up the button on its own.
                let current = TranscriptScrollMetrics(context.geometry)
                metrics = current
                following = !current.awayFromBottom
            }
            .task(id: needsRealignment) {
                // Coalesce phase and geometry updates for one layout pass.
                // Never tear down the transcript or scroll on every offset change.
                guard needsRealignment else { return }
                await Task.yield()
                guard !Task.isCancelled, needsRealignment else { return }
                jumpToEnd()
            }
            .overlay(alignment: .bottom) {
                // New output can move offscreen during inspection without a drag.
                if (!following || resumeLive != nil) && !userScrolling && metrics?.awayFromBottom == true {
                    LatestMessageButton {
                        resumeLive?()
                        following = true
                        // Otherwise entering follow mode schedules the jump above.
                        if showingTools || !idle { jumpToEnd() }
                    }
                }
            }
    }
}

private struct LegacyAwayFromBottom: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct LegacyFollowChatEdge: ViewModifier {
    let showingTools: Bool
    let proxy: ScrollViewProxy
    let revision: Int
    let resumeLive: (() -> Void)?
    @State private var follow = true

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(.bottom)
            .onPreferenceChange(LegacyAwayFromBottom.self) { follow = !$0 }
            .onChange(of: revision) { _, _ in
                if follow && !showingTools { proxy.scrollTo(TranscriptTarget.end, anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !follow {
                    LatestMessageButton {
                        resumeLive?()
                        follow = true
                        proxy.scrollTo(TranscriptTarget.end, anchor: .bottom)
                    }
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
    @Environment(SharedClipboard.self) private var clipboard
    let chat: Chat
    let reader: ReplyReader
    let dictating: Bool
    let maxColumnWidth: CGFloat
    private enum DetailGroup { case working, result }
    @State private var expandedGroup: DetailGroup?
    @State private var expandedStepID: String?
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
                              localData: chat.pending.flatMap { m.id == "sending/" + $0.requestId && $0.pictures.indices.contains(index) ? $0.pictures[index].data : nil })
        }
    }
    private func rows(_ messages: ArraySlice<Message>, width: CGFloat, progress: TranscriptProgress) -> some View {
        ForEach(messages) { m in
            VStack(alignment: .leading, spacing: 0) {
                if m.role == "user" {
                    HStack {
                        Spacer(minLength: max(28, width * 0.12))
                        VStack(alignment: .trailing, spacing: 6) {
                            messageImages(m)
                            ForEach(Array((m.files ?? []).enumerated()), id: \.offset) { _, name in
                                Label(name, systemImage: "paperclip").font(.subheadline)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            if !m.text.isEmpty {
                                Text(verbatim: m.text)
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 15).padding(.vertical, 10)
                                    .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
                                    .contextMenu {
                                        Button("复制", systemImage: "doc.on.doc") {
                                            clipboard.copyText(m.text)
                                        }
                                    }
                            }
                        }
                    }
                } else {
                    if m.role == "assistant", let steps = progress.before[m.id] {
                        CodexActivityRows(steps: steps, expandedID: $expandedStepID)
                            .padding(.bottom, 22)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        messageImages(m)
                        if !m.text.isEmpty {
                            AnswerText(text: m.text, core: chat.core, sessionBase: chat.base, layouts: chat.layouts,
                                       isStreaming: chat.live?.messageId == m.id && chat.live?.running == true)
                                .lineSpacing(4)
                        }
                        if m.canReadAloud {
                            ReplyActions(message: m, finished: chat.finishedAt[m.id], reader: reader, core: chat.core, dictating: dictating)
                        }
                    }
                }
            }
            .padding(.horizontal, 21)
            .frame(width: width, alignment: .leading)
        }
    }

    private func closeProgressDetails() {
        expandedStepID = nil
        expandedGroup = nil
    }

    @ViewBuilder private func footer(_ progress: TranscriptProgress, group: DetailGroup?) -> some View {
        if !progress.tail.isEmpty {
            CodexActivityRows(steps: progress.tail, expandedID: $expandedStepID)
        }
        if let summary = progress.summary {
            ChatProgressView(progress: summary, expanded: Binding(
                get: { group != nil && expandedGroup == group },
                set: { expandedGroup = $0 ? group : nil }
            ), antigravity: chat.isAntigravity, turn: chat.live?.turn)
        }
        if let status = progress.status {
            ChatProgressView(progress: status, expanded: .constant(false), turn: chat.live?.turn)
        }
    }

    var body: some View {
        GeometryReader { size in
            ScrollViewReader { proxy in
                let messages = chat.messages
                let progress = chat.progress(in: messages)
                let group: DetailGroup? = progress.summary?.hasDetails == true
                    ? (progress.summary?.live == true ? .working : .result) : nil
                let showingSummary = group != nil && expandedGroup == group
                let showingTools = showingSummary || progress.contains(step: expandedStepID)
                let resumeLive: (() -> Void)? = showingTools && !chat.isAntigravity && chat.live?.running == true
                    ? closeProgressDetails : nil
                let pages = TranscriptPages(count: messages.count)
                // Constrain the text while keeping the scroll view full-width.
                let columnWidth = min(size.size.width, maxColumnWidth)
                let transcript = ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(0..<pages.historyCount, id: \.self) { page in
                            VStack(alignment: .leading, spacing: 22) {
                                rows(messages[pages.history(page)], width: columnWidth, progress: progress)
                            }
                        }
                        // The scroll target and the live rows are one lazy item.
                        // A separate spacer could outlive all the visible text.
                        VStack(alignment: .leading, spacing: 22) {
                            rows(messages[pages.tail], width: columnWidth, progress: progress)
                            footer(progress, group: group)
                                .padding(.horizontal, 21)
                                .frame(width: columnWidth, alignment: .leading)
                        }
                        .frame(width: columnWidth, alignment: .leading)
                        .padding(.bottom, 35)
                        .id(TranscriptTarget.end)
                    }
                    .frame(width: columnWidth, alignment: .leading)
                    .frame(width: size.size.width)
                    .padding(.top, 12)
                    .background {
                        if #unavailable(iOS 18.0) {
                            // Measure the stack itself, which stays mounted even
                            // when the final page has been recycled.
                            GeometryReader { stack in
                                let remaining = stack.frame(in: .named("chat")).maxY - size.size.height
                                Color.clear.preference(key: LegacyAwayFromBottom.self, value: remaining >= followDistance)
                            }
                        }
                    }
                }
                .coordinateSpace(name: "chat").scrollDismissesKeyboard(.interactively)
                .onChange(of: group) { _, _ in expandedGroup = nil }
                .accessibilityIdentifier("chat-transcript")
                if #available(iOS 18.0, *) {
                    transcript.modifier(FollowChatEdge(showingTools: showingTools, proxy: proxy, resumeLive: resumeLive))
                } else {
                    transcript.modifier(LegacyFollowChatEdge(showingTools: showingTools, proxy: proxy,
                                                             revision: chat.revision, resumeLive: resumeLive))
                }
            }
        }
        .onChange(of: chat.live?.turn) { _, _ in closeProgressDetails() }
        .onChange(of: chat.live?.running) { _, _ in expandedStepID = nil }
        .onAppear { visible = true; resetSpeech() }
        .onReceive(chat.replyUpdates) { update in
            guard visible, autoRead, phase == .active else { return }
            narration.observe(update.rows, baseline: update.baseline)
        }
        .task(id: reader.active == nil && !dictating ? narration.pending.first : nil) {
            guard visible, autoRead, phase == .active, reader.active == nil, reader.error == nil, !dictating,
                  let first = narration.pending.first else { return }
            // Coalesce arriving tokens before handing a phrase to the speech engine.
            if first.text.last?.isPunctuation != true {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            }
            guard !Task.isCancelled, reader.active == nil, let line = narration.pop() else { return }
            reader.toggle(id: line.id, text: line.text, core: chat.core)
        }
        .onChange(of: autoRead) { resetSpeech() }
        .onChange(of: phase) { resetSpeech() }
        .onDisappear { visible = false; resetSpeech() }
        .alert("无法朗读", isPresented: Binding(get: { reader.error != nil }, set: { if !$0 { reader.error = nil } })) {
            Button("好") { reader.error = nil }
        } message: { Text(reader.error ?? "") }
    }
}

private struct ReplyActions: View {
    @Environment(SharedClipboard.self) private var clipboard
    let message: Message
    let finished: Date?
    let reader: ReplyReader
    let core: Connection
    let dictating: Bool
    @State private var copied = false
    var body: some View {
        HStack(spacing: 0) {
            Button { clipboard.copyText(message.text); copied = true } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 40, height: 44)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }.hoverEffect(.highlight).accessibilityLabel("复制回复")
            Button { reader.toggle(id: message.id, text: message.text, core: core) } label: {
                Image(systemName: reader.active == message.id ? "stop.fill" : "speaker.wave.2").frame(width: 40, height: 44)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }.hoverEffect(.highlight).accessibilityLabel(reader.active == message.id ? "停止朗读" : "朗读回复")
                .disabled(dictating)
            ShareLink(item: message.text) {
                Image(systemName: "square.and.arrow.up").frame(width: 40, height: 44)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }.hoverEffect(.highlight).accessibilityLabel("分享回复")
            if let finished { Text(finished, style: .time).font(.caption).padding(.leading, 4) }
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .task(id: copied) {
            if copied { try? await Task.sleep(for: .seconds(2)); copied = false }
        }
    }
}
