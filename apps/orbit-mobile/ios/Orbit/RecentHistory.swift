import Foundation
import Observation

struct VisitID: Hashable, Codable {
    let host: String
    let item: String
}

private struct ShortcutKey: Hashable {
    let agent: ProjectAgent
    let name: String
}

struct VisitOrder: Codable {
    private(set) var ids: [VisitID] = []
    // Older saved histories have no pins. Keep visit order independent of pin order.
    private var pins: [VisitID]?

    func isPinned(_ id: VisitID) -> Bool { pins?.contains(id) == true }

    fileprivate mutating func setPinned(_ pinned: Bool, for id: VisitID) {
        pins?.removeAll { $0 == id }
        if pinned { pins = [id] + (pins ?? []) }
    }

    fileprivate mutating func open(_ id: VisitID) {
        guard ids.first != id else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
    }

    fileprivate mutating func forget(_ host: String) {
        ids.removeAll { $0.host == host }
        pins?.removeAll { $0.host == host }
    }

    // Resolve visits against the current response so names, counts and membership stay live.
    func ordered<Row>(_ rows: [Row], prioritizing priority: [VisitID] = [], by id: (Row) -> VisitID) -> [Row] {
        guard !priority.isEmpty || !ids.isEmpty, !rows.isEmpty else { return rows }
        var remaining = Dictionary(rows.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Row] = []
        for visit in priority + ids {
            if let row = remaining.removeValue(forKey: visit) {
                result.append(row)
            }
        }
        result += rows.filter { remaining[id($0)] != nil }
        return result
    }

    func shortcuts<Row>(_ rows: [Row], limit: Int, updated: (Row) -> Date?, by id: (Row) -> VisitID,
                         agent: (Row) -> ProjectAgent, title: (Row) -> String) -> [Row] {
        guard limit > 0 else { return [] }
        let latest = rows.sorted { (updated($0) ?? .distantPast) > (updated($1) ?? .distantPast) }
        let pinned = Set(pins ?? [])
        var seen = Set<ShortcutKey>()
        var recentCount = 0
        var shortcuts: [Row] = []
        for row in ordered(latest, prioritizing: pins ?? [], by: id) {
            // Keep every explicit pin, but skip matching titles in the ordinary recents.
            let name = title(row).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let first = seen.insert(ShortcutKey(agent: agent(row), name: name)).inserted
            if !pinned.contains(id(row)) {
                guard first else { continue }
                recentCount += 1
            }
            shortcuts.append(row)
            if recentCount == limit { break }
        }
        return shortcuts
    }
}

@MainActor @Observable final class RecentHistory {
    private struct Visits: Codable {
        var projects = VisitOrder()
        var conversations = VisitOrder()
        var conversationTitles: [VisitID: String]?
    }

    private static let key = "orbit.recentVisits"
    private let defaults: UserDefaults
    private var visits: Visits
    var projects: VisitOrder { visits.projects }
    var conversations: VisitOrder { visits.conversations }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        visits = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Visits.self, from: $0) } ?? Visits()
    }

    func open(host: String, project: String, conversation: String? = nil) {
        let projectID = VisitID(host: host, item: project)
        let conversationID = conversation.map { VisitID(host: host, item: $0) }
        guard projects.ids.first != projectID || (conversationID != nil && conversations.ids.first != conversationID) else { return }
        visits.projects.open(projectID)
        if let conversationID { visits.conversations.open(conversationID) }
        save()
    }

    func setPinned(_ pinned: Bool, for id: VisitID) {
        guard conversations.isPinned(id) != pinned else { return }
        visits.conversations.setPinned(pinned, for: id)
        save()
    }

    func conversationTitle(for id: VisitID, fallback: String) -> String {
        visits.conversationTitles?[id] ?? fallback
    }

    func renameConversation(_ id: VisitID, to draft: String) {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        var titles = visits.conversationTitles ?? [:]
        titles[id] = title.isEmpty ? nil : title
        visits.conversationTitles = titles
        save()
    }

    func forget(host: String) {
        visits.projects.forget(host)
        visits.conversations.forget(host)
        visits.conversationTitles = visits.conversationTitles?.filter { $0.key.host != host }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(visits) { defaults.set(data, forKey: Self.key) }
    }
}
