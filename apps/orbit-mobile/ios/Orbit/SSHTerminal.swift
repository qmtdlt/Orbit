import GameController
import Network
import Observation
import SwiftUI
import struct SwiftUI.Color
import SwiftTerm
import UIKit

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
    @State private var keyboard = SSHKeyboardController()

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
        .onAppear {
            keyboard.syncHostOS(core.record.os)
            load()
        }
        .onChange(of: core.record.os) { _, os in keyboard.syncHostOS(os) }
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
        keyboard.resetSessionState()
    }

    private func edit() {
        attemptID = UUID()
        editing = true
        connected = false
        fingerprint = nil
        keyboard.resetSessionState()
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
            SSHConsole(profile: profile, destination: destination, keyboard: keyboard) { event in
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
            .overlay(alignment: .topTrailing) {
                if let toast = keyboard.toast {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(white: 0.14).opacity(0.94), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                        .padding(10)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            if connected, ended == nil {
                SSHKeyboardDeck(controller: keyboard)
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
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(Color(white: 0.08), for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(core.name).font(.headline).lineLimit(1)
                    Text("SSH · \(destination.label) · \(keyboard.platform.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.16), value: keyboard.toast)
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
    @Environment(SharedClipboard.self) private var clipboard
    let profile: SSHProfile
    let destination: SSHDestination
    let keyboard: SSHKeyboardController
    let receive: @MainActor @Sendable (SSHTransport.Event) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TerminalView {
        let view = TerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = .white
        view.enableRectangularAreaChecksum = false
        // Replace SwiftTerm's narrow accessory bar and broken iPad symbol-only inputView
        // with our unified swipeable deck docked above the system QWERTY keyboard.
        view.inputAccessoryView = nil
        view.inputView = nil
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        view.keyboardAppearance = .dark
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no

        let coordinator = context.coordinator
        view.terminalDelegate = coordinator
        // Prevent Apple Pencil Scribble from hijacking terminal touches or delaying focus.
        view.addInteraction(UIScribbleInteraction(delegate: coordinator))
        // Unlike UITextField/UITextView, TerminalView has no UITextInteraction to re-summon
        // a minimized software keyboard when tapped while already first responder (e.g. after
        // Apple Pencil input on iPad). Listen to taps (finger or Pencil) to re-trigger it.
        let terminalTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTerminalTap(_:)))
        terminalTap.cancelsTouchesInView = false
        terminalTap.delegate = coordinator
        view.addGestureRecognizer(terminalTap)
        keyboard.attach(view, clipboard: clipboard)
        let transport = SSHTransport(profile: profile, destination: destination) { [weak view] bytes in
            view?.feed(byteArray: bytes)
        } notify: { [weak coordinator, weak view, receive] event in
            guard coordinator?.transport != nil else { return }
            if case .connected = event { view?.becomeFirstResponder() }
            if case .closed = event { view?.resignFirstResponder() }
            receive(event)
        }
        coordinator.transport = transport
        coordinator.keyboard = keyboard
        transport.start()
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {}

    static func dismantleUIView(_ view: TerminalView, coordinator: Coordinator) {
        coordinator.keyboard?.detach(view)
        coordinator.keyboard = nil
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

    @MainActor final class Coordinator: NSObject, TerminalViewDelegate, UIScribbleInteractionDelegate, UIGestureRecognizerDelegate {
        var transport: SSHTransport?
        weak var keyboard: SSHKeyboardController?
        func send(source: TerminalView, data: ArraySlice<UInt8>) { transport?.send(data) }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            transport?.resize(columns: newCols, rows: newRows)
        }
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

        func scribbleInteraction(_ interaction: UIScribbleInteraction, shouldBeginAt location: CGPoint) -> Bool {
            false
        }

        func scribbleInteractionShouldDelayFocus(_ interaction: UIScribbleInteraction) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleTerminalTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let keyboard else { return }
            keyboard.ensureSoftwareKeyboardAfterTap()
        }
    }
}

// MARK: - SSH Keyboard Deck Model & Controller

enum SSHKeyPlatform: String, CaseIterable {
    case mac
    case windows
    case linux

    init(hostOS: String?) {
        switch hostOS?.lowercased() {
        case "darwin", "macos": self = .mac
        case "windows": self = .windows
        default: self = .linux
        }
    }

    var title: String {
        switch self {
        case .mac: "macOS"
        case .windows: "Windows"
        case .linux: "Linux"
        }
    }

    var dotColor: Color {
        switch self {
        case .mac: Color(red: 0.35, green: 0.65, blue: 1.0)
        case .windows: Color(red: 0.22, green: 0.74, blue: 0.97)
        case .linux: Color(red: 0.30, green: 0.85, blue: 0.55)
        }
    }

    var altLabel: String { self == .mac ? "⌥ Opt" : "Alt" }
    var altShort: String { self == .mac ? "⌥" : "Alt" }

    var next: Self {
        switch self {
        case .mac: .windows
        case .windows: .linux
        case .linux: .mac
        }
    }
}

enum SSHKeyPage: Int, CaseIterable, Identifiable, Hashable {
    case core
    case symbols
    case more

    var id: Self { self }

    var title: String {
        switch self {
        case .core: "常用"
        case .symbols: "符号"
        case .more: "更多"
        }
    }
}

enum SSHModifierState: Equatable {
    case off
    case once
    case locked

    var isActive: Bool { self != .off }
}

private enum SSHKeyStyle {
    case normal
    case arrow
    case symbol
    case danger
    case modifierOnce
    case modifierLocked
    case activeToggle
}

enum SSHKeyAction {
    case bytes([UInt8])
    case text(String)
    case escape
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case home
    case end
    case toggleCtrl
    case toggleAlt
    case paste
    case copy
    case clearMac
    case toggleScrollMode
}

private struct SSHKeySpec: Identifiable {
    let id: String
    let label: String
    let subtitle: String?
    let style: SSHKeyStyle
    let repeats: Bool
    let action: SSHKeyAction

    init(_ label: String, subtitle: String? = nil, style: SSHKeyStyle = .normal,
         repeats: Bool = false, id: String? = nil, action: SSHKeyAction) {
        self.id = id ?? "\(label)-\(subtitle ?? "")"
        self.label = label
        self.subtitle = subtitle
        self.style = style
        self.repeats = repeats
        self.action = action
    }
}

@MainActor @Observable final class SSHKeyboardController {
    var platform: SSHKeyPlatform = .linux
    var selectedPage: SSHKeyPage? = .core
    var collapsed: Bool = GCKeyboard.coalesced != nil
    var softwareKeyboardVisible = false
    var hardwareKeyboardConnected: Bool = GCKeyboard.coalesced != nil
    var ctrlMode: SSHModifierState = .off
    var altMode: SSHModifierState = .off
    var scrollMode = false
    var toast: String?

    @ObservationIgnored private weak var terminalView: TerminalView?
    @ObservationIgnored private weak var clipboard: SharedClipboard?
    @ObservationIgnored private var manualPlatformOverride = false
    @ObservationIgnored private var lastCtrlTap: Date = .distantPast
    @ObservationIgnored private var lastAltTap: Date = .distantPast
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var pencilCheckTask: Task<Void, Never>?
    @ObservationIgnored private let observerBag = ObserverBag()
    @ObservationIgnored private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    @ObservationIgnored private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)

    private final class ObserverBag: @unchecked Sendable {
        var items: [NSObjectProtocol] = []
    }

    init() {
        registerObservers()
    }

    func syncHostOS(_ os: String?) {
        guard !manualPlatformOverride else { return }
        platform = SSHKeyPlatform(hostOS: os)
    }

    func cyclePlatform() {
        manualPlatformOverride = true
        platform = platform.next
        lightHaptic.impactOccurred(intensity: 0.65)
        showToast("已切换为 \(platform.title) 热键")
    }

    func attach(_ view: TerminalView, clipboard: SharedClipboard) {
        terminalView = view
        self.clipboard = clipboard
        view.allowMouseReporting = !scrollMode
        syncModifiersToTerminal()
    }

    func detach(_ view: TerminalView) {
        guard terminalView === view else { return }
        pencilCheckTask?.cancel()
        terminalView = nil
    }

    func resetSessionState() {
        pencilCheckTask?.cancel()
        ctrlMode = .off
        altMode = .off
        scrollMode = false
        syncModifiersToTerminal()
        terminalView?.allowMouseReporting = true
    }

    func clearModifiers() {
        ctrlMode = .off
        altMode = .off
        syncModifiersToTerminal()
        lightHaptic.impactOccurred(intensity: 0.55)
        showToast("已清除修饰键")
    }

    func toggleSoftwareKeyboard() {
        guard let view = terminalView else { return }
        lightHaptic.impactOccurred(intensity: 0.6)
        if view.isFirstResponder && softwareKeyboardVisible {
            pencilCheckTask?.cancel()
            view.resignFirstResponder()
        } else {
            summonSoftwareKeyboard()
        }
    }

    func ensureSoftwareKeyboardAfterTap() {
        guard !softwareKeyboardVisible, !hardwareKeyboardConnected else { return }
        // Delay briefly so a normal tap that just triggered becomeFirstResponder()
        // can receive keyboard frame notifications first without bouncing focus.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self,
                  self.terminalView != nil,
                  !self.softwareKeyboardVisible,
                  !self.hardwareKeyboardConnected else { return }
            self.summonSoftwareKeyboard()
        }
    }

    private func summonSoftwareKeyboard() {
        guard let view = terminalView, !hardwareKeyboardConnected else { return }
        view.inputView = nil
        if view.isFirstResponder {
            // If iPadOS suppressed the keyboard (e.g., after Apple Pencil Scribble input),
            // calling becomeFirstResponder() on an already-focused view is a no-op.
            // Cycling responder forces UIKit to re-evaluate software keyboard presentation.
            view.resignFirstResponder()
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, self.terminalView === view else { return }
                view.inputView = nil
                _ = view.becomeFirstResponder()
                view.reloadInputViews()
                self.schedulePencilSuppressionCheck()
            }
        } else {
            _ = view.becomeFirstResponder()
            view.reloadInputViews()
            schedulePencilSuppressionCheck()
        }
    }

    private func schedulePencilSuppressionCheck() {
        pencilCheckTask?.cancel()
        pencilCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self else { return }
            if !self.softwareKeyboardVisible,
               !self.hardwareKeyboardConnected,
               UIScribbleInteraction.isPencilInputExpected {
                self.showToast("Pencil 随手写已隐藏键盘，请用手指点终端或关闭系统「随手写」")
            }
        }
    }

    func perform(_ action: SSHKeyAction, fromRepeat: Bool = false) {
        switch action {
        case .toggleCtrl:
            let now = Date()
            if ctrlMode == .off {
                ctrlMode = .once
                lightHaptic.impactOccurred(intensity: 0.65)
            } else if ctrlMode == .once, now.timeIntervalSince(lastCtrlTap) < 0.42 {
                ctrlMode = .locked
                mediumHaptic.impactOccurred(intensity: 0.8)
                showToast("Ctrl 已锁定")
            } else {
                ctrlMode = .off
                lightHaptic.impactOccurred(intensity: 0.5)
            }
            lastCtrlTap = now
            syncModifiersToTerminal()

        case .toggleAlt:
            let now = Date()
            if altMode == .off {
                altMode = .once
                lightHaptic.impactOccurred(intensity: 0.65)
            } else if altMode == .once, now.timeIntervalSince(lastAltTap) < 0.42 {
                altMode = .locked
                mediumHaptic.impactOccurred(intensity: 0.8)
                showToast("\(platform.altShort) 已锁定")
            } else {
                altMode = .off
                lightHaptic.impactOccurred(intensity: 0.5)
            }
            lastAltTap = now
            syncModifiersToTerminal()

        case .escape:
            ctrlMode = .off
            altMode = .off
            syncModifiersToTerminal()
            lightHaptic.impactOccurred(intensity: 0.65)
            terminalView?.send(EscapeSequences.cmdEsc)

        case .bytes(let bytes):
            if bytes == [0x03] {
                mediumHaptic.impactOccurred(intensity: 0.8)
            } else {
                lightHaptic.impactOccurred(intensity: fromRepeat ? 0.4 : 0.65)
            }
            terminalView?.send(bytes)

        case .text(let string):
            lightHaptic.impactOccurred(intensity: 0.6)
            sendTextWithModifiers(string)

        case .arrowUp:
            lightHaptic.impactOccurred(intensity: fromRepeat ? 0.35 : 0.6)
            terminalView?.sendKeyUp()
        case .arrowDown:
            lightHaptic.impactOccurred(intensity: fromRepeat ? 0.35 : 0.6)
            terminalView?.sendKeyDown()
        case .arrowLeft:
            lightHaptic.impactOccurred(intensity: fromRepeat ? 0.35 : 0.6)
            terminalView?.sendKeyLeft()
        case .arrowRight:
            lightHaptic.impactOccurred(intensity: fromRepeat ? 0.35 : 0.6)
            terminalView?.sendKeyRight()
        case .home:
            lightHaptic.impactOccurred(intensity: 0.6)
            terminalView?.sendKeyHome()
        case .end:
            lightHaptic.impactOccurred(intensity: 0.6)
            terminalView?.sendKeyEnd()

        case .paste:
            lightHaptic.impactOccurred(intensity: 0.65)
            guard let text = UIPasteboard.general.string, !text.isEmpty else {
                showToast("剪贴板为空")
                return
            }
            terminalView?.pasteText(text)
            showToast("已粘贴")

        case .copy:
            lightHaptic.impactOccurred(intensity: 0.65)
            guard let view = terminalView, let clipboard else { return }
            if view.hasActiveSelection {
                guard let selection = view.getSelection(), !selection.isEmpty else { return }
                clipboard.copyText(selection)
                view.clearSelection()
                showToast("已复制选中内容")
            } else if let page = view.accessibilityPageContent()?
                .trimmingCharacters(in: .whitespacesAndNewlines), !page.isEmpty {
                clipboard.copyText(page)
                showToast("已复制当前屏")
            } else {
                showToast("当前没有可复制内容")
            }

        case .clearMac:
            lightHaptic.impactOccurred(intensity: 0.65)
            terminalView?.send([0x0c])
            terminalView?.clearScrollback()
            showToast("已清屏")

        case .toggleScrollMode:
            scrollMode.toggle()
            terminalView?.allowMouseReporting = !scrollMode
            lightHaptic.impactOccurred(intensity: 0.65)
            showToast(scrollMode ? "滑屏模式：手势翻阅历史" : "已恢复远端鼠标交互")
        }
    }

    private func sendTextWithModifiers(_ string: String) {
        guard let view = terminalView else { return }
        if ctrlMode.isActive, string.unicodeScalars.count == 1,
           let scalar = string.unicodeScalars.first,
           let control = Self.controlByte(for: scalar) {
            if altMode.isActive {
                view.send([0x1b, control])
            } else {
                view.send([control])
            }
            consumeOneShotModifiers()
        } else if altMode.isActive {
            view.send([0x1b] + Array(string.utf8))
            consumeOneShotModifiers()
        } else {
            view.send(txt: string)
        }
    }

    private func consumeOneShotModifiers() {
        var changed = false
        if ctrlMode == .once { ctrlMode = .off; changed = true }
        if altMode == .once { altMode = .off; changed = true }
        if changed { syncModifiersToTerminal() }
    }

    private func syncModifiersToTerminal() {
        terminalView?.controlModifier = ctrlMode.isActive
        terminalView?.metaModifier = altMode.isActive
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1350))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    private func registerObservers() {
        let nc = NotificationCenter.default
        observerBag.items.append(nc.addObserver(forName: .terminalViewControlModifierReset, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let view = self.terminalView,
                      (note.object as AnyObject?) === view else { return }
                switch self.ctrlMode {
                case .once: self.ctrlMode = .off
                case .locked: view.controlModifier = true
                case .off: break
                }
            }
        })
        observerBag.items.append(nc.addObserver(forName: .terminalViewMetaModifierReset, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let view = self.terminalView,
                      (note.object as AnyObject?) === view else { return }
                switch self.altMode {
                case .once: self.altMode = .off
                case .locked: view.metaModifier = true
                case .off: break
                }
            }
        })
        observerBag.items.append(nc.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated {
                guard let self else { return }
                let overlap: CGFloat
                if let window = self.terminalView?.window {
                    let localFrame = window.convert(endFrame, from: nil)
                    overlap = localFrame.intersection(window.bounds).height
                } else {
                    overlap = endFrame.height
                }
                self.softwareKeyboardVisible = overlap > 120
            }
        })
        observerBag.items.append(nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.softwareKeyboardVisible = false
            }
        })
        observerBag.items.append(nc.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hardwareKeyboardConnected = true
                self.collapsed = true
            }
        })
        observerBag.items.append(nc.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let connected = GCKeyboard.coalesced != nil
                self.hardwareKeyboardConnected = connected
                if !connected { self.collapsed = false }
            }
        })
    }

    private static func controlByte(for scalar: Unicode.Scalar) -> UInt8? {
        let v = scalar.value
        switch v {
        case 0x40...0x5f: return UInt8(v - 0x40)
        case 0x61...0x7a: return UInt8(v - 0x60)
        case 0x20: return 0x00
        case 0x2f: return 0x1f
        case 0x3f: return 0x7f
        default: return nil
        }
    }

    deinit {
        for observer in observerBag.items {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

// MARK: - SSH Keyboard Deck UI

private enum SSHDeckLayout {
    case compact // iPhone (< 600pt)
    case medium  // iPad Portrait (600..<840pt)
    case wide    // iPad Landscape (>= 840pt)

    init(width: CGFloat) {
        if width >= 840 { self = .wide }
        else if width >= 600 { self = .medium }
        else { self = .compact }
    }

    var pagerHeight: CGFloat { self == .compact ? 116 : 124 }
    var isTablet: Bool { self != .compact }
}

private struct SSHKeyboardDeck: View {
    @Bindable var controller: SSHKeyboardController
    @State private var deckWidth: CGFloat = 393

    private var layout: SSHDeckLayout { SSHDeckLayout(width: deckWidth) }
    private var activePage: SSHKeyPage { controller.selectedPage ?? .core }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(.white.opacity(0.11))
                .frame(height: 0.5)
            if controller.collapsed {
                collapsedBar
            } else {
                topGuideBar
                pagerBody
                pageDots
            }
        }
        .background(Color(red: 0.08, green: 0.085, blue: 0.105))
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { deckWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in deckWidth = width }
            }
        )
    }

    // MARK: Top Guide Strip (32pt)

    private var topGuideBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(SSHKeyPage.allCases) { page in
                        let selected = activePage == page
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                controller.selectedPage = page
                            }
                        } label: {
                            Text(page.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : Color(white: 0.55))
                                .padding(.horizontal, 9)
                                .frame(height: 24)
                                .background(selected ? .white.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 4) {
                if controller.ctrlMode.isActive || controller.altMode.isActive {
                    modifierStatusChip
                }
                osBadge(height: 23)
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        controller.collapsed = true
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(white: 0.65))
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("折叠热键区")

                if !controller.hardwareKeyboardConnected {
                    Button(action: controller.toggleSoftwareKeyboard) {
                        Image(systemName: controller.softwareKeyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(controller.softwareKeyboardVisible ? Color(white: 0.68) : Color(red: 0.68, green: 0.84, blue: 1.0))
                            .frame(width: 28, height: 24)
                            .background(controller.softwareKeyboardVisible ? .clear : Color.blue.opacity(0.22),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(controller.softwareKeyboardVisible ? "收起系统键盘" : "打开系统键盘")
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.06)).frame(height: 0.5)
        }
    }

    private var modifierStatusChip: some View {
        let locked = controller.ctrlMode == .locked || controller.altMode == .locked
        var parts: [String] = []
        if controller.ctrlMode.isActive {
            parts.append(controller.ctrlMode == .locked ? "CTRL🔒" : "CTRL")
        }
        if controller.altMode.isActive {
            let name = controller.platform.altShort
            parts.append(controller.altMode == .locked ? "\(name)🔒" : name)
        }
        return Button(action: controller.clearModifiers) {
            Text(parts.joined(separator: "+"))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(locked ? Color(red: 0.03, green: 0.08, blue: 0.16) : Color(red: 0.80, green: 0.90, blue: 1.0))
                .padding(.horizontal, 6)
                .frame(height: 21)
                .background(
                    locked ? Color(red: 0.31, green: 0.61, blue: 1.0) : Color(red: 0.31, green: 0.61, blue: 1.0).opacity(0.22),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color(red: 0.31, green: 0.61, blue: 1.0).opacity(0.55), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除修饰键")
    }

    private func osBadge(height: CGFloat) -> some View {
        Button(action: controller.cyclePlatform) {
            HStack(spacing: 4) {
                Circle()
                    .fill(controller.platform.dotColor)
                    .frame(width: 6, height: 6)
                Text(controller.platform.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(white: 0.84))
            }
            .padding(.horizontal, 7)
            .frame(height: height)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: height > 28 ? 8 : 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: height > 28 ? 8 : 6, style: .continuous)
                    .strokeBorder(.white.opacity(0.09), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换远程系统热键，当前 \(controller.platform.title)")
    }

    // MARK: Swipeable Pager

    private var pagerBody: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(SSHKeyPage.allCases) { page in
                    pageView(for: page)
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                        .padding(.bottom, 6)
                        .frame(height: layout.pagerHeight)
                        .containerRelativeFrame(.horizontal)
                        .id(page)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $controller.selectedPage)
        .frame(height: layout.pagerHeight)
    }

    private var pageDots: some View {
        HStack(spacing: 5) {
            ForEach(SSHKeyPage.allCases) { page in
                let selected = activePage == page
                Capsule()
                    .fill(.white.opacity(selected ? 0.75 : 0.20))
                    .frame(width: selected ? 16 : 5, height: 4.5)
                    .animation(.easeOut(duration: 0.16), value: activePage)
            }
        }
        .padding(.bottom, 5)
    }

    // MARK: Collapsed Slim Bar (46pt)

    private var collapsedBar: some View {
        let p = controller.platform
        return HStack(spacing: 6) {
            keyButton(SSHKeySpec("Esc", action: .escape), compact: true)
            keyButton(SSHKeySpec("Tab", action: .bytes(EscapeSequences.cmdTab)), compact: true)
            keyButton(SSHKeySpec("Ctrl", style: modifierStyle(controller.ctrlMode), action: .toggleCtrl), compact: true)
            if layout == .wide {
                keyButton(SSHKeySpec(p.altShort, style: modifierStyle(controller.altMode), action: .toggleAlt), compact: true)
            }
            keyButton(SSHKeySpec("^C", style: .danger, action: .bytes([0x03])), compact: true)
            keyButton(SSHKeySpec(p == .mac ? "⌘V" : "粘贴", action: .paste), compact: true)
            keyButton(SSHKeySpec("↑", style: .arrow, repeats: true, action: .arrowUp), compact: true)
                .frame(width: 38)
            keyButton(SSHKeySpec("↓", style: .arrow, repeats: true, action: .arrowDown), compact: true)
                .frame(width: 38)
            if layout == .wide {
                osBadge(height: 34)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    controller.collapsed = false
                }
            } label: {
                Text("展开 ▴")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 0.80, green: 0.89, blue: 1.0))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(Color(red: 0.31, green: 0.61, blue: 1.0).opacity(0.18),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(red: 0.31, green: 0.61, blue: 1.0).opacity(0.38), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开热键区")
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
    }

    // MARK: Page Layouts

    @ViewBuilder
    private func pageView(for page: SSHKeyPage) -> some View {
        switch page {
        case .core:
            corePage
        case .symbols:
            let rows = symbolRows(platform: controller.platform, wide: layout == .wide)
            twoRowGrid(top: rows.0, bottom: rows.1, spacing: layout == .wide ? 8 : 5, maxWidth: layout == .wide ? 900 : .infinity)
        case .more:
            let rows = moreRows(platform: controller.platform)
            twoRowGrid(top: rows.0, bottom: rows.1, spacing: layout == .wide ? 8 : 6, maxWidth: layout == .wide ? 760 : .infinity)
        }
    }

    @ViewBuilder
    private var corePage: some View {
        let p = controller.platform
        let escKey = SSHKeySpec("Esc", subtitle: "取消", action: .escape)
        let tabKey = SSHKeySpec("Tab", subtitle: "补全", action: .bytes(EscapeSequences.cmdTab))
        let ctrlKey = SSHKeySpec("Ctrl", subtitle: modifierSubtitle(controller.ctrlMode),
                                 style: modifierStyle(controller.ctrlMode), action: .toggleCtrl)
        let ctrlCKey = SSHKeySpec("^C", subtitle: "中断", style: .danger, action: .bytes([0x03]))
        let pasteKey = SSHKeySpec(p == .mac ? "⌘V" : "粘贴", subtitle: p == .mac ? "粘贴" : "剪贴板", action: .paste)
        let copyKey = SSHKeySpec(p == .mac ? "⌘C" : "复制", subtitle: p == .mac ? "复制" : "输出", action: .copy)
        let clearKey = clearQuickKey(platform: p)
        let lineStart = lineStartKey(platform: p)
        let lineEnd = lineEndKey(platform: p)
        let deleteLine = deleteLineKey(platform: p)

        switch layout {
        case .wide:
            // iPad Landscape: Left 5 cols (core + everyday edit) + Right 3 cols D-Pad
            let gap: CGFloat = 7
            let divider: CGFloat = 14
            let usable = min(900, max(320, deckWidth - 16))
            let keyWidth = max(44, (usable - gap * 6 - divider) / 8)
            HStack(spacing: divider) {
                twoRowGrid(top: [escKey, tabKey, ctrlKey, lineStart, lineEnd],
                           bottom: [ctrlCKey, pasteKey, copyKey, clearKey, deleteLine],
                           spacing: gap)
                    .frame(width: keyWidth * 5 + gap * 4)
                dPadBlock(spacing: gap)
                    .frame(width: keyWidth * 3 + gap * 2)
            }
            .frame(maxWidth: .infinity)

        case .medium:
            // iPad Portrait: Left 4 cols + Right 3 cols D-Pad
            let gap: CGFloat = 7
            let divider: CGFloat = 12
            let usable = min(680, max(320, deckWidth - 16))
            let keyWidth = max(44, (usable - gap * 5 - divider) / 7)
            HStack(spacing: divider) {
                twoRowGrid(top: [escKey, tabKey, ctrlKey, lineStart],
                           bottom: [ctrlCKey, pasteKey, clearKey, lineEnd],
                           spacing: gap)
                    .frame(width: keyWidth * 4 + gap * 3)
                dPadBlock(spacing: gap)
                    .frame(width: keyWidth * 3 + gap * 2)
            }
            .frame(maxWidth: .infinity)

        case .compact:
            // iPhone: Left 3 cols + 8pt divider + Right 3 cols D-Pad
            HStack(spacing: 8) {
                twoRowGrid(top: [escKey, tabKey, ctrlKey],
                           bottom: [ctrlCKey, pasteKey, clearKey],
                           spacing: 5)
                dPadBlock(spacing: 5)
            }
        }
    }

    private func dPadBlock(spacing: CGFloat) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: spacing) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                keyButton(SSHKeySpec("↑", style: .arrow, repeats: true, action: .arrowUp))
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: spacing) {
                keyButton(SSHKeySpec("←", style: .arrow, repeats: true, action: .arrowLeft))
                keyButton(SSHKeySpec("↓", style: .arrow, repeats: true, action: .arrowDown))
                keyButton(SSHKeySpec("→", style: .arrow, repeats: true, action: .arrowRight))
            }
        }
    }

    private func twoRowGrid(top: [SSHKeySpec], bottom: [SSHKeySpec], spacing: CGFloat, maxWidth: CGFloat = .infinity) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: spacing) {
                ForEach(top) { spec in keyButton(spec) }
            }
            HStack(spacing: spacing) {
                ForEach(bottom) { spec in keyButton(spec) }
            }
        }
        .frame(maxWidth: maxWidth)
        .frame(maxWidth: .infinity)
    }

    private func keyButton(_ spec: SSHKeySpec, compact: Bool = false) -> some View {
        SSHKeyCapButton(
            spec: spec,
            compact: compact,
            font: keyFont(for: spec.style, compact: compact),
            labelColor: labelColor(for: spec.style),
            subtitleColor: subtitleColor(for: spec.style),
            backgroundColor: backgroundColor(for: spec.style),
            borderColor: borderColor(for: spec.style),
            onTap: { controller.perform(spec.action) },
            onRepeatTick: { controller.perform(spec.action, fromRepeat: true) }
        )
    }

    // MARK: Key Tables (focused 3-page layout)

    private func clearQuickKey(platform: SSHKeyPlatform) -> SSHKeySpec {
        switch platform {
        case .mac: SSHKeySpec("⌘K", subtitle: "清屏", action: .clearMac)
        case .windows: SSHKeySpec("cls", subtitle: "清屏", action: .bytes(Array("cls\r".utf8)))
        case .linux: SSHKeySpec("^L", subtitle: "清屏", action: .bytes([0x0c]))
        }
    }

    private func lineStartKey(platform: SSHKeyPlatform) -> SSHKeySpec {
        switch platform {
        case .mac: SSHKeySpec("⌘←", subtitle: "行首", action: .bytes([0x01]))
        case .windows: SSHKeySpec("Home", subtitle: "行首", action: .home)
        case .linux: SSHKeySpec("^A", subtitle: "行首", action: .bytes([0x01]))
        }
    }

    private func lineEndKey(platform: SSHKeyPlatform) -> SSHKeySpec {
        switch platform {
        case .mac: SSHKeySpec("⌘→", subtitle: "行尾", action: .bytes([0x05]))
        case .windows: SSHKeySpec("End", subtitle: "行尾", action: .end)
        case .linux: SSHKeySpec("^E", subtitle: "行尾", action: .bytes([0x05]))
        }
    }

    private func deleteLineKey(platform: SSHKeyPlatform) -> SSHKeySpec {
        switch platform {
        case .mac: SSHKeySpec("⌘⌫", subtitle: "删整行", action: .bytes([0x15]))
        case .windows: SSHKeySpec("清行", subtitle: "删整行", action: .escape)
        case .linux: SSHKeySpec("^U", subtitle: "删整行", action: .bytes([0x15]))
        }
    }

    private func symbolRows(platform: SSHKeyPlatform, wide: Bool) -> ([SSHKeySpec], [SSHKeySpec]) {
        let topChars: [String]
        let bottomChars: [String]
        if platform == .windows {
            topChars = ["\\", ":", "-", "_", "|", ">", "/"] + (wide ? ["<"] : [])
            bottomChars = ["%", "[", "]", "{", "}", "$", ";"] + (wide ? ["\""] : [])
        } else {
            topChars = ["/", "~", "-", "_", "|", ">", "<"] + (wide ? ["&"] : [])
            bottomChars = ["\\", "[", "]", "{", "}", "`", "$"] + (wide ? ["*"] : [])
        }
        return (
            topChars.map { SSHKeySpec($0, style: .symbol, action: .text($0)) },
            bottomChars.map { SSHKeySpec($0, style: .symbol, action: .text($0)) }
        )
    }

    private func moreRows(platform: SSHKeyPlatform) -> ([SSHKeySpec], [SSHKeySpec]) {
        let altKey = SSHKeySpec(platform.altLabel, subtitle: modifierSubtitle(controller.altMode),
                                style: modifierStyle(controller.altMode), action: .toggleAlt)
        let copyKey = SSHKeySpec(platform == .mac ? "⌘C" : "复制", subtitle: platform == .mac ? "复制" : "当前屏", action: .copy)
        let scrollKey = SSHKeySpec(
            controller.scrollMode ? "滑屏中" : "滑屏",
            subtitle: controller.scrollMode ? "手势翻历史" : "翻历史",
            style: controller.scrollMode ? .activeToggle : .normal,
            id: "scroll-mode",
            action: .toggleScrollMode
        )
        let top = [
            lineStartKey(platform: platform),
            lineEndKey(platform: platform),
            deleteLineKey(platform: platform),
            copyKey,
            SSHKeySpec("PgUp", subtitle: "上翻页", action: .bytes(EscapeSequences.cmdPageUp))
        ]
        let bottom = [
            altKey,
            SSHKeySpec("^R", subtitle: "搜历史", action: .bytes([0x12])),
            SSHKeySpec("↵", subtitle: "回车", action: .bytes(EscapeSequences.cmdRet)),
            scrollKey,
            SSHKeySpec("PgDn", subtitle: "下翻页", action: .bytes(EscapeSequences.cmdPageDown))
        ]
        return (top, bottom)
    }

    // MARK: Keycap Styling

    private func modifierStyle(_ state: SSHModifierState) -> SSHKeyStyle {
        switch state {
        case .off: .normal
        case .once: .modifierOnce
        case .locked: .modifierLocked
        }
    }

    private func modifierSubtitle(_ state: SSHModifierState) -> String {
        switch state {
        case .off: "组合键"
        case .once: "一次"
        case .locked: "已锁定"
        }
    }

    private func keyFont(for style: SSHKeyStyle, compact: Bool) -> Font {
        switch style {
        case .symbol: .system(size: compact ? 15 : 17.5, weight: .semibold, design: .monospaced)
        case .arrow: .system(size: compact ? 16 : 19, weight: .semibold)
        default: .system(size: compact ? 12.5 : 13.5, weight: .semibold)
        }
    }

    private func backgroundColor(for style: SSHKeyStyle) -> Color {
        switch style {
        case .normal, .symbol: Color(red: 0.16, green: 0.17, blue: 0.20)
        case .arrow: Color(red: 0.19, green: 0.21, blue: 0.26)
        case .danger: Color(red: 1.0, green: 0.42, blue: 0.39).opacity(0.16)
        case .modifierOnce: Color(red: 0.31, green: 0.61, blue: 1.0).opacity(0.24)
        case .modifierLocked: Color(red: 0.31, green: 0.61, blue: 1.0)
        case .activeToggle: Color(red: 0.30, green: 0.85, blue: 0.55).opacity(0.20)
        }
    }

    private func borderColor(for style: SSHKeyStyle) -> Color {
        switch style {
        case .normal, .symbol: .white.opacity(0.09)
        case .arrow: .white.opacity(0.14)
        case .danger: Color(red: 1.0, green: 0.42, blue: 0.39).opacity(0.32)
        case .modifierOnce: Color(red: 0.31, green: 0.61, blue: 1.0).opacity(0.60)
        case .modifierLocked: Color(red: 0.55, green: 0.77, blue: 1.0)
        case .activeToggle: Color(red: 0.30, green: 0.85, blue: 0.55).opacity(0.50)
        }
    }

    private func labelColor(for style: SSHKeyStyle) -> Color {
        switch style {
        case .danger: Color(red: 1.0, green: 0.74, blue: 0.71)
        case .modifierOnce: Color(red: 0.86, green: 0.93, blue: 1.0)
        case .modifierLocked: Color(red: 0.03, green: 0.08, blue: 0.16)
        case .activeToggle: Color(red: 0.67, green: 0.95, blue: 0.79)
        default: Color(white: 0.96)
        }
    }

    private func subtitleColor(for style: SSHKeyStyle) -> Color {
        switch style {
        case .danger: Color(red: 0.90, green: 0.58, blue: 0.56)
        case .modifierOnce: Color(red: 0.65, green: 0.80, blue: 1.0)
        case .modifierLocked: Color(red: 0.05, green: 0.16, blue: 0.30)
        case .activeToggle: Color(red: 0.55, green: 0.88, blue: 0.70)
        default: Color(white: 0.58)
        }
    }
}

private struct SSHKeyCapButton: View {
    let spec: SSHKeySpec
    let compact: Bool
    let font: Font
    let labelColor: Color
    let subtitleColor: Color
    let backgroundColor: Color
    let borderColor: Color
    let onTap: () -> Void
    let onRepeatTick: () -> Void

    @State private var didRepeat = false

    var body: some View {
        Button {
            if didRepeat {
                didRepeat = false
            } else {
                onTap()
            }
        } label: {
            VStack(spacing: 1) {
                Text(spec.label)
                    .font(font)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !compact, let subtitle = spec.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(labelColor)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
        }
        .buttonStyle(SSHKeyCapButtonStyle(repeats: spec.repeats, didRepeat: $didRepeat, onRepeatTick: onRepeatTick))
        .accessibilityLabel(spec.subtitle.map { "\(spec.label)，\($0)" } ?? spec.label)
    }
}

private struct SSHKeyCapButtonStyle: ButtonStyle {
    let repeats: Bool
    @Binding var didRepeat: Bool
    let onRepeatTick: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, repeats: repeats, didRepeat: $didRepeat, onRepeatTick: onRepeatTick)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let repeats: Bool
        @Binding var didRepeat: Bool
        let onRepeatTick: () -> Void
        @State private var repeatTask: Task<Void, Never>?

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .brightness(configuration.isPressed ? 0.08 : 0)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
                .onChange(of: configuration.isPressed) { _, pressed in
                    guard repeats else { return }
                    repeatTask?.cancel()
                    repeatTask = nil
                    guard pressed else { return }
                    didRepeat = false
                    repeatTask = Task {
                        try? await Task.sleep(for: .milliseconds(360))
                        while !Task.isCancelled {
                            didRepeat = true
                            onRepeatTick()
                            try? await Task.sleep(for: .milliseconds(85))
                        }
                    }
                }
                .onDisappear {
                    repeatTask?.cancel()
                    repeatTask = nil
                }
        }
    }
}
