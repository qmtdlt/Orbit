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
                .environment(store.history)
                .environment(quickPrompts)
                .environmentObject(notifications)
        }
    }
}

private enum HomeTab: String, CaseIterable {
    case devices = "设备管理"
    case conversations = "对话"
    case settings = "设置"

    var icon: String {
        switch self {
        case .devices: "square.grid.2x2"
        case .conversations: "bubble.left.and.bubble.right"
        case .settings: "gearshape"
        }
    }
}

private struct DeviceDestination: Hashable {
    let deviceID: UUID
    let agent: ProjectAgent
    var projectID: String? = nil
}

private struct OrbitHome: View {
    let store: DeviceStore
    @EnvironmentObject private var notifications: CompletionNotifications
    @State private var routeError: String?
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab = HomeTab.devices
    @State private var devicePath: [DeviceDestination] = []
    @State private var activeConversation: ConversationLink?
    @State private var pairing = false
    @Namespace private var tabHighlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pageBackground: Color {
        Color(uiColor: tab == .settings ? .systemGroupedBackground : .systemBackground)
    }

    var body: some View {
        GeometryReader { viewport in
            // The keyboard covers the bar. Reserve only the larger inset so
            // showing or hiding the bar cannot resize the transcript a second time.
            GeometryReader { container in
                let barHeight: CGFloat = 44
                let keyboard = max(0, container.size.height - viewport.size.height)
                let pageHeight = max(0, container.size.height - max(barHeight, keyboard))
                VStack(spacing: 0) {
                    tabPages.frame(height: pageHeight)
                    Spacer(minLength: 0)
                    bottomNavigation
                        .frame(height: barHeight)
                        .opacity(keyboard > 1 ? 0 : 1)
                        .allowsHitTesting(keyboard <= 1)
                        .accessibilityHidden(keyboard > 1)
                }
                .frame(width: viewport.size.width, height: container.size.height)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background(pageBackground.ignoresSafeArea())
        .tint(.primary)
        .onChange(of: tab == .conversations && phase == .active ? activeConversation?.id : nil, initial: true) { _, visible in
            for core in store.devices {
                core.activity.viewing = visible?.host == core.record.originKey ? visible?.item : nil
            }
        }
        .onChange(of: phase) { _, state in
            if state == .background { store.setBackgrounded(true) }
            if state == .active { store.setBackgrounded(false) }
        }
        .task(id: phase) { if phase == .active { store.restore(); await notifications.refresh() } }
        .task(id: "\(phase == .active)-\(notifications.denied)-\(notifications.token ?? "")-\(store.devices.map(\.id))") {
            if phase == .active { await notifications.sync(store.devices) }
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
            if let link = activeConversation, !ids.contains(link.deviceID) { activeConversation = nil }
        }
        .sheet(isPresented: $pairing) { NavigationStack { PairView(store: store) } }
    }

    private var tabPages: some View {
        TabView(selection: $tab) {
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
                                         initialProjectID: route.projectID, openConversation: openConversation)
                        }
                    }
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .toolbar(.hidden, for: .tabBar)
            .tag(HomeTab.devices)

            NavigationStack {
                if let link = activeConversation,
                   let core = store.devices.first(where: { $0.id == link.deviceID }) {
                    ChatView(core: core, conversation: link.conversation, project: link.project, host: core.name,
                             creationFields: link.creationFields) { row in
                        guard activeConversation?.id == link.id else { return }
                        var resolved = ConversationLink(core: core, project: link.project, conversation: row)
                        resolved.routeID = link.navigationID
                        activeConversation = resolved
                        Task { await core.rememberCreated(row, project: link.project) }
                    }
                        .id(link.navigationID)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭对话", systemImage: "xmark") {
                                    activeConversation = nil
                                    devicePath.removeAll()
                                    tab = .devices
                                }
                            }
                        }
                } else {
                    Color.clear
                }
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .toolbar(.hidden, for: .tabBar)
            .tag(HomeTab.conversations)

            NavigationStack {
                SettingsView(store: store)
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
                    Image(systemName: item.icon)
                        .symbolVariant(selected ? .fill : .none)
                        .font(.system(size: 20, weight: .semibold))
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
    }

    private func openConversation(_ link: ConversationLink) {
        activeConversation = link
        tab = .conversations
    }
}

private struct SettingsView: View {
    let store: DeviceStore
    @State private var showQuickPrompts = false
    @AppStorage(ChatSendMode.preferenceKey) private var sendMode = ChatSendMode.immediate
    @AppStorage("orbit.autoRead") private var autoRead = false
    @EnvironmentObject private var notifications: CompletionNotifications
    @Environment(\.openURL) private var openURL
    var body: some View {
        Form {
            Section {
                Picker("默认发送方式", selection: $sendMode) {
                    ForEach(ChatSendMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
            } footer: {
                Text("回复进行中时，立刻发送会补充到当前任务，排队发送会等本轮结束。仅支持排队的会话会自动排队。")
            }
            Section {
                NavigationLink { UsageSettingsView(store: store) } label: {
                    Label("用量与限额", systemImage: "gauge.with.dots.needle.67percent")
                }
                Button { showQuickPrompts = true } label: {
                    Label("快捷提示词", systemImage: "text.quote")
                }
            }
            Section {
                Toggle("自动播报", isOn: $autoRead)
                NavigationLink {
                    SpeechSettingsView()
                } label: {
                    Label("语音朗读", systemImage: "speaker.wave.2")
                }
            } footer: {
                Text("停留在对话中时，自动朗读新出现的回复文字。")
            }
            Section("任务完成通知") {
                Button(notifications.denied || notifications.token != nil ? "系统通知设置" : "开启通知") {
                    if notifications.denied || notifications.token != nil {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    } else { Task { await notifications.refresh(request: true) } }
                }
                if !notifications.status.isEmpty { Text(notifications.status).font(.footnote) }
            }
            Section("关于 Orbit") {
                LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知")
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showQuickPrompts) { QuickPromptSettings() }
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
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Image("OrbitMark").resizable().frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 15)).accessibilityHidden(true)
                    Text("连接到电脑").font(.title.bold())
                    Text("在电脑的 Orbit 管理页生成配对二维码，并在这台设备上打开 Tailscale。")
                        .foregroundStyle(.secondary)
                }.padding(.vertical, 12)
            }.listRowBackground(Color.clear)
            if let pending {
                Section("在电脑上核对确认码") {
                    Text(pending.code).font(.largeTitle.monospacedDigit().bold()).textSelection(.enabled)
                    Label("等待电脑批准", systemImage: "clock")
                    Button("取消配对") { self.pending = nil }
                }
            } else {
                Section("配对邀请") {
                    if DataScannerViewController.isSupported {
                        Button { Task { await scan() } } label: { Label("扫描二维码", systemImage: "qrcode.viewfinder") }
                    }
                    TextField("粘贴配对链接", text: $link).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().keyboardType(.URL).accessibilityIdentifier("invite")
                    LabeledContent("这台手机的名称") { TextField("iPhone", text: $name).multilineTextAlignment(.trailing) }
                }
                Button { Task { await claim() } } label: {
                    Text(sending ? "正在申请…" : "申请配对").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    .disabled(sending || link.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let detail = error { Text(detail).foregroundStyle(.secondary) }
        }
        .navigationTitle("添加设备")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $scanning) {
            NavigationStack { Scanner(found: { value in link = value; scanning = false }, failed: {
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
                        try store.add(PairedHost(credentials: pending.pair, name: result["name"], os: result["os"]))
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
        scanning = true
    }
    private func claim() async {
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

private struct Scanner: UIViewControllerRepresentable {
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
