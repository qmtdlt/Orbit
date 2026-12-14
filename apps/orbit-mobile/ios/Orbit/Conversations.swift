import CryptoKit
import SwiftUI

// The library timestamp can change for edits and partial replies. Only track
// work accepted by this pairing or observed running in the open chat.
@MainActor @Observable final class ConversationActivity {
    enum Status: String, Codable { case running, unread }

    private let key: String
    private var states: [String: Status]
    @ObservationIgnored private var cursors: [String: String] = [:]
    @ObservationIgnored private var outboxes: [String: (version: String, failed: Bool)] = [:]
    @ObservationIgnored private var sawAssistant = Set<String>()
    @ObservationIgnored private var historyLimited = Set<String>()
    var viewing: String? {
        didSet {
            if let viewing, states[viewing] == .unread { set(nil, for: viewing) }
        }
    }

    init(_ host: PairedHost) {
        let scope = host.originKey + "/" + host.dataKey
        key = "orbit.activity." + SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        states = UserDefaults.standard.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: Status].self, from: $0)
        } ?? [:]
    }

    func discard() {
        states.removeAll()
        cursors.removeAll()
        outboxes.removeAll()
        sawAssistant.removeAll()
        historyLimited.removeAll()
        UserDefaults.standard.removeObject(forKey: key)
    }

    subscript(id: String) -> Status? { states[id] }

    private func set(_ status: Status?, for id: String) {
        guard states[id] != status else { return }
        states[id] = status
        if status != .running {
            cursors[id] = nil
            outboxes[id] = nil
            sawAssistant.remove(id)
            historyLimited.remove(id)
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(states), forKey: key)
    }

    func started(_ id: String, cursor: String) {
        cursors[id] = cursor
        set(.running, for: id)
    }

    func ended(_ id: String, completed: Bool) {
        guard states[id] == .running else { return }
        set(completed && viewing != id ? .unread : nil, for: id)
    }

    func archived(_ id: String) { set(nil, for: id) }

    // The list only requests deltas for visible, pending rows. Its cursor is
    // independent of the transcript so checking status cannot consume messages.
    func refresh(_ id: String, core: Connection) async throws {
        struct Update: Decodable {
            struct Change: Decodable { let role: String }
            let changes: [Change]
            let cursor: String
            let writer: Writer
        }
        let base = "v1/sessions/\(id)/"
        let previous = outboxes[id]
        var fields = ["cursor": cursors[id] ?? ""]
        fields["outboxVersion"] = previous?.version
        let update: Update
        do {
            if historyLimited.contains(id) {
                let status: Writer = try await core.request(base + "writer")
                update = Update(changes: [], cursor: cursors[id] ?? "", writer: status)
            } else {
                update = try await core.request(base + "updates", fields)
            }
        } catch let failure as OrbitFailure where failure.code == "history_limit" && !historyLimited.contains(id) {
            historyLimited.insert(id)
            outboxes[id] = nil
            let status: Writer = try await core.request(base + "writer")
            update = Update(changes: [], cursor: cursors[id] ?? "", writer: status)
        } catch {
            outboxes[id] = nil
            throw error
        }
        try Task.checkCancellation()
        guard core.isPaired, viewing != id, states[id] == .running else { return }
        let writer = update.writer
        // Closed conversations only need to know whether the queue is blocked.
        var failed = writer.outbox?.first?.failed == true
        if let previous, writer.outboxVersion == previous.version { failed = previous.failed }
        outboxes[id] = writer.outboxVersion.map { (version: $0, failed: failed) }
        if update.changes.last?.role == "assistant" { sawAssistant.insert(id) }
        if writer.state == "busy", !failed {
            cursors[id] = update.cursor
            return
        }
        // Core releases idle writers after a few minutes. In that case use
        // the actual reply in history, never the catalog modification date.
        var completed = update.changes.last?.role == "assistant" || sawAssistant.contains(id)
        if let lease = writer.lease, core.modern {
            let live: Live = try await core.request(base + "live", ["lease": lease, "after": 0])
            try Task.checkCancellation()
            guard core.isPaired, viewing != id, !live.running else { return }
            completed = live.phase == "idle" && live.outcome != "failed" && live.outcome != "stopped"
                && !failed && (live.outcome == "completed" || live.messageId != nil || completed)
        }
        ended(id, completed: completed && !failed)
    }
}

struct ConversationLink: Hashable, Identifiable {
    let id: VisitID
    var creationFields: [String: String]?
    var routeID: VisitID?
    var navigationID: VisitID { routeID ?? id }
    let deviceID: UUID
    let project: Project
    let conversation: Conversation
    let date: Date?

    @MainActor init(core: Connection, project: Project, conversation: Conversation) {
        id = VisitID(host: core.record.originKey, item: conversation.id)
        deviceID = core.id
        self.project = project
        self.conversation = conversation
        date = (try? Date(conversation.updatedAt, strategy: .iso8601))
            ?? (try? Date(conversation.updatedAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}

struct LibraryIndex: Codable {
    var projects: [Project]
    var sessions: [Conversation]
    var agents: [String]?
    var removedProjects: [Project]?
    var unavailableAgents: [String]?

    // Only successful providers can authoritatively remove rows. Respect the
    // host's explicit visibility changes even on a partial response.
    mutating func retainUnavailable(from old: LibraryIndex) {
        guard let unavailableAgents, !unavailableAgents.isEmpty else { return }
        let providers = Set(unavailableAgents)
        let projectIDs = Set((projects + (removedProjects ?? [])).map(\.id))
        let sessionIDs = Set(sessions.map(\.id))
        func keep(_ p: Project) -> Bool {
            providers.contains(p.agent.rawValue) && !projectIDs.contains(p.id)
        }
        projects += old.projects.filter(keep)
        let hidden = (old.removedProjects ?? []).filter(keep)
        if !hidden.isEmpty { removedProjects = (removedProjects ?? []) + hidden }
        sessions += old.sessions.filter {
            providers.contains($0.id.hasPrefix("agy-") ? "Antigravity" : "Codex") && !sessionIDs.contains($0.id)
        }
    }
}

struct HostLibrary {
    let index: LibraryIndex
    let conversations: [ConversationLink]
    let sessionsByProject: [String: [Conversation]]
    var projects: [Project] { index.projects }

    @MainActor init(_ index: LibraryIndex, core: Connection) {
        self.index = index
        let allProjects = index.projects + (index.removedProjects ?? [])
        let byID = Dictionary(allProjects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        conversations = index.sessions.compactMap { session -> ConversationLink? in
            guard let id = session.projectId, let project = byID[id] else { return nil }
            return ConversationLink(core: core, project: project, conversation: session)
        }.sorted {
            if $0.date == $1.date { return $0.conversation.id < $1.conversation.id }
            return ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
        }
        sessionsByProject = Dictionary(grouping: conversations, by: { $0.project.id }).mapValues { $0.map(\.conversation) }
    }
}

extension Connection {
    func restoreLibrary() async {
        guard !restoredLibrary, cachedLibrary == nil else { return }
        let index = await cache.library()
        restoredLibrary = true
        guard cachedLibrary == nil, isPaired, let index else { return }
        cachedLibrary = HostLibrary(index, core: self)
        restoreAgents(index.agents)
    }

    func library(force: Bool = false, info: [String: String]? = nil) async throws -> HostLibrary {
        await restoreLibrary()
        if let libraryRequest { return try await libraryRequest.value }
        if !force, let cachedLibrary, let libraryUpdated,
           Date().timeIntervalSince(libraryUpdated) < (cachedLibrary.index.unavailableAgents?.isEmpty == false ? 5 : 30) {
            return cachedLibrary
        }
        let generation = refreshGeneration
        let task = Task { try await self.fetchLibrary(force: force, info: info) }
        libraryRequest = task
        defer { if generation == refreshGeneration { libraryRequest = nil } }
        return try await task.value
    }

    private func fetchLibrary(force: Bool, info: [String: String]?) async throws -> HostLibrary {
        let revision = libraryRevision
        let capabilities: [String: String]
        if let info { capabilities = info } else { capabilities = try await refreshHost(force: force) }
        var index: LibraryIndex
        if capabilities["conversationIndex"] == "1" {
            index = try await request("v1/conversations")
        } else {
            let projects: [Project] = try await request("v1/projects")
            var all: [Conversation] = []
            for project in projects {
                let sessions: [Conversation] = try await request("v1/projects/\(project.id)/sessions")
                all += sessions.map { Conversation(id: $0.id, title: $0.title, updatedAt: $0.updatedAt, projectId: project.id) }
            }
            index = LibraryIndex(projects: projects, sessions: all)
        }
        try Task.checkCancellation()
        guard isPaired else { throw CancellationError() }
        if revision != libraryRevision, let cachedLibrary { return cachedLibrary }
        if let previous = cachedLibrary?.index { index.retainUnavailable(from: previous) }
        index.agents = agents?.map(\.rawValue)
        let result = HostLibrary(index, core: self)
        cachedLibrary = result
        libraryUpdated = Date()
        await cache.save(index)
        return result
    }

    func rememberProject(_ project: Project) async {
        await restoreLibrary()
        if cachedLibrary == nil, let libraryRequest { _ = try? await libraryRequest.value }
        guard isPaired else { return }
        var index = cachedLibrary?.index ?? LibraryIndex(projects: [], sessions: [], agents: agents?.map(\.rawValue))
        let restored = index.removedProjects?.first { $0.id == project.id }
        index.removedProjects?.removeAll { $0.id == project.id }
        if !index.projects.contains(where: { $0.id == project.id }) {
            index.projects.append(restored ?? project)
        }
        libraryRevision += 1
        libraryUpdated = nil
        cachedLibrary = HostLibrary(index, core: self)
        await cache.save(index)
    }

    func removeProject(_ project: Project) async throws {
        let _: Bool = try await request("v1/projects/\(project.id)/remove", [:])
        libraryRevision += 1
        libraryUpdated = nil
        guard var index = cachedLibrary?.index else { return }
        index.projects.removeAll { $0.id == project.id }
        if index.removedProjects?.contains(where: { $0.id == project.id }) != true {
            index.removedProjects = (index.removedProjects ?? []) + [project]
        }
        cachedLibrary = HostLibrary(index, core: self)
        await cache.save(index)
    }

    func archiveConversation(_ session: Conversation) async throws {
        let info = try await refreshHost()
        guard info["archiveCodexSession"] == "1" else {
            throw OrbitFailure(message: "请先更新这台电脑上的 Orbit Core，再下拉刷新。")
        }
        guard pendingRequestIDs[session.id] == nil, !queueEditsInFlight.contains(session.id),
              !unconfirmed.hasPendingMessage(for: session.id) else {
            throw OrbitFailure(message: "请先打开对话，确认待发送消息的状态。")
        }
        let archived: Bool = try await request("v1/sessions/\(session.id)/archive", [:])
        guard archived else { throw OrbitFailure(message: "电脑未确认归档，请刷新后重试。") }
        activity.archived(session.id)
        libraryRevision += 1
        libraryUpdated = nil
        guard isPaired, var index = cachedLibrary?.index else { return }
        index.sessions.removeAll { $0.id == session.id }
        if let i = index.projects.firstIndex(where: { $0.id == session.projectId }) {
            let project = index.projects[i]
            let count = index.sessions.lazy.filter { $0.projectId == project.id }.count
            index.projects[i] = Project(id: project.id, name: project.name, path: project.path, count: count)
        }
        cachedLibrary = HostLibrary(index, core: self)
        await cache.save(index)
    }

    func rememberCreated(_ session: Conversation, project: Project) async {
        libraryRevision += 1
        libraryUpdated = nil
        guard isPaired, var index = cachedLibrary?.index else { return }
        if !index.sessions.contains(where: { $0.id == session.id }) {
            index.sessions.append(Conversation(id: session.id, title: session.title, updatedAt: session.updatedAt, projectId: project.id))
        }
        cachedLibrary = HostLibrary(index, core: self)
        await cache.save(index)
    }
}

@MainActor @Observable final class LibraryResults {
    struct Issue: Identifiable {
        let id = UUID()
        let message: String
        let retryDelay: Int?
    }

    private(set) var errors: [UUID: Issue] = [:]
    private(set) var pending = Set<UUID>()
    @ObservationIgnored private var attempts: [UUID: UUID] = [:]

    func load(_ devices: [Connection], force: Bool = false) async {
        let active = Set(devices.map(\.id))
        pending.formIntersection(active)
        errors = errors.filter { active.contains($0.key) }
        attempts = attempts.filter { active.contains($0.key) }
        await withTaskGroup(of: Void.self) { group in
            for device in devices {
                group.addTask { @MainActor [self] in await load(device, force: force) }
            }
        }
    }

    func load(_ device: Connection, force: Bool, retrying issue: Issue? = nil) async {
        let id = device.id
        guard device.isPaired, !Task.isCancelled else { return }
        if let issue {
            guard errors[id]?.id == issue.id else { return }
        } else {
            if force && (errors[id]?.retryDelay != nil || device.refreshInFlight) { device.reconnect() }
            pending.insert(id)
            errors[id] = nil
        }
        let attempt = UUID()
        attempts[id] = attempt
        defer { if attempts[id] == attempt { pending.remove(id) } }
        do {
            _ = try await device.library(force: force)
            guard !Task.isCancelled, attempts[id] == attempt else { return }
            errors[id] = nil
        } catch {
            guard !Task.isCancelled, attempts[id] == attempt, device.isPaired else { return }
            if let failure = error as? URLError {
                let delay = min(30, (issue?.retryDelay ?? 2) * 2)
                errors[id] = Issue(message: OrbitHTTP.connectionMessage(failure), retryDelay: delay)
            } else if !(error is CancellationError) {
                errors[id] = Issue(message: error.localizedDescription, retryDelay: nil)
            }
        }
    }
}
