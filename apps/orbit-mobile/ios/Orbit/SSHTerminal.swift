import Network
import SwiftUI
import SwiftTerm

struct SSHTerminalScreen: View {
    let core: Connection
    @Environment(\.dismiss) private var dismiss
    @State private var saved: SSHProfile?
    @State private var attempt: SSHProfile?
    @State private var destinations: [SSHDestination] = []
    @State private var attemptID = UUID()
    @State private var fingerprint: String?
    @State private var connected = false
    @State private var ended: String?
    @State private var warning: String?
    @State private var editing = false
    @State private var confirmEdit = false
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            Group {
                if let loadError {
                    ContentUnavailableView {
                        Label("无法读取 SSH 配置", systemImage: "lock")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("重试", action: load)
                    }
                } else if editing {
                    SSHSettings(core: core, saved: saved, previous: attempt, connect: connect, forget: forget)
                } else if let attempt {
                    if let destination = destinations.first {
                        if let fingerprint {
                            verification(attempt, destination: destination, fingerprint: fingerprint)
                        } else {
                            console(attempt, destination: destination, id: attemptID)
                        }
                    } else if let ended {
                        ContentUnavailableView {
                            Label("局域网不可用", systemImage: "wifi.slash")
                        } description: {
                            Text(ended)
                        } actions: {
                            Button("重新连接") { connect(attempt) }
                            Button("修改配置", action: edit)
                        }
                    } else {
                        ProgressView("正在查找电脑…")
                            .task(id: attemptID) {
                                let routes = await SSHDestination.routes(for: core, profile: attempt)
                                guard !Task.isCancelled, core.isPaired else { return }
                                destinations = routes
                                if routes.isEmpty {
                                    ended = "请确认这台设备与电脑在同一局域网，或在 SSH 配置中填写局域网地址。"
                                }
                            }
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(editing ? "SSH 配置" : core.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
                if !editing, attempt != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("修改配置", systemImage: "gearshape") {
                            if connected { confirmEdit = true } else { edit() }
                        }
                        .confirmationDialog("修改配置会结束当前 SSH 会话", isPresented: $confirmEdit, titleVisibility: .visible) {
                            Button("断开并修改", role: .destructive, action: edit)
                        }
                    }
                }
            }
        }
        .onAppear(perform: load)
        .onChange(of: core.isPaired) { _, paired in if !paired { dismiss() } }
    }

    private func load() {
        loadError = nil
        do {
            saved = try Vault.read(core.record.sshKey)
            if let saved { connect(saved) } else { editing = true }
        } catch { loadError = error.localizedDescription }
    }

    private func connect(_ profile: SSHProfile) {
        attemptID = UUID()
        attempt = profile
        destinations = []
        fingerprint = nil
        connected = false
        ended = nil
        warning = nil
        editing = false
    }

    private func edit() {
        attemptID = UUID()
        editing = true
        connected = false
        fingerprint = nil
    }

    private func forget() throws {
        try Vault.delete(core.record.sshKey)
        saved = nil
        attempt = nil
    }

    private func verification(_ profile: SSHProfile, destination: SSHDestination, fingerprint: String) -> some View {
        Form {
            ConnectionHeader(symbol: "key", title: "确认主机指纹",
                             detail: "请与电脑上的 SSH 主机指纹核对。\n确认一致后再连接，届时才会发送密码。")
            Section {
                LabeledContent(destination.label, value: "\(destination.host):\(profile.port)")
                Text(fingerprint)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
            } header: {
                Text("SSH 主机指纹").textCase(nil)
            }
            ConnectionAction(title: "信任并连接") {
                var trusted = profile
                trusted.fingerprint = fingerprint
                attemptID = UUID()
                attempt = trusted
                self.fingerprint = nil
            }
            Button("返回配置", action: edit)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
        .listSectionSpacing(18)
    }

    private func console(_ profile: SSHProfile, destination: SSHDestination, id: UUID) -> some View {
        VStack(spacing: 0) {
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.12))
            }
            SSHConsole(profile: profile, destination: destination) { event in
                guard id == attemptID, core.isPaired else { return }
                switch event {
                case .verify(let value):
                    fingerprint = value
                case .unreachable:
                    if destinations.count > 1, core.policy == .automatic {
                        attemptID = UUID()
                        destinations.removeFirst()
                    } else {
                        ended = "无法通过 \(destination.label) 连接，请检查网络、端口和电脑的 SSH 服务。"
                    }
                case .connected:
                    connected = true
                    guard saved != profile else { return }
                    do {
                        try Vault.save(profile, key: core.record.sshKey)
                        saved = profile
                    } catch { warning = error.localizedDescription }
                case .closed(let message):
                    connected = false
                    ended = message
                }
            }
            .id(id)
            .allowsHitTesting(connected)
            .overlay {
                if !connected, ended == nil {
                    ProgressView("正在通过 \(destination.label) 连接…").tint(.white).foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.black)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(white: 0.08), for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text(core.name).font(.headline).lineLimit(1)
                        Text("SSH · " + destination.label).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let ended {
                VStack(spacing: 12) {
                    Text(ended).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        Button("修改配置", action: edit).buttonStyle(.bordered)
                        Button("重新连接") { connect(profile) }.buttonStyle(OrbitProminentButtonStyle())
                    }
                    .controlSize(.large)
                }
                .tint(.primary)
                .padding(16)
                .frame(maxWidth: .infinity)
                .background(Color(white: 0.08))
            }
        }
        .background(.black)
        .preferredColorScheme(.dark)
    }
}

private struct SSHSettings: View {
    let core: Connection
    let saved: SSHProfile?
    let connect: (SSHProfile) -> Void
    let forget: () throws -> Void
    @State private var lanAddress: String
    @State private var port: String
    @State private var username: String
    @State private var password = ""
    @State private var confirmForget = false
    @State private var errorMessage: String?

    init(core: Connection, saved: SSHProfile?, previous: SSHProfile?,
         connect: @escaping (SSHProfile) -> Void, forget: @escaping () throws -> Void) {
        self.core = core
        self.saved = saved
        self.connect = connect
        self.forget = forget
        let profile = previous ?? saved
        _lanAddress = State(initialValue: profile?.lanAddress ?? "")
        _port = State(initialValue: String(profile?.port ?? core.workspaceSSH?.port ?? 22))
        _username = State(initialValue: profile?.username ?? core.workspaceSSH?.username ?? "")
    }

    private var address: String { lanAddress.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var user: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sameHost: Bool { saved?.lanAddress == address && saved?.port == Int(port) }
    private var canReuse: Bool { sameHost && saved?.username == user && saved?.fingerprint != nil }

    private var profile: SSHProfile? {
        let secret = canReuse && password.isEmpty ? saved?.password ?? "" : password
        guard address.isEmpty || IPv4Address(address) != nil,
              !user.isEmpty, !secret.isEmpty,
              let number = Int(port), (1...65535).contains(number) else { return nil }
        return SSHProfile(lanAddress: address, port: number, username: user, password: secret,
                          fingerprint: saved?.port == number ? saved?.fingerprint : nil)
    }

    var body: some View {
        Form {
            ConnectionHeader(symbol: "terminal", title: core.name,
                             detail: "通讯方式 · " + core.policy.title)
            Section("连接地址") {
                if core.policy != .tailscaleOnly {
                    LabeledContent("局域网 IP") {
                        TextField("自动发现", text: $lanAddress).keyboardType(.numbersAndPunctuation)
                    }
                }
                if core.policy != .lanOnly {
                    LabeledContent("Tailscale", value: core.record.credentials.origin.host ?? "")
                }
                LabeledContent("端口") {
                    TextField("22", text: $port).keyboardType(.numberPad)
                }
            }
            .multilineTextAlignment(.trailing)
            Section {
                LabeledContent("用户名") { TextField("电脑账户", text: $username) }
                LabeledContent("密码") {
                    SecureField(canReuse ? "留空使用已保存密码" : "账户密码", text: $password)
                        .textContentType(.password)
                }
            } header: {
                Text("登录账户")
            } footer: {
                Text("连接成功后，配置和密码会保存在本机钥匙串中。")
                    .multilineTextAlignment(.leading)
            }
            .multilineTextAlignment(.trailing)
            ConnectionAction(title: "连接并记住配置") {
                if let profile { connect(profile) }
            }
            .disabled(profile == nil)
            if saved != nil {
                Button("忘记 SSH 配置", role: .destructive) { confirmForget = true }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .confirmationDialog("删除这台电脑保存的密码和主机指纹？", isPresented: $confirmForget, titleVisibility: .visible) {
                        Button("忘记配置", role: .destructive) {
                            do {
                                try forget()
                                lanAddress = ""
                                port = "22"
                                username = ""
                                password = ""
                                errorMessage = nil
                            } catch { errorMessage = error.localizedDescription }
                        }
                    }
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
        }
        .listSectionSpacing(18)
        .scrollDismissesKeyboard(.interactively)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }
}

private struct SSHConsole: UIViewRepresentable {
    let profile: SSHProfile
    let destination: SSHDestination
    let receive: @MainActor @Sendable (SSHTransport.Event) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = .white
        view.enableRectangularAreaChecksum = false
        let coordinator = context.coordinator
        view.terminalDelegate = coordinator
        let transport = SSHTransport(profile: profile, destination: destination) { [weak view] bytes in
            view?.feed(byteArray: bytes)
        } notify: { [weak coordinator, weak view, receive] event in
            guard coordinator?.transport != nil else { return }
            if case .connected = event { view?.becomeFirstResponder() }
            if case .closed = event { view?.resignFirstResponder() }
            receive(event)
        }
        coordinator.transport = transport
        transport.start()
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {}

    static func dismantleUIView(_ view: TerminalView, coordinator: Coordinator) {
        coordinator.transport?.close()
        coordinator.transport = nil
        view.terminalDelegate = nil
        releaseRenderer(view)
    }

    private static func releaseRenderer(_ view: TerminalView) {
        if !view.updateUiClosed() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { releaseRenderer(view) }
        }
    }

    @MainActor final class Coordinator: TerminalViewDelegate {
        var transport: SSHTransport?
        func send(source: TerminalView, data: ArraySlice<UInt8>) { transport?.send(data) }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            transport?.resize(columns: newCols, rows: newRows)
        }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}
