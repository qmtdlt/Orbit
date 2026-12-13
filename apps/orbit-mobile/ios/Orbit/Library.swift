import SwiftUI

enum ProjectAgent: String, CaseIterable {
    case codex = "Codex"
    case antigravity = "Antigravity"

    var icon: String { self == .codex ? "CodexMark" : "AntigravityMark" }
}

struct Project: Identifiable, Codable, Hashable {
    let id, name, path: String
    let count: Int

    var agent: ProjectAgent { id.hasPrefix("agy-") ? .antigravity : .codex }

    var folderName: String {
        let suffix = " · Antigravity"
        return agent == .antigravity && name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
    }
}
struct Conversation: Identifiable, Codable, Hashable { let id, title, updatedAt: String; let projectId: String? }

struct ProjectsView: View {
    let core: Connection
    let store: DeviceStore
    let agent: ProjectAgent
    let openConversation: (ConversationLink) -> Void
    let didArchive: (VisitID) -> Void
    @Environment(\.orbitDevicePane) private var pane
    @State private var expanded: Set<String>
    @State private var projectOrder: VisitOrder
    @State private var legacyRows: [Project]?
    @State private var legacySessions: [String: [Conversation]] = [:]
    @State private var sessionErrors: [String: String] = [:]
    @State private var refreshVersion = 0
    @State private var error: String?
    @State private var createError: String?
    @State private var projectToRemove: Project?
    @State private var removingProject = false
    @State private var removalError: String?
    @State private var choosingFolder = false
    @State private var addedProject: String?
    @State private var archiveTarget: Conversation?
    @State private var archivingID: String?
    @State private var archiveError: String?
    @State private var rename = ConversationRename()

    init(core: Connection, store: DeviceStore, agent: ProjectAgent,
         initialProjectID: String?, openConversation: @escaping (ConversationLink) -> Void,
         didArchive: @escaping (VisitID) -> Void) {
        self.core = core
        self.store = store
        self.agent = agent
        self.openConversation = openConversation
        self.didArchive = didArchive
        _expanded = State(initialValue: Set([initialProjectID].compactMap { $0 }))
        _projectOrder = State(initialValue: store.history.projects)
    }

    private var recentPath: String? {
        let projects = (legacyRows ?? core.cachedLibrary?.projects ?? []).filter { $0.agent == agent }
        let visits = store.history.projects
        for visit in visits.ids where visit.host == core.record.originKey {
            if let project = projects.first(where: { $0.id == visit.item }) { return project.path }
        }
        return core.cachedLibrary?.conversations.first(where: { $0.project.agent == agent })?.project.path
    }

    var body: some View {
        ScrollViewReader { scroll in
            projectList
                .sheet(isPresented: $choosingFolder, onDismiss: {
                    if let addedProject {
                        scroll.scrollTo(addedProject, anchor: .top)
                        self.addedProject = nil
                    }
                }) {
                    ProjectFolderPicker(core: core, agent: agent, recentPath: recentPath) { project in
                        legacyRows = nil
                        store.history.open(host: core.record.originKey, project: project.id)
                        projectOrder = store.history.projects
                        expanded.insert(project.id)
                        addedProject = project.id
                        Task { await load(force: true) }
                    }
                }
        }
    }

    private var projectList: some View {
        List {
            if let error { Button(error + " · 重试") { Task { await load(force: true) } } }
            if let rows = legacyRows ?? core.cachedLibrary?.projects {
                let projects = rows.filter { $0.agent == agent }
                let names = Dictionary(grouping: projects, by: \.folderName)
                if projects.isEmpty {
                    ContentUnavailableView("还没有项目", systemImage: "folder", description: Text("点右上角的加号，选择这台电脑上的文件夹。"))
                } else {
                    ForEach(projectOrder.ordered(projects) { VisitID(host: core.record.originKey, item: $0.id) }) { project in
                        projectHeader(project, showPath: (names[project.folderName]?.count ?? 0) > 1)
                            .id(project.id)
                            .task(id: legacyRows != nil && expanded.contains(project.id) ? refreshVersion : nil) {
                                if legacyRows != nil, expanded.contains(project.id), legacySessions[project.id] == nil {
                                    await loadSessions(in: project)
                                }
                            }
                        if expanded.contains(project.id) { conversationRows(in: project) }
                    }
                }
            } else if error == nil { ProgressView("正在读取项目") }
        }
        .listStyle(.plain)
        .scrollContentBackground(pane.isSidebar ? .hidden : .automatic)
        .background {
            if pane.isSidebar { OrbitDevicePane.background.ignoresSafeArea() }
        }
        .navigationTitle(core.name + " · " + agent.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(force: true) }
        .task(id: pane.visible) {
            if pane.visible { await load() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("添加项目", systemImage: "plus") { choosingFolder = true }
                    .disabled(removingProject)
            }
        }
        .alert("无法新建会话", isPresented: Binding(get: { createError != nil }, set: { if !$0 { createError = nil } })) {
            Button("好") { createError = nil }
        } message: { Text(createError ?? "") }
        .alert("从项目列表移除？", isPresented: Binding(get: { projectToRemove != nil }, set: { if !$0 { projectToRemove = nil } }), presenting: projectToRemove) { project in
            Button("移除", role: .destructive) { Task { await remove(project) } }
            Button("取消", role: .cancel) {}
        } message: { project in
            Text("\(project.folderName)\n\(project.path)\n\n电脑上的文件和历史对话都会保留。重新添加此文件夹即可恢复。")
        }
        .alert("无法移除项目", isPresented: Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {
            Button("好") { removalError = nil }
        } message: { Text(removalError ?? "") }
        .alert("归档对话？", isPresented: Binding(get: { archiveTarget != nil }, set: { if !$0 { archiveTarget = nil } }), presenting: archiveTarget) { session in
            Button("归档") { Task { await archive(session) } }
            Button("取消", role: .cancel) {}
        } message: { session in
            let id = VisitID(host: core.record.originKey, item: session.id)
            let title = store.history.conversationTitle(for: id, fallback: session.title)
            Text("「\(title)」将移至电脑上 Codex 的已归档对话，历史消息会保留。")
        }
        .alert("无法归档对话", isPresented: Binding(get: { archiveError != nil }, set: { if !$0 { archiveError = nil } })) {
            Button("好") { archiveError = nil }
        } message: { Text(archiveError ?? "") }
        .modifier(ConversationRenameAlert(rename: $rename))
    }

    private func projectHeader(_ project: Project, showPath: Bool) -> some View {
        let isExpanded = expanded.contains(project.id)
        return HStack(spacing: 4) {
            Button {
                if isExpanded {
                    expanded.remove(project.id)
                } else {
                    expanded.insert(project.id)
                    store.history.open(host: core.record.originKey, project: project.id)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isExpanded ? "folder.fill" : "folder").frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.folderName).fontWeight(.semibold).lineLimit(2)
                        if showPath { Text(project.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .hoverEffect(.highlight)
            .accessibilityValue(isExpanded ? "已展开" : "已收起")
            .accessibilityHint("\(project.path)，\(project.count) 个对话")
            .accessibilityIdentifier("project-row")
            .contextMenu {
                Button("从项目列表移除", systemImage: "folder.badge.minus", role: .destructive) {
                    projectToRemove = project
                }
                .disabled(removingProject)
            }
            if core.hostInfo["createSession"] == "1" {
                Button { create(in: project) } label: {
                    Image(systemName: "square.and.pencil").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .hoverEffect(.highlight)
                .accessibilityLabel("新增会话")
                .accessibilityHint(project.folderName)
            }
        }
        .imageScale(.small)
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .listRowBackground(pane.isSidebar ? OrbitDevicePane.background : nil)
        .listRowInsets(EdgeInsets(top: 4, leading: 24, bottom: 4, trailing: 16))
    }

    private func load(force: Bool = false) async {
        if force && (error != nil || core.refreshInFlight) { core.reconnect() }
        let generation = core.refreshGeneration
        await core.restoreLibrary()
        do {
            let info = try await core.refreshHost(force: force)
            if info["conversationIndex"] == "1" {
                _ = try await core.library(force: force, info: info)
                legacyRows = nil
            } else {
                legacyRows = try await core.request("v1/projects")
                if force {
                    legacySessions.removeAll()
                    sessionErrors.removeAll()
                    refreshVersion += 1
                }
            }
            error = nil
        } catch {
            guard !Task.isCancelled, generation == core.refreshGeneration else { return }
            self.error = (error as? URLError).map(OrbitHTTP.connectionMessage) ?? error.localizedDescription
        }
    }

    private func remove(_ project: Project) async {
        guard !removingProject else { return }
        removingProject = true
        defer { removingProject = false }
        do {
            let info = try await core.refreshHost()
            guard info["removeProject"] == "1" else {
                throw OrbitFailure(message: "请先更新这台电脑上的 Orbit Core，再下拉刷新。")
            }
            try await core.removeProject(project)
            expanded.remove(project.id)
            legacyRows?.removeAll { $0.id == project.id }
            legacySessions[project.id] = nil
            sessionErrors[project.id] = nil
        } catch { removalError = error.localizedDescription }
    }

    private func create(in project: Project) {
        guard core.hostInfo["mode"] == "prompt" else {
            createError = "当前只读。请在管理端的「设备与授权」检查提问权限，再下拉刷新。"
            return
        }
        let id = UUID().uuidString
        let draft = Conversation(id: id, title: "新会话", updatedAt: "", projectId: project.id)
        var link = ConversationLink(core: core, project: project, conversation: draft)
        link.creationFields = core.newSessionFields(id: id, agent: project.agent)
        openConversation(link)
    }

    private func conversationRows(in project: Project) -> some View {
        let error = sessionErrors[project.id]
        let cachedRows = core.cachedLibrary.map { $0.sessionsByProject[project.id] ?? [] }
        return Group {
            if let error { Button(error + " · 重试") { Task { await loadSessions(in: project) } } }
            if let rows = (legacyRows == nil ? nil : legacySessions[project.id]) ?? cachedRows {
                if rows.isEmpty {
                    Text("暂无对话").font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(store.history.conversations.ordered(rows) { VisitID(host: core.record.originKey, item: $0.id) }) { session in
                    conversationRow(session, in: project)
                }
            } else if error == nil { ProgressView("正在读取对话") }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 60, bottom: 4, trailing: 16))
    }

    private func conversationRow(_ session: Conversation, in project: Project) -> some View {
        let id = VisitID(host: core.record.originKey, item: session.id)
        let title = store.history.conversationTitle(for: id, fallback: session.title)
        let selected = pane.selection == id
        let showsArchive = project.agent == .codex
        return HStack(spacing: 0) {
            Button { openConversation(ConversationLink(core: core, project: project, conversation: session)) } label: {
                HStack(spacing: 10) {
                    Text(title).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ConversationActivityIndicator(core: core, sessionID: session.id, columnWidth: ConversationRowIcon.columnWidth)
                }
                .frame(minHeight: 44)
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .hoverEffect(.highlight)
            .disabled(archivingID == session.id)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("session-row")
            .contextMenu {
                Button("重命名", systemImage: "pencil") {
                    rename = ConversationRename(id: id, draft: title)
                }
                .disabled(archivingID == session.id)
            }
            ConversationPinButton(id: id, title: title, compact: true)
                .disabled(archivingID == session.id)
            if showsArchive {
                if archivingID == session.id {
                    ConversationRowIcon.spinner
                        .frame(width: ConversationRowIcon.columnWidth, height: 44)
                        .accessibilityLabel("正在归档")
                } else {
                    Button { archiveTarget = session } label: {
                        ConversationRowIcon.symbol("archivebox")
                            .foregroundStyle(.secondary)
                            .frame(width: ConversationRowIcon.columnWidth, height: 44)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .hoverEffect(.highlight)
                    .disabled(archivingID != nil || core.activity[session.id] == .running)
                    .accessibilityLabel("归档对话，\(title)")
                    .accessibilityIdentifier("archive-session")
                }
            }
        }
        // Keep the last icon aligned with the project's 44 pt compose button.
        .padding(.trailing, (44 - ConversationRowIcon.columnWidth) / 2)
        .buttonStyle(.plain)
        .listRowBackground(pane.isSidebar ? OrbitDevicePane.background : nil)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.08))
                    .padding(.leading, -48)
                    .padding(.trailing, -4)
            }
        }
    }

    private func archive(_ session: Conversation) async {
        guard archivingID == nil else { return }
        archivingID = session.id
        defer { archivingID = nil }
        do {
            try await core.archiveConversation(session)
            if let projectID = session.projectId {
                legacySessions[projectID]?.removeAll { $0.id == session.id }
            }
            let id = VisitID(host: core.record.originKey, item: session.id)
            store.history.setPinned(false, for: id)
            didArchive(id)
        } catch {
            archiveError = (error as? URLError).map(OrbitHTTP.connectionMessage) ?? error.localizedDescription
        }
    }

    private func loadSessions(in project: Project) async {
        do {
            let rows: [Conversation] = try await core.request("v1/projects/\(project.id)/sessions")
            try Task.checkCancellation()
            legacySessions[project.id] = rows
            sessionErrors[project.id] = nil
        } catch { if !Task.isCancelled { sessionErrors[project.id] = error.localizedDescription } }
    }
}

struct ConversationRename {
    var id: VisitID?
    var draft = ""
}

struct ConversationRenameAlert: ViewModifier {
    @Environment(RecentHistory.self) private var history
    @Binding var rename: ConversationRename

    func body(content: Content) -> some View {
        content.alert("重命名对话", isPresented: Binding(
            get: { rename.id != nil }, set: { if !$0 { rename.id = nil } }
        ), presenting: rename.id) { id in
            TextField("对话名称", text: $rename.draft)
            Button("取消", role: .cancel) {}
            Button("保存") { history.renameConversation(id, to: rename.draft) }
        } message: { _ in
            Text("名称仅保存在本机。清空后恢复原标题。")
        }
    }
}

private enum ConversationRowIcon {
    static let columnWidth: CGFloat = 24
    static let size: CGFloat = 14

    static func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit()
            .frame(width: size, height: size)
    }

    static var spinner: some View {
        ProgressView().controlSize(.small)
            .frame(width: size, height: size)
    }
}

struct ConversationPinButton: View {
    @Environment(RecentHistory.self) private var history
    let id: VisitID
    let title: String
    var compact = false

    var body: some View {
        let pinned = history.conversations.isPinned(id)
        Button {
            history.setPinned(!pinned, for: id)
        } label: {
            let symbol = pinned ? "pin.fill" : "pin"
            Group {
                if compact {
                    ConversationRowIcon.symbol(symbol)
                } else {
                    Image(systemName: symbol)
                }
            }
            .rotationEffect(.degrees(45))
            .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
            .frame(width: compact ? ConversationRowIcon.columnWidth : 44, height: 44)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(pinned ? "取消置顶，\(title)" : "置顶对话，\(title)")
        .accessibilityIdentifier("pin-session")
    }
}

struct ConversationActivityIndicator: View {
    let core: Connection
    let sessionID: String
    var columnWidth: CGFloat = 36
    @Environment(\.scenePhase) private var phase
    @Environment(\.orbitDevicePane) private var pane
    @State private var disconnected = false

    var body: some View {
        let status = core.activity[sessionID]
        if status == .unread {
            Circle().fill(.blue).frame(width: 8, height: 8)
                .frame(width: columnWidth).accessibilityLabel("已完成，未读")
        } else if status == .running && phase == .active && pane.visible && core.activity.viewing != sessionID {
            ZStack {
                if !disconnected {
                    ConversationRowIcon.spinner
                        .frame(width: columnWidth).accessibilityLabel("正在执行")
                }
            }
            .task(id: sessionID) { await watchActivity() }
        }
    }

    private func watchActivity() async {
        while !Task.isCancelled, core.isPaired, core.activity[sessionID] == .running {
            do {
                try await core.activity.refresh(sessionID, core: core)
                disconnected = false
            } catch {
                guard !Task.isCancelled else { return }
                disconnected = true
            }
            try? await Task.sleep(for: .seconds(disconnected ? 6 : 2))
        }
    }
}
