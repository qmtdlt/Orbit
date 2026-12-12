import SwiftUI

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
        if !force, let cachedLibrary, let libraryUpdated, Date().timeIntervalSince(libraryUpdated) < 30 {
            return cachedLibrary
        }
        let task = Task { try await self.fetchLibrary(force: force, info: info) }
        libraryRequest = task
        defer { libraryRequest = nil }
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
    private(set) var errors: [UUID: String] = [:]
    private(set) var pending = Set<UUID>()
    private var generation = UUID()

    func load(_ devices: [Connection], force: Bool = false) async {
        let current = UUID()
        generation = current
        pending = Set(devices.map(\.id))
        errors = [:]
        await withTaskGroup(of: Void.self) { group in
            for device in devices {
                group.addTask { @MainActor [self] in
                    do {
                        _ = try await device.library(force: force)
                        guard !Task.isCancelled, generation == current else { return }
                    } catch {
                        guard !Task.isCancelled, generation == current else { return }
                        errors[device.id] = error.localizedDescription
                    }
                    pending.remove(device.id)
                }
            }
        }
    }
}
