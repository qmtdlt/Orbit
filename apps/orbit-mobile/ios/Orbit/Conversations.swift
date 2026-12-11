import SwiftUI

struct ConversationLink: Hashable, Identifiable {
    struct ID: Hashable {
        let device: UUID
        let session: String
    }
    let deviceID: UUID
    let project: Project
    let conversation: Conversation
    let date: Date?
    var id: ID { ID(device: deviceID, session: conversation.id) }

    init(deviceID: UUID, project: Project, conversation: Conversation) {
        self.deviceID = deviceID
        self.project = project
        self.conversation = conversation
        date = (try? Date(conversation.updatedAt, strategy: .iso8601))
            ?? (try? Date(conversation.updatedAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}

private extension Connection {
    func conversations() async throws -> [ConversationLink] {
        let info = try await refreshHost()
        if info["conversationIndex"] == "1" {
            struct Index: Decodable {
                let projects: [Project]
                let sessions: [Conversation]
            }
            let index: Index = try await request("v1/conversations")
            let projects = Dictionary(index.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return index.sessions.compactMap { session in
                guard let projectID = session.projectId, let project = projects[projectID] else { return nil }
                return ConversationLink(deviceID: id, project: project, conversation: session)
            }
        }
        let projects: [Project] = try await request("v1/projects")
        var links: [ConversationLink] = []
        for project in projects {
            let sessions: [Conversation] = try await request("v1/projects/\(project.id)/sessions")
            links += sessions.map { ConversationLink(deviceID: id, project: project, conversation: $0) }
        }
        return links
    }
}

struct ConversationsView: View {
    let store: DeviceStore
    @State private var results: [UUID: [ConversationLink]] = [:]
    @State private var errors: [UUID: String] = [:]
    @State private var pending = Set<UUID>()
    @State private var generation = UUID()
    @State private var search = ""

    var body: some View {
        let devices = store.devices
        let names = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0.name) })
        let rows = devices.flatMap { results[$0.id] ?? [] }.filter { link in
            search.isEmpty || [link.conversation.title, link.project.name, names[link.deviceID] ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(search) }
        }.sorted { lhs, rhs in
            if lhs.date != rhs.date { return (lhs.date ?? .distantPast) > (rhs.date ?? .distantPast) }
            if lhs.deviceID == rhs.deviceID { return lhs.conversation.id < rhs.conversation.id }
            return lhs.deviceID.uuidString < rhs.deviceID.uuidString
        }

        List {
            ForEach(rows) { link in
                NavigationLink(value: link) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(link.conversation.title).font(.headline).lineLimit(2)
                        HStack {
                            Text([names[link.deviceID], link.project.name].compactMap { $0 }.joined(separator: " · "))
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let date = link.date { Text(date, format: .dateTime.month().day().hour().minute()) }
                        }.font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }.accessibilityIdentifier("conversation-row")
            }
            ForEach(devices) { device in
                if let error = errors[device.id] {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.name).font(.subheadline.bold())
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !pending.isEmpty { ProgressView("正在读取对话") }
            if !errors.isEmpty { Button("重新加载") { Task { await load() } } }
        }
        .overlay {
            if rows.isEmpty && pending.isEmpty && errors.isEmpty {
                if !search.isEmpty { ContentUnavailableView.search(text: search) }
                else if devices.isEmpty {
                    ContentUnavailableView("还没有设备", systemImage: "desktopcomputer", description: Text("先到「设备管理」添加电脑。"))
                } else {
                    ContentUnavailableView("还没有对话", systemImage: "bubble.left.and.bubble.right")
                }
            }
        }
        .navigationTitle("对话")
        .searchable(text: $search, prompt: "搜索对话、项目或设备")
        .task(id: devices.map(\.id)) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let devices = store.devices
        let current = UUID()
        generation = current
        pending = Set(devices.map(\.id))
        results = results.filter { pending.contains($0.key) }
        errors = [:]
        await withTaskGroup(of: Void.self) { group in
            for device in devices {
                group.addTask { @MainActor in
                    do {
                        let links = try await device.conversations()
                        guard !Task.isCancelled, generation == current else { return }
                        results[device.id] = links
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
