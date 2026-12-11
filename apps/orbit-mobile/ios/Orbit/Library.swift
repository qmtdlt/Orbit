import SwiftUI

struct Project: Identifiable, Decodable, Hashable { let id, name, path: String; let count: Int }
struct Conversation: Identifiable, Decodable, Hashable { let id, title, updatedAt: String; let projectId: String? }

struct ProjectsView: View {
    let core: Connection
    let store: DeviceStore
    @State private var rows: [Project]?
    @State private var error: String?
    @State private var disconnect = false
    var body: some View {
        List {
            if let error { Button(error + " · 重试") { Task { await load() } } }
            if let rows {
                if rows.isEmpty {
                    ContentUnavailableView("还没有项目", systemImage: "folder", description: Text("在电脑用 Codex 开始一次对话后，下拉刷新。"))
                } else {
                    Section("项目") {
                        ForEach(rows) { p in
                            NavigationLink { SessionsView(core: core, project: p, host: core.name) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder").foregroundStyle(.indigo)
                                    VStack(alignment: .leading, spacing: 4) { Text(p.name).font(.headline); Text(p.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                                    Spacer()
                                    Text("\(p.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                }.padding(.vertical, 5)
                            }.accessibilityIdentifier("project-row")
                        }
                    }
                }
            } else if error == nil { ProgressView("正在读取项目") }
        }
        .navigationTitle(core.name).refreshable { await load() }.task { await load() }
        .toolbar { Menu { Button("断开这台电脑", role: .destructive) { disconnect = true } } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("连接设置") }
        .confirmationDialog("断开后需要重新配对", isPresented: $disconnect) { Button("断开连接", role: .destructive) { store.remove(core) } }
    }
    private func load() async {
        do {
            try await core.refreshHost()
            rows = try await core.request("v1/projects")
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct SessionsView: View {
    let core: Connection
    let project: Project
    let host: String
    @State private var supportsCreate = false
    @State private var mayCreate = false
    @State private var creating = false
    @State private var requestID = UUID().uuidString
    @State private var created: Conversation?
    @State private var rows: [Conversation]?
    @State private var error: String?
    @State private var search = ""
    var body: some View {
        List {
            if let error { Button(error + " · 重试") { Task { await load() } } }
            if let rows {
                ForEach(rows.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { s in
                    NavigationLink { ChatView(core: core, conversation: s, project: project, host: host) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(s.title).lineLimit(2)
                            if let date = try? Date(s.updatedAt, strategy: .iso8601) {
                                Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }.accessibilityIdentifier("session-row")
                }
            } else if error == nil { ProgressView("正在读取会话") }
        }
        .navigationDestination(item: $created) { s in ChatView(core: core, conversation: s, project: project, host: host) }
        .toolbar {
            if supportsCreate {
                Button { Task { await create() } } label: {
                    if creating { ProgressView() } else { Label("新增会话", systemImage: "square.and.pencil") }
                }.disabled(creating).accessibilityLabel("新增会话")
            }
        }
        .navigationTitle(project.name).searchable(text: $search, prompt: "搜索会话")
        .task { await load() }.refreshable { await load() }
    }
    private func load() async {
        do {
            let info = try await core.refreshHost()
            supportsCreate = info["createSession"] == "1"
            mayCreate = info["mode"] == "prompt"
            rows = try await core.request("v1/projects/\(project.id)/sessions"); error = nil }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func create() async {
        guard !creating else { return }
        guard mayCreate else {
            error = "请先在电脑管理页为这台设备开启「允许提问」，再下拉刷新。"
            return
        }
        creating = true
        defer { creating = false }
        do {
            let s: Conversation = try await core.request("v1/projects/\(project.id)/sessions", ["requestId": requestID])
            requestID = UUID().uuidString
            if rows?.contains(where: { $0.id == s.id }) == false { rows?.insert(s, at: 0) }
            error = nil
            created = s
        } catch { self.error = error.localizedDescription }
    }

}
