import SwiftUI
import VisionKit
import AVFoundation

@main struct OrbitApp: App {
    @State private var store = DeviceStore()
    @State private var quickPrompts = QuickPromptStore()
    var body: some Scene {
        WindowGroup { OrbitHome(store: store).environment(quickPrompts) }
    }
}

private enum HomeTab { case devices, conversations, settings }

private struct OrbitHome: View {
    let store: DeviceStore
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab = HomeTab.devices
    @State private var devicePath: [UUID] = []
    @State private var chatPath: [ConversationLink] = []
    @State private var pairing = false

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $devicePath) {
                DevicesView(store: store, add: { pairing = true })
                    .navigationDestination(for: UUID.self) { id in
                        if let core = store.devices.first(where: { $0.id == id }) {
                            ProjectsView(core: core, store: store)
                        }
                    }
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .tabItem { Label("设备管理", systemImage: "square.grid.2x2") }.tag(HomeTab.devices)

            NavigationStack(path: $chatPath) {
                ConversationsView(store: store)
                    .navigationDestination(for: ConversationLink.self) { link in
                        if let core = store.devices.first(where: { $0.id == link.deviceID }) {
                            ChatView(core: core, conversation: link.conversation, project: link.project, host: core.name)
                        }
                    }
            }
            .environment(\.horizontalSizeClass, sizeClass)
            .tabItem { Label("对话", systemImage: "bubble.left.and.bubble.right") }.tag(HomeTab.conversations)

            NavigationStack { SettingsView() }
                .environment(\.horizontalSizeClass, sizeClass)
                .tabItem { Label("设置", systemImage: "gearshape") }.tag(HomeTab.settings)
        }
        .environment(\.horizontalSizeClass, .compact)
        .tint(.primary)
        .task(id: phase) { if phase == .active { store.restore() } }
        .onChange(of: store.devices.map(\.id)) { _, ids in
            if let id = devicePath.first, !ids.contains(id) { devicePath = [] }
            if let link = chatPath.first, !ids.contains(link.deviceID) { chatPath = [] }
        }
        .sheet(isPresented: $pairing) { NavigationStack { PairView(store: store) } }
    }
}

private struct SettingsView: View {
    @State private var showQuickPrompts = false
    var body: some View {
        Form {
            Section {
                Button { showQuickPrompts = true } label: {
                    Label("快捷提示词", systemImage: "text.quote")
                }
            }
        }
        .navigationTitle("设置")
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
