import SwiftUI
import UniformTypeIdentifiers

private enum HostPlatform: String {
    case windows = "Windows"
    case mac = "macOS"
    case linux = "Linux"
    case unknown = "电脑"

    init(_ os: String?) {
        switch os {
        case "windows": self = .windows
        case "darwin", "macos": self = .mac
        case "linux": self = .linux
        default: self = .unknown
        }
    }

    @ViewBuilder
    func icon(size: CGFloat, secondary: Bool = false) -> some View {
        switch self {
        case .windows:
            Image(systemName: "square.grid.2x2.fill").foregroundStyle(secondary ? Color.secondary : .cyan)
        case .mac:
            Image(systemName: "apple.logo").foregroundStyle(secondary ? Color.secondary : .blue)
        case .linux:
            Image("LinuxMark").renderingMode(.original).resizable()
                .frame(width: size, height: size)
                .saturation(secondary ? 0 : 1)
                .opacity(secondary ? 0.68 : 1)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - size * 0.12 }
        case .unknown:
            Image(systemName: "desktopcomputer").foregroundStyle(secondary ? Color.secondary : .mint)
        }
    }
}

struct DevicesView: View {
    static var pageBackground: some View {
        Color(uiColor: .systemBackground).overlay(.primary.opacity(0.015))
    }

    let store: DeviceStore
    let add: () -> Void
    let openDevice: (UUID, ProjectAgent) -> Void
    let openProject: (UUID, Project) -> Void
    let openConversation: (ConversationLink) -> Void
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 112
    @ScaledMetric(relativeTo: .subheadline) private var platformIconSize: CGFloat = 17
    @State private var terminal: Connection?
    @State private var renaming: Connection?
    @State private var nameDraft = ""
    @State private var removing: Connection?
    @State private var libraries = LibraryResults()
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @Environment(\.orbitDevicePane) private var pane

    private var isVisible: Bool { phase == .active && pane.visible }
    private var usesDeviceRows: Bool { pane.isSidebar || UIDevice.current.userInterfaceIdiom == .phone }
    private var compactRow: Bool { usesDeviceRows && !typeSize.isAccessibilitySize }

    var body: some View {
        ScrollView {
            if let notice = store.notice {
                Text(notice).font(.callout).foregroundStyle(.secondary).padding(.horizontal)
            }
            if !store.loaded {
                Button("重新读取设备") { store.restore() }.padding()
            } else if store.devices.isEmpty {
                ContentUnavailableView {
                    Label("还没有设备", systemImage: "desktopcomputer")
                } description: {
                    Text("添加电脑后，在这里查看它的项目和对话。")
                } actions: {
                    Button("添加第一台设备", action: add).buttonStyle(OrbitProminentButtonStyle())
                }
                .padding(.top, 64)
            } else {
                deviceGrid
                    .padding(.horizontal, pane.isSidebar ? 14 : 20).padding(.vertical, 8)
                recentSections
            }
        }
        .background {
            if pane.isSidebar { OrbitDevicePane.background } else { Self.pageBackground }
        }
        .task(id: isVisible ? Set(store.devices.map(\.id)) : nil) {
            if isVisible { await libraries.load(store.devices) }
        }
        .refreshable {
            await store.workspace.sync(store)
            await libraries.load(store.devices, force: true)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !pane.isSidebar {
                if #available(iOS 26.0, *) {
                    homeTitle.sharedBackgroundVisibility(.hidden)
                } else {
                    homeTitle
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ClipboardView(clipboard: store.workspace.clipboard)
                } label: {
                    Label("共享剪贴板", systemImage: "doc.on.clipboard")
                }
                .disabled(!store.loaded)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: add) { Label("添加设备", systemImage: "plus") }
                    .disabled(!store.loaded).accessibilityIdentifier("add-device")
            }
        }
        .fullScreenCover(item: $terminal) { core in
            SSHTerminalScreen(core: core)
        }
        .alert("重命名设备", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { device in
            TextField("设备名称", text: $nameDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                do { try store.workspace.rename(device, to: nameDraft, store: store) }
                catch { store.notice = error.localizedDescription }
            }
        } message: { device in
            if store.workspace.computer(for: device) != nil {
                Text("名称会同步到工作空间的其他设备。清空后恢复电脑原名。")
            } else {
                Text("清空名称可恢复电脑原名。")
            }
        }
        .confirmationDialog("断开后需要重新配对", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { device in
            Button("断开连接", role: .destructive) { store.remove(device) }
        } message: { device in Text(device.name) }
    }

    private var homeTitle: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 8) {
                Image("OrbitMark")
                    .renderingMode(.original).resizable()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text("Orbit")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .label))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder private var deviceGrid: some View {
        let count = (usesDeviceRows || typeSize.isAccessibilitySize) ? 1 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: count)
        let spacing: CGFloat = usesDeviceRows ? 10 : 14
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach(store.devices) { core in
                    deviceCard(core)
                }
                .reorderable()
            }
            .reorderContainer(for: Connection.self, isEnabled: store.devices.count > 1) { change in
                switch change.destination.position {
                case .before(let id): moveDevices(change.sources, to: .before(id))
                case .end: moveDevices(change.sources, to: .end)
                }
            }
        } else {
            legacyDeviceGrid(columns: columns, spacing: spacing)
        }
        #else
        legacyDeviceGrid(columns: columns, spacing: spacing)
        #endif
    }

    // Keep drop targets stationary while the preview moves across the grid.
    private func legacyDeviceGrid(columns: [GridItem], spacing: CGFloat) -> some View {
        LazyVGrid(columns: columns, spacing: 0) {
            ForEach(store.devices) { core in
                if store.devices.count > 1 {
                    deviceCard(core)
                        .draggable(DeviceCardDrag(deviceID: core.id))
                        .modifier(DeviceCardDropTarget(shape: cardShape, spacing: spacing, isVisible: isVisible) { source in
                            moveDevices([source], to: .slot(core.id))
                        })
                } else {
                    deviceCard(core).padding(.vertical, spacing / 2)
                }
            }
        }
        .padding(.vertical, -spacing / 2)
    }

    @discardableResult
    private func moveDevices(_ sources: [UUID], to destination: DeviceCardDestination) -> Bool {
        guard isVisible else { return false }
        let current = store.devices.map(\.id)
        let next = destination.moving(sources, in: current)
        guard next != current else { return false }
        do {
            try store.workspace.reorder(next, store: store)
            return true
        } catch {
            store.notice = error.localizedDescription
            return false
        }
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: compactRow ? 16 : 22, style: .continuous)
    }

    private func deviceCard(_ core: Connection) -> some View {
        let shape = cardShape
        return Group {
            if compactRow {
                HStack(alignment: .center, spacing: 10) {
                    deviceIdentity(core, nameLines: 1)
                    Spacer(minLength: 4)
                    deviceActions(core)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    deviceIdentity(core, nameLines: 2)
                    Spacer(minLength: 0)
                    deviceActions(core)
                }
            }
        }
        .padding(.horizontal, compactRow ? 14 : (pane.isSidebar ? 12 : 14))
        .padding(.vertical, compactRow ? 10 : (pane.isSidebar ? 12 : 14))
        .frame(maxWidth: .infinity, minHeight: compactRow ? 68 : cardHeight, alignment: .leading)
        .background {
            shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.045), radius: 6, y: 2)
        }
        .overlay { shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.75) }
        .contentShape(shape)
        .contentShape([.contextMenuPreview, .dragPreview], shape)
        .contextMenu {
            Button("重命名", systemImage: "pencil") {
                nameDraft = core.name
                renaming = core
            }
            Button("断开这台电脑", systemImage: "link.badge.minus", role: .destructive) { removing = core }
        }
    }

    private func deviceIdentity(_ core: Connection, nameLines: Int) -> some View {
        let platform = HostPlatform(core.record.os)
        let iconWidth: CGFloat? = compactRow && !pane.isSidebar ? platformIconSize + 2 : nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                platform.icon(size: platformIconSize)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
                Text(core.name).font(.headline).lineLimit(nameLines)
                    .accessibilityLabel("\(core.name)，\(platform.rawValue)")
                    .accessibilityIdentifier("device-name")
            }
            let pending = store.workspace.computer(for: core).map { store.workspace.namePending($0) } ?? false
            let route = pending ? "名称待同步" : (core.routeLabel ?? "未连接")
            Text(route).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .padding(.leading, iconWidth.map { $0 + 6 } ?? 0)
                .accessibilityLabel("当前连接，\(route)")
                .accessibilityIdentifier("device-route")
        }
    }

    private func deviceActions(_ core: Connection) -> some View {
        let compact = compactRow
        let sidebar = compact && pane.isSidebar
        let buttonSize: CGFloat = sidebar ? 40 : 44
        return HStack(spacing: compact ? (sidebar ? 2 : 6) : 0) {
            if let agents = core.agents, !agents.isEmpty {
                ForEach(agents, id: \.self) { agent in
                    Button { openDevice(core.id, agent) } label: {
                        Image(agent.icon).renderingMode(.original).resizable().scaledToFit()
                            .frame(maxWidth: compact ? 32 : 40, maxHeight: compact ? 32 : 40)
                            .frame(minWidth: sidebar ? 38 : (compact ? 44 : 32), maxWidth: buttonSize, minHeight: buttonSize)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("\(core.name)，\(agent.rawValue)")
                    .accessibilityIdentifier("device-agent-\(agent.rawValue)")
                    if !compact && agent != agents.last { Spacer(minLength: 0).frame(maxWidth: 8) }
                }
            } else if libraries.errors[core.id] != nil {
                Button("重试") { Task { await libraries.load(core, force: true) } }
                    .frame(minHeight: buttonSize)
            } else {
                ProgressView().accessibilityLabel("正在读取可用应用")
                    .frame(height: buttonSize)
            }
            if !compact { Spacer(minLength: 0) }
            Button { terminal = core } label: {
                Image(systemName: "terminal.fill")
                    .font(.system(size: compact ? 19 : 23))
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("\(core.name)，SSH 终端")
            .accessibilityIdentifier("device-ssh")
        }
    }

    private var recentSections: some View {
        var projects: [RecentShortcut] = []
        var chats: [RecentShortcut] = []
        for device in store.devices {
            guard let index = device.cachedLibrary else { continue }
            let platform = HostPlatform(device.record.os)
            var lastActivity: [String: Date] = [:]
            for link in index.conversations {
                if let date = link.date {
                    lastActivity[link.project.id] = max(lastActivity[link.project.id] ?? .distantPast, date)
                }
                let title = store.history.conversationTitle(for: link.id, fallback: link.conversation.title)
                chats.append(RecentShortcut(id: link.id, agent: link.project.agent, title: title,
                                            detail: "\(device.name) · \(link.project.folderName)",
                                            platform: platform, updated: link.date, conversationCore: device,
                                            open: { openConversation(link) }))
            }
            projects += index.projects.map { project in
                RecentShortcut(id: VisitID(host: device.record.originKey, item: project.id), agent: project.agent, title: project.folderName,
                               detail: "\(device.name) · \(project.agent.rawValue)",
                               platform: platform, updated: lastActivity[project.id], open: { openProject(device.id, project) })
            }
        }
        return VStack(alignment: .leading, spacing: 20) {
            RecentSection(title: "最近对话", titleWeight: .medium, identifier: "recent-conversation",
                          rows: store.history.conversations.shortcuts(chats, limit: 5, updated: \.updated, by: \.id, agent: \.agent, title: \.title),
                          selection: pane.selection)
            RecentSection(title: "最近项目", titleWeight: .medium, identifier: "recent-project",
                          rows: store.history.projects.shortcuts(projects, limit: 3, updated: \.updated, by: \.id, agent: \.agent, title: \.title))
            if !libraries.pending.isEmpty {
                ProgressView("正在读取最近记录").font(.callout)
            } else if projects.isEmpty && chats.isEmpty && store.devices.contains(where: { $0.cachedLibrary != nil }) && libraries.errors.isEmpty {
                Text("电脑上还没有项目或对话。").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(store.devices) { device in
                if let issue = libraries.errors[device.id] {
                    Button { Task { await libraries.load(device, force: true) } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            Text("\(device.name) · \(issue.message)")
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            Text("重试")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.orange.opacity(0.28), lineWidth: 0.75) }
                    }
                    .buttonStyle(.plain)
                    .task(id: isVisible ? issue.id : nil) {
                        guard isVisible, let seconds = issue.retryDelay else { return }
                        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                        await libraries.load(device, force: true, retrying: issue)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, pane.isSidebar ? 14 : 20).padding(.vertical, 12)
    }
}

private struct RecentShortcut: Identifiable {
    let id: VisitID
    let agent: ProjectAgent
    let title, detail: String
    let platform: HostPlatform
    let updated: Date?
    var conversationCore: Connection? = nil
    let open: () -> Void
}

private struct RecentSection: View {
    @Environment(RecentHistory.self) private var history
    @State private var rename = ConversationRename()
    @ScaledMetric(relativeTo: .caption) private var platformIconSize: CGFloat = 13
    let title: String
    let titleWeight: Font.Weight
    let identifier: String
    let rows: [RecentShortcut]
    var selection: VisitID? = nil

    var body: some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        let selected = selection == row.id
                        let pinned = row.conversationCore != nil && history.conversations.isPinned(row.id)
                        HStack(spacing: 0) {
                            openButton(row, pinned: pinned)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .contextMenu {
                                    if row.conversationCore != nil {
                                        Button("重命名", systemImage: "pencil") {
                                            rename = ConversationRename(id: row.id, draft: row.title)
                                        }
                                        Button(pinned ? "取消置顶" : "置顶对话", systemImage: pinned ? "pin.slash" : "pin") {
                                            history.setPinned(!pinned, for: row.id)
                                        }
                                    }
                                }
                            if pinned {
                                ConversationPinButton(id: row.id, title: row.title)
                            }
                        }
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            }
                        }
                        .padding(.horizontal, -10)
                    }
                }
            }
            .modifier(ConversationRenameAlert(rename: $rename))
        }
    }

    private func openButton(_ row: RecentShortcut, pinned: Bool) -> some View {
        Button(action: row.open) {
            HStack(spacing: 12) {
                if row.conversationCore != nil {
                    Image(row.agent.icon).renderingMode(.original).resizable().scaledToFit()
                        .frame(width: 24, height: 24)
                        .accessibilityLabel(row.agent.rawValue)
                } else {
                    Image(systemName: "folder").frame(width: 24).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).fontWeight(titleWeight)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        row.platform.icon(size: platformIconSize, secondary: true)
                            .accessibilityLabel(row.platform.rawValue)
                        Text(row.detail)
                    }
                    .foregroundStyle(.secondary)
                    .font(.caption)
                }
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let core = row.conversationCore {
                    ConversationActivityIndicator(core: core, sessionID: row.id.item)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, pinned ? 0 : 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

enum DeviceCardDestination {
    case before(UUID), end, slot(UUID)

    // Resolve IDs at drop time so a workspace refresh cannot invalidate saved indices.
    func moving(_ sources: [UUID], in ids: [UUID]) -> [UUID] {
        let moving = Set(sources)
        let offsets = IndexSet(ids.indices.filter { moving.contains(ids[$0]) })
        guard !offsets.isEmpty, offsets.count == sources.count else { return ids }
        let destination: Int
        switch self {
        case .before(let id):
            guard let index = ids.firstIndex(of: id) else { return ids }
            destination = index
        case .end:
            destination = ids.endIndex
        case .slot(let id):
            guard offsets.count == 1, let from = offsets.first, let to = ids.firstIndex(of: id) else { return ids }
            destination = from < to ? to + 1 : to
        }
        var result = ids
        result.move(fromOffsets: offsets, toOffset: destination)
        return result
    }
}

private struct DeviceCardDrag: Codable, Transferable {
    let deviceID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(for: Self.self, contentType: .json).visibility(.ownProcess)
    }
}

private struct DeviceCardDropTarget: ViewModifier {
    let shape: RoundedRectangle
    let spacing: CGFloat
    let isVisible: Bool
    let move: (UUID) -> Bool
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted { shape.strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) }
            }
            .padding(.vertical, spacing / 2)
            .dropDestination(for: DeviceCardDrag.self) { items, _ in
                targeted = false
                guard items.count == 1, let item = items.first else { return false }
                return move(item.deviceID)
            } isTargeted: { targeted = $0 }
            .onChange(of: isVisible) { _, visible in
                if !visible { targeted = false }
            }
            .onDisappear { targeted = false }
    }
}
