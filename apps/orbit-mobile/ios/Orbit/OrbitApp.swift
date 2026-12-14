import SwiftUI
import VisionKit
import AVFoundation

@main struct OrbitApp: App {
    @UIApplicationDelegateAdaptor(CompletionNotifications.self) private var notifications
    @State private var store = DeviceStore()
    @State private var quickPrompts = QuickPromptStore()
    var body: some Scene {
        WindowGroup {
            OrbitHome(store: store)
                .toggleStyle(OrbitSwitchStyle())
                .environment(store.history)
                .environment(quickPrompts)
                .environment(store.workspace.clipboard)
                .environmentObject(notifications)
        }
    }
}

private enum HomeTab: String, CaseIterable {
    case devices = "设备管理"
    case conversations = "对话"
    case settings = "设置"

    func icon(selected: Bool) -> some View {
        Canvas { context, _ in
            let ink = GraphicsContext.Shading.foreground
            let pen = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            // Keep translucent strokes from darkening where they overlap.
            context.blendMode = .copy
            func draw(_ path: Path) {
                if selected { context.fill(path, with: ink) }
                context.stroke(path, with: ink, style: pen)
            }
            func line(_ start: CGFloat, _ end: CGFloat, at y: CGFloat) {
                var path = Path()
                path.move(to: CGPoint(x: start, y: y))
                path.addLine(to: CGPoint(x: end, y: y))
                context.stroke(path, with: ink, style: pen)
            }

            switch self {
            case .devices:
                draw(Path(roundedRect: CGRect(x: 1.45, y: 3, width: 21.1, height: 14.4), cornerRadius: 3.8))
                line(8.1, 15.9, at: 21)
            case .conversations:
                var bubble = Path()
                bubble.move(to: .init(x: 2, y: 11))
                bubble.addCurve(to: .init(x: 12, y: 2.5), control1: .init(x: 2, y: 5.7), control2: .init(x: 5.6, y: 2.5))
                bubble.addCurve(to: .init(x: 22, y: 11), control1: .init(x: 18.4, y: 2.5), control2: .init(x: 22, y: 5.7))
                bubble.addCurve(to: .init(x: 12, y: 19.6), control1: .init(x: 22, y: 16.6), control2: .init(x: 18.2, y: 19.6))
                bubble.addCurve(to: .init(x: 9.1, y: 19.35), control1: .init(x: 10.8, y: 19.6), control2: .init(x: 10, y: 19.5))
                bubble.addCurve(to: .init(x: 4.7, y: 21.3), control1: .init(x: 7.75, y: 20.4), control2: .init(x: 6.4, y: 21))
                bubble.addQuadCurve(to: .init(x: 4.1, y: 20.55), control: .init(x: 3.8, y: 21.45))
                bubble.addQuadCurve(to: .init(x: 4.9, y: 17.4), control: .init(x: 4.8, y: 19))
                bubble.addCurve(to: .init(x: 2, y: 11), control1: .init(x: 2.95, y: 15.9), control2: .init(x: 2, y: 13.7))
                bubble.closeSubpath()
                draw(bubble)
                if selected { context.blendMode = .clear }
                line(8, 16, at: 9.25)
                line(8, 13, at: 13.05)
            case .settings:
                for center in [CGPoint(x: 15.8, y: 7), CGPoint(x: 8.2, y: 17)] {
                    line(2.5, center.x - 2.8, at: center.y)
                    line(center.x + 2.8, 21.5, at: center.y)
                    draw(Path(ellipseIn: CGRect(x: center.x - 2.8, y: center.y - 2.8, width: 5.6, height: 5.6)))
                }
            }
        }
        .frame(width: 24, height: 24)
    }
}

private struct DeviceDestination: Hashable {
    let deviceID: UUID
    let agent: ProjectAgent
    var projectID: String? = nil
}

struct OrbitDevicePane: Equatable {
    enum Layout { case tab, drawer, column }
    let layout: Layout
    let visible: Bool
    let selection: VisitID?
    var isSidebar: Bool { layout != .tab }
    var coversChat: Bool { layout == .drawer && visible }
    // The composer has 11pt margins on each side, messages have 21pt.
    var chatColumnWidth: CGFloat { isSidebar ? 782 : .infinity }
    static let background = Color(uiColor: .systemGroupedBackground)
}

private struct OrbitDevicePaneKey: EnvironmentKey {
    static let defaultValue = OrbitDevicePane(layout: .tab, visible: true, selection: nil)
}

extension EnvironmentValues {
    var orbitDevicePane: OrbitDevicePane {
        get { self[OrbitDevicePaneKey.self] }
        set { self[OrbitDevicePaneKey.self] = newValue }
    }
}

private struct OrbitHome: View {
    let store: DeviceStore
    @EnvironmentObject private var notifications: CompletionNotifications
    @State private var routeError: String?
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab = HomeTab.devices
    @State private var devicePath: [DeviceDestination] = []
    @State private var activeChat: (link: ConversationLink, chat: Chat)?
    private var activeConversation: ConversationLink? { activeChat?.link }
    @State private var pairing = false
    @State private var sidebarCollapsed = false
    @State private var settingsPresented = false
    @State private var showQuickPrompts = false
    @State private var showSidebarQuickPrompts = false
    @State private var openWorkspace = false
    @AppStorage("orbit.pushDetails") private var pushDetails = false
    @Namespace private var tabHighlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var usesSidebar: Bool { isPad && sizeClass == .regular }

    @ViewBuilder private var pageBackground: some View {
        if usesSidebar {
            Color(uiColor: .systemBackground)
        } else if tab == .devices && devicePath.isEmpty {
            DevicesView.pageBackground
        } else {
            Color(uiColor: tab == .settings ? .systemGroupedBackground : .systemBackground)
        }
    }

    var body: some View {
        GeometryReader { viewport in
            // The keyboard covers the bar. Reserve only the larger inset so
            // showing or hiding the bar cannot resize the transcript a second time.
            GeometryReader { container in
                let keyboard = max(0, container.size.height - viewport.size.height)
                let size = container.size
                // Compare with the full window, not the area above the keyboard.
                let docked = usesSidebar && size.width >= 960
                let barHeight: CGFloat = usesSidebar ? 0 : 44
                VStack(spacing: 0) {
                    workspace(docked: docked, width: size.width)
                        .frame(height: max(0, size.height - max(barHeight, keyboard)))
                    Spacer(minLength: 0)
                    if !usesSidebar {
                        bottomNavigation
                            .frame(height: barHeight)
                            .opacity(keyboard > 1 ? 0 : 1)
                            .allowsHitTesting(keyboard <= 1)
                            .accessibilityHidden(keyboard > 1)
                    }
                }
                .frame(width: viewport.size.width, height: size.height)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background(pageBackground.ignoresSafeArea())
        .tint(.primary)
        .onChange(of: phase == .background, initial: true) { _, background in
            store.workspace.clipboard.setForeground(!background)
        }
        .onChange(of: phase) { _, state in
            if state == .background { store.setBackgrounded(true) }
            if state == .active { store.setBackgrounded(false) }
        }
        .task(id: phase) { if phase == .active { store.restore(); await notifications.refresh() } }
        .task(id: "\(phase == .active)-\(notifications.denied)-\(notifications.token ?? "")-\(pushDetails)-\(store.devices.map(\.id))") {
            if phase == .active { await notifications.sync(store.devices, showDetails: pushDetails) }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            store.restore()
            while !Task.isCancelled {
                await store.workspace.sync(store)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onOpenURL { url in
            let link = url.absoluteString
            guard link.hasPrefix(SpaceInvite.prefix) || link.hasPrefix(JoinLink.request) || link.hasPrefix(JoinLink.response) else { return }
            store.restore()
            store.workspace.routedLink = link
            if !store.workspace.visible {
                if settingsPresented || pairing { store.workspace.presentInSheet = true }
                else { openWorkspace = true }
            }
        }
        .sheet(isPresented: $openWorkspace) {
            NavigationStack {
                WorkspaceView(store: store)
                    .toolbar { Button("完成") { openWorkspace = false } }
            }
        }
        .task(id: notifications.destination) {
            guard let route = notifications.destination else { return }
            store.restore()
            guard let core = store.devices.first(where: {
                $0.record.credentials.origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == route.origin
            }) else { routeError = "这台电脑尚未配对"; return }
            do {
                await core.restoreLibrary()
                if let cached = core.cachedLibrary?.conversations.first(where: { $0.conversation.id == route.session }) {
                    try Task.checkCancellation()
                    openConversation(cached)
                    return
                }
                guard let link = try await core.library(force: true).conversations.first(where: { $0.conversation.id == route.session }) else {
                    routeError = "电脑上找不到这条对话"; return
                }
                try Task.checkCancellation()
                openConversation(link)
            } catch { if !Task.isCancelled { routeError = error.localizedDescription } }
        }
        .alert("无法打开对话", isPresented: Binding(get: { routeError != nil }, set: { if !$0 { routeError = nil } })) {
            Button("好") { routeError = nil }
        } message: { Text(routeError ?? "") }
        .onChange(of: store.devices.map(\.id)) { _, ids in
            if let route = devicePath.first, !ids.contains(route.deviceID) { devicePath = [] }
            if let link = activeConversation, !ids.contains(link.deviceID) { clearConversation() }
        }
        .sheet(isPresented: $pairing) {
            NavigationStack { PairView(store: store) }
                .modifier(WorkspaceURLPresentation(store: store))
        }
        .sheet(isPresented: $settingsPresented) {
            NavigationStack {
                SettingsView(store: store, pushDetails: $pushDetails, showQuickPrompts: $showSidebarQuickPrompts)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { settingsPresented = false }
                        }
                    }
            }
            .modifier(WorkspaceURLPresentation(store: store))
            .presentationDragIndicator(.visible)
            .modifier(QuickPromptApproval(devices: store, enabled: !showSidebarQuickPrompts))
        }
        .modifier(QuickPromptApproval(devices: store, enabled: !settingsPresented && !showQuickPrompts && !pairing && !openWorkspace))
        .onChange(of: usesSidebar) { _, regular in
            if regular && tab == .settings {
                tab = activeConversation == nil ? .devices : .conversations
                settingsPresented = true
            }
        }
    }

    private func workspace(docked: Bool, width: CGFloat) -> some View {
        let paneWidth = usesSidebar ? min(380, max(350, width * 0.30)) : width
        let visible = docked ? !sidebarCollapsed : tab == .devices
        let pane = OrbitDevicePane(layout: docked ? .column : (usesSidebar ? .drawer : .tab),
                                   visible: visible, selection: usesSidebar ? activeConversation?.id : nil)
        let reading = phase == .active && (docked || tab == .conversations) && !settingsPresented
        return ZStack(alignment: .leading) {
            tabPages(docked: docked)
                .padding(.leading, docked && visible ? paneWidth : 0)
                .allowsHitTesting(!pane.coversChat)
                .accessibilityHidden(pane.coversChat)

            if pane.coversChat {
                Color.black.opacity(0.22).ignoresSafeArea()
                    .onTapGesture { tab = .conversations }
                    .accessibilityLabel("收起侧边栏")
                    .accessibilityAddTraits(.isButton)
            }

            if isPad {
                // Keep the same navigation stack and its presented terminal when
                // resizing between a sidebar, a drawer and the compact device tab.
                devicePane(docked: docked)
                    .frame(width: paneWidth)
                    .shadow(color: pane.coversChat ? .black.opacity(0.16) : .clear, radius: 18, x: 4)
                    .offset(x: visible ? 0 : -paneWidth)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
        }
        .background {
            if usesSidebar {
                Button("设置") { settingsPresented = true }
                    .keyboardShortcut(",", modifiers: .command)
                    .hidden()
            }
        }
        .environment(\.orbitDevicePane, isPad ? pane : OrbitDevicePaneKey.defaultValue)
        .animation(usesSidebar && !reduceMotion ? .easeInOut(duration: 0.22) : nil, value: visible)
        .onChange(of: reading ? activeConversation?.id : nil, initial: true) { _, id in
            for core in store.devices {
                core.activity.viewing = id?.host == core.record.originKey ? id?.item : nil
            }
        }
    }

    private func devicePane(docked: Bool) -> some View {
        VStack(spacing: 0) {
            deviceStack
            if usesSidebar {
                Divider()
                HStack(spacing: 8) {
                    if !devicePath.isEmpty {
                        Button { devicePath.removeAll() } label: {
                            HStack(spacing: 6) {
                                HomeTab.devices.icon(selected: false)
                                Text(HomeTab.devices.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .hoverEffect(.highlight)
                        .accessibilityLabel(HomeTab.devices.rawValue)
                    }
                    Button { settingsPresented = true } label: {
                        HStack(spacing: 8) {
                            HomeTab.settings.icon(selected: false)
                            Text(HomeTab.settings.rawValue)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .hoverEffect(.highlight)
                    .accessibilityLabel(HomeTab.settings.rawValue)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .buttonStyle(.plain)
                .accessibilityAction(.escape) {
                    if docked { sidebarCollapsed = true } else { tab = .conversations }
                }
            }
        }
        .background {
            if usesSidebar { OrbitDevicePane.background.ignoresSafeArea() }
        }
        .overlay(alignment: .trailing) {
            if usesSidebar {
                Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5).ignoresSafeArea()
            }
        }
    }

    private var deviceStack: some View {
        NavigationStack(path: $devicePath) {
            DevicesView(store: store, add: { pairing = true },
                        openDevice: { devicePath.append(DeviceDestination(deviceID: $0, agent: $1)) },
                        openProject: { deviceID, project in
                            if let core = store.devices.first(where: { $0.id == deviceID }) {
                                store.history.open(host: core.record.originKey, project: project.id)
                            }
                            devicePath.append(DeviceDestination(deviceID: deviceID, agent: project.agent, projectID: project.id))
                        }, openConversation: openConversation)
                .navigationDestination(for: DeviceDestination.self) { route in
                    if let core = store.devices.first(where: { $0.id == route.deviceID }) {
                        ProjectsView(core: core, store: store, agent: route.agent,
                                     initialProjectID: route.projectID, openConversation: openConversation) { archived in
                            if activeConversation?.id == archived { clearConversation() }
                        }
                    }
                }
        }
    }

    private func tabPages(docked: Bool) -> some View {
        // Keep the chat in the same tab across size-class changes. Its state owns
        // the unsent draft, attachment imports and the live session.
        TabView(selection: usesSidebar ? .constant(.conversations) : $tab) {
            Group {
                if isPad { Color.clear } else { deviceStack }
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .toolbar(.hidden, for: .tabBar)
            .tag(HomeTab.devices)

            NavigationStack {
                Group {
                    if let current = activeChat {
                        let link = current.link
                        let core = current.chat.core
                        ChatView(chat: current.chat, conversation: link.conversation, project: link.project, host: core.name,
                                 creationFields: link.creationFields) { row, connected in
                            guard activeChat?.chat === current.chat else { connected.close(); return }
                            var resolved = ConversationLink(core: core, project: link.project, conversation: row)
                            resolved.routeID = link.navigationID
                            activeChat = (resolved, connected)
                            Task { await core.rememberCreated(row, project: link.project) }
                        }
                        .id(link.navigationID)
                    } else if usesSidebar {
                        emptyConversationPlaceholder(docked: docked)
                            .navigationBarTitleDisplayMode(.inline)
                    } else {
                        compactEmptyConversationPlaceholder
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if usesSidebar {
                            Button("切换侧边栏", systemImage: "sidebar.left") {
                                if docked { sidebarCollapsed.toggle() } else { tab = .devices }
                            }
                            .keyboardShortcut("\\", modifiers: .command)
                            .hoverEffect(.highlight)
                        }
                        if activeConversation != nil {
                            Button("关闭对话", systemImage: "xmark") {
                                devicePath.removeAll()
                                clearConversation()
                                tab = .devices
                            }
                            .keyboardShortcut("w", modifiers: .command)
                            .hoverEffect(.highlight)
                        }
                    }
                }
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .toolbar(.hidden, for: .tabBar)
            .tag(HomeTab.conversations)

            NavigationStack {
                SettingsView(store: store, pushDetails: $pushDetails, showQuickPrompts: $showQuickPrompts)
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .toolbar(.hidden, for: .tabBar)
            .tag(HomeTab.settings)
        }
        .environment(\.horizontalSizeClass, .compact)
    }

    private var bottomNavigation: some View {
        HStack(spacing: 20) {
            ForEach(HomeTab.allCases, id: \.self) { item in
                let selected = tab == item
                Button {
                    if selected && item == .devices {
                        devicePath.removeAll()
                    } else {
                        tab = item
                    }
                } label: {
                    item.icon(selected: selected)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .frame(width: 66, height: 40)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(Color.secondary.opacity(0.14))
                                    .matchedGeometryEffect(id: "selection", in: tabHighlight)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tab)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { Divider() }
    }

    private var compactEmptyConversationPlaceholder: some View {
        VStack(spacing: 14) {
            Image("OrbitMark")
                .resizable()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(0.88)
                .accessibilityHidden(true)
            Text(store.devices.isEmpty ? "欢迎使用 Orbit" : "尚未打开对话")
                .font(.title3.weight(.semibold))
            Text(store.devices.isEmpty ? "添加电脑后即可开始对话。" : "在「设备管理」中选择项目或最近对话。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
            Button(store.devices.isEmpty ? "添加设备" : "前往设备管理") {
                if store.devices.isEmpty { pairing = true } else { tab = .devices }
            }
            .buttonStyle(OrbitProminentButtonStyle())
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyConversationPlaceholder(docked: Bool) -> some View {
        let sidebarVisible = docked ? !sidebarCollapsed : tab == .devices
        return VStack(spacing: 14) {
            Image("OrbitMark")
                .resizable()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(0.88)
                .accessibilityHidden(true)
            Text(store.devices.isEmpty ? "欢迎使用 Orbit" : "选择一条对话")
                .font(.title3.weight(.semibold))
            Text(store.devices.isEmpty
                 ? "添加一台电脑后，可以在这里浏览项目并继续对话。"
                 : (sidebarVisible
                    ? "在左侧选择最近对话，或进入电脑项目新建会话。"
                    : "打开侧边栏选择最近对话，或进入电脑项目新建会话。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if store.devices.isEmpty {
                Button("添加设备") { pairing = true }
                    .buttonStyle(OrbitProminentButtonStyle())
                    .padding(.top, 4)
            } else if !sidebarVisible {
                Button("打开侧边栏") {
                    if docked { sidebarCollapsed = false } else { tab = .devices }
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clearConversation() {
        activeChat?.chat.close()
        activeChat = nil
        if usesSidebar {
            sidebarCollapsed = false
            tab = .devices
        }
    }

    private func openConversation(_ link: ConversationLink) {
        if activeConversation?.id != link.id {
            guard let core = store.devices.first(where: { $0.id == link.deviceID }) else { return }
            activeChat?.chat.close()
            activeChat = (link, Chat(core: core, id: link.conversation.id))
        }
        settingsPresented = false
        tab = .conversations
    }
}

private struct SettingsView: View {
    let store: DeviceStore
    @Binding var pushDetails: Bool
    @Binding var showQuickPrompts: Bool
    @AppStorage(ChatSendMode.preferenceKey) private var sendMode = ChatSendMode.immediate
    @AppStorage("orbit.autoRead") private var autoRead = false
    @EnvironmentObject private var notifications: CompletionNotifications
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .subheadline) private var sectionIconWidth: CGFloat = 20

    private var opensSystemSettings: Bool {
        notifications.denied || notifications.token != nil
    }

    var body: some View {
        Form {
            Section {
                Button { showQuickPrompts = true } label: {
                    HStack {
                        Text("快捷提示词")
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Picker("默认发送方式", selection: $sendMode) {
                    ForEach(ChatSendMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .tint(.secondary)
            } header: {
                sectionTitle("对话", icon: "bubble.left")
            } footer: {
                Text(sendMode == .immediate
                     ? "回复期间，新消息会加入当前任务。部分对话只支持排队。"
                     : "新消息会等本轮回复结束后再发送。")
            }

            Section {
                Toggle("自动朗读新回复", isOn: $autoRead)
                NavigationLink("朗读方式与音色") { SpeechSettingsView(store: store) }
                    .accessibilityLabel("语音朗读")
            } header: {
                sectionTitle("语音朗读", icon: "speaker.wave.2")
            } footer: {
                if autoRead {
                    Text("仅在当前对话打开时朗读。")
                }
            }

            Section {
                notificationButton
                Toggle("显示任务详情", isOn: $pushDetails)
            } header: {
                sectionTitle("任务完成通知", icon: "bell")
            } footer: {
                Text("显示详情时，助手、项目、对话标题和回复节选会经 Apple 推送，可能出现在锁屏上。更改在各台电脑同步后生效。")
            }

            Section {
                NavigationLink("设备与授权") { WorkspaceView(store: store) }
                NavigationLink("通讯方式") { ConnectionSettingsView(store: store) }
                NavigationLink("共享剪贴板") { ClipboardView(clipboard: store.workspace.clipboard) }
                NavigationLink("用量与限额") { UsageSettingsView(store: store) }
            } header: {
                sectionTitle("连接与用量", icon: "network")
            } footer: {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
                Text("Orbit \(version)")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .accessibilityLabel("Orbit 版本 \(version)")
            }
        }
        .listSectionSpacing(18)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showQuickPrompts) { QuickPromptSettings(devices: store) }
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .frame(width: sectionIconWidth)
                .accessibilityHidden(true)
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
        .textCase(nil)
    }

    private var notificationButton: some View {
        Button {
            if opensSystemSettings {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            } else {
                Task { await notifications.refresh(request: true) }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(opensSystemSettings ? "系统通知设置" : "开启通知")
                    if !notifications.status.isEmpty {
                        Text(notifications.status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                Image(systemName: opensSystemSettings ? "arrow.up.right" : "bell.badge")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ConnectionSettingsView: View {
    let store: DeviceStore
    @State private var saveError: String?

    var body: some View {
        Group {
            if !store.loaded {
                ContentUnavailableView {
                    Label("无法读取设备", systemImage: "desktopcomputer")
                } description: {
                    Text(store.notice ?? "请解锁后重试。")
                } actions: {
                    Button("重新读取设备") { store.restore() }
                }
            } else if store.devices.isEmpty {
                ContentUnavailableView("尚未配对电脑", systemImage: "desktopcomputer",
                                       description: Text("先在「设备管理」中添加电脑，再为它选择通讯方式。"))
            } else {
                Form {
                    ForEach(store.devices) { core in
                        Section {
                            Picker("通讯方式", selection: policy(for: core)) {
                                ForEach(ConnectionPolicy.allCases) { option in
                                    Text(option.title).tag(option)
                                        .disabled(option == .lanOnly && !core.lanReady)
                                }
                            }
                            .pickerStyle(.menu)
                            LabeledContent("当前连接", value: core.routeLabel ?? "未连接")
                        } header: {
                            Text(core.name).textCase(nil)
                        } footer: {
                            if !core.lanReady {
                                Text("请先通过 Tailscale 连接已更新的 Orbit Core，验证电脑身份后即可使用局域网。")
                            } else if core.policy == .automatic {
                                Text("优先使用局域网，无法直连时自动使用 Tailscale。")
                            } else if core.policy == .lanOnly && core.routeLabel == nil {
                                Text("请在系统设置中允许 Orbit 访问本地网络，并确认这台设备与电脑在同一子网。")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("通讯方式")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .alert("无法保存通讯方式", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("好") { saveError = nil }
        } message: { Text(saveError ?? "") }
    }

    private func policy(for core: Connection) -> Binding<ConnectionPolicy> {
        Binding(get: { core.policy }, set: { option in
            guard option != core.policy else { return }
            guard option != .lanOnly || core.lanReady else {
                saveError = "请先通过 Tailscale 连接「\(core.name)」并验证电脑身份。"
                return
            }
            do { try core.setPolicy(option) }
            catch { saveError = error.localizedDescription }
        })
    }
}

struct ConnectionHeader: View {
    let symbol: String?
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 56, height: 56)
                        .background(Color.primary)
                } else {
                    Image("OrbitMark").resizable().frame(width: 56, height: 56)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
            .padding(.bottom, 4)
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

private struct OrbitSwitchStyle: ToggleStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(colorScheme == .dark ? Color.green : Color.primary)
    }
}

struct OrbitProminentButtonStyle: PrimitiveButtonStyle {
    var tint: Color = .primary

    private struct BodyView: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let tint: Color
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button(role: configuration.role) {
                configuration.trigger()
            } label: {
                configuration.label
                    .foregroundStyle(isEnabled ? Color(uiColor: .systemBackground) : Color.secondary)
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, tint: tint)
    }
}

struct ConnectionAction: View {
    let title: String
    var symbol: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(title)
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(OrbitProminentButtonStyle())
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

struct PairView: View {
    let store: DeviceStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var link = ""
    @State private var name = UIDevice.current.model
    @State private var pending: (pair: Credentials, code: String)?
    @State private var error: String?
    @State private var sending = false
    @State private var scanning = false

    var body: some View {
        Form {
            if let pending {
                ConnectionHeader(symbol: "lock", title: "等待电脑批准",
                                 detail: "请在电脑上核对确认码，勾选所需权限后点「确认配对」。")
                Section {
                    Text(pending.code)
                        .font(.largeTitle.monospacedDigit().bold())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
                Button("取消配对") { self.pending = nil }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } else {
                if !store.workspace.hasIdentity {
                    NavigationLink { WorkspaceView(store: store) } label: {
                        Label("接受设备邀请", systemImage: "rectangle.connected.to.line.below")
                    }
                }
                ConnectionHeader(symbol: nil, title: "连接到电脑",
                                 detail: "在电脑的 Orbit 管理页生成配对邀请，\n并在这台设备上打开 Tailscale。")
                Section {
                    LabeledContent("设备名称") {
                        TextField(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone", text: $name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("配对或邀请链接") {
                        HStack(spacing: 4) {
                            TextField("粘贴链接", text: $link)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("invite")
                            if !link.isEmpty && DataScannerViewController.isSupported {
                                Button { Task { await scan() } } label: {
                                    Image(systemName: "qrcode.viewfinder")
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("重新扫码")
                            }
                        }
                    }
                }
                if link.isEmpty && !sending && DataScannerViewController.isSupported {
                    ConnectionAction(title: "扫描二维码", symbol: "qrcode.viewfinder") {
                        Task { await scan() }
                    }
                } else {
                    ConnectionAction(title: sending ? "正在申请…" : (link.hasPrefix(SpaceInvite.prefix) ? "查看邀请" : "申请配对")) {
                        Task { await claim() }
                    }
                    .disabled(sending || link.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).listRowBackground(Color.clear)
            }
        }
        .listSectionSpacing(20)
        .navigationTitle("添加设备")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $scanning, onDismiss: {
            if !link.isEmpty && !sending { Task { await claim() } }
        }) {
            NavigationStack { Scanner(found: { value in
                link = value
                error = nil
                scanning = false
            }, failed: {
                scanning = false
                error = "相机暂时不可用，请粘贴配对链接。"
            })
                .ignoresSafeArea().navigationTitle("扫描配对二维码")
                .toolbar { Button("关闭") { scanning = false } } }
        }
        .task(id: "\(pending?.code ?? "")-\(phase == .active)") {
            guard let pending, phase == .active else { return }
            while !Task.isCancelled {
                do {
                    let result: [String: String] = try await OrbitHTTP.pair("pair/status", ["ticket": pending.pair.ticket], at: pending.pair.origin)
                    error = nil
                    if result["status"] == "paired" {
                        try store.add(PairedHost(credentials: pending.pair, name: result["name"], os: result["os"],
                                                 lan: LANIdentity(info: result)))
                        dismiss()
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                    if (error as? OrbitFailure)?.status == 403 { self.pending = nil; return }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    private func scan() async {
        guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
            error = "可在系统设置中允许 Orbit 使用相机，或直接粘贴配对链接。"
            return
        }
        link = ""
        scanning = true
    }
    private func claim() async {
        guard !sending, pending == nil else { return }
        let input = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix(SpaceInvite.prefix) {
            store.workspace.routedLink = input
            store.workspace.presentInSheet = true
            link = ""
            return
        }
        sending = true
        defer { sending = false }
        do {
            let invite = try Invitation(link)
            struct Claim: Decodable { let ticket, code: String }
            let result: Claim = try await OrbitHTTP.pair("pair/request", ["invite": invite.token, "name": name], at: invite.origin)
            error = nil
            link = ""
            pending = (Credentials(origin: invite.origin, ticket: result.ticket), result.code)
        } catch { self.error = error.localizedDescription }
    }
}

struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let failed: () -> Void
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(_ found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in added {
                if let data = code.payloadStringValue { scanner.stopScanning(); found(data); return }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isGuidanceEnabled: true, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        guard !vc.isScanning else { return }
        do { try vc.startScanning() }
        catch { DispatchQueue.main.async { failed() } }
    }
}
