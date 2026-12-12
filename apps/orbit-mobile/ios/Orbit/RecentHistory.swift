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

    fileprivate mutating func open(_ id: VisitID) {
        guard ids.first != id else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
    }

    fileprivate mutating func forget(_ host: String) {
        ids.removeAll { $0.host == host }
    }

    // Resolve visits against the current response so names, counts and membership stay live.
    func ordered<Row>(_ rows: [Row], by id: (Row) -> VisitID) -> [Row] {
        guard !ids.isEmpty, !rows.isEmpty else { return rows }
        var remaining = Dictionary(rows.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Row] = []
        for visit in ids {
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
        var seen = Set<ShortcutKey>()
        var shortcuts: [Row] = []
        for row in ordered(latest, by: id) {
            let name = title(row).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard seen.insert(ShortcutKey(agent: agent(row), name: name)).inserted else { continue }
            shortcuts.append(row)
            if shortcuts.count == limit { break }
        }
        return shortcuts
    }
}

@MainActor @Observable final class RecentHistory {
    private struct Visits: Codable {
        var projects = VisitOrder()
        var conversations = VisitOrder()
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

    func forget(host: String) {
        visits.projects.forget(host)
        visits.conversations.forget(host)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(visits) { defaults.set(data, forKey: Self.key) }
    }
}
