import AVFoundation
import CoreImage.CIFilterBuiltins
import LocalAuthentication
import SwiftUI
import VisionKit

struct WorkspaceURLPresentation: ViewModifier {
    let store: DeviceStore

    func body(content: Content) -> some View {
        @Bindable var workspace = store.workspace
        content.sheet(isPresented: $workspace.presentInSheet) {
            NavigationStack {
                WorkspaceView(store: store)
                    .toolbar { Button("完成") { workspace.presentInSheet = false } }
            }
        }
    }
}

struct WorkspaceView: View {
    let store: DeviceStore
    @Environment(\.scenePhase) private var phase
    private var space: Workspace { store.workspace }
    private var transfer: WorkspaceTransfer { space.transfer }
    @State private var name = UIDevice.current.model
    @State private var input = ""
    @State private var applicant: JoinLink?
    @State private var prompt = false
    @State private var invitation = WorkspaceInvitation()
    @State private var showingApproval = false
    @State private var legacy = false
    @State private var scanning = false
    @State private var leave = false
    @State private var approving = false

    var body: some View {
        Form {
            if invitation.notice != nil || invitation.failure != nil || transfer.message != nil || space.error != nil {
                Section {
                    if let notice = invitation.notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                    if let text = invitation.failure ?? transfer.message ?? space.error {
                        Text(text).font(.callout).foregroundStyle(.red)
                    }
                }
            }
            if let roster = space.roster {
                if space.owner && (invitation.busy || applicant != nil || !transfer.reply.isEmpty) {
                    inviteClient
                } else {
                    computers(roster)
                    clients(roster)
                    advanced(roster)
                }
            } else {
                join
            }
        }
        .navigationTitle("设备与授权")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(!store.loaded || approving)
        .onAppear { space.visible = true; space.schedule(store); handleURL() }
        .onDisappear {
            space.visible = false
            space.routedLink = nil
            if !scanning { invitation.cancel(); transfer.clearReply(); transfer.stop() }
        }
        .onChange(of: space.routedLink) { _, _ in handleURL() }
        .onChange(of: space.serviceReady) { _, ready in if ready { handleURL() } }
        .onChange(of: phase == .active ? invitation.approval?.id : nil, initial: true) { _, id in
            showingApproval = id != nil
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                Scanner(found: { value in
                    scanning = false
                    parse(value)
                }, failed: {
                    scanning = false
                    transfer.message = "相机不可用，请粘贴加入链接。"
                })
                .ignoresSafeArea()
                .navigationTitle("扫描加入二维码")
                .toolbar { Button("关闭") { scanning = false } }
            }
        }
        .alert("允许新设备加入工作空间？", isPresented: $showingApproval, presenting: invitation.approval) { request in
            Button("拒绝", role: .cancel) { request.decide(.reject) }
            Button("允许") { request.decide(.allow) }
        } message: { request in
            Text(request.prompt
                 ? "「\(request.name)」将能读取共享电脑的对话，并在获准的电脑上提问和执行任务。"
                 : "「\(request.name)」将获得只读权限，可以查看共享电脑的对话。")
        }
        .alert("退出工作空间？", isPresented: $leave) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { perform { try space.leave(store); invitation.cancel(); transfer.stop() } }
        } message: {
            Text(space.owner
                 ? "本机会删除管理密钥，无法继续管理此工作空间。请先在各电脑管理页解除信任，否则已有客户端仍可访问。独立配对不受影响。"
                 : "本机将删除工作空间密钥和关联的电脑配对。下次需要重新加入。")
        }
    }

    @ViewBuilder private var join: some View {
        if let offer = invitation.offered {
            Section {
                LabeledContent("来自", value: offer.origin.host ?? "")
                LabeledContent("工作空间指纹", value: offer.fingerprint)
                LabeledContent("权限", value: offer.prompt ? "读取和提问（限获准电脑）" : "只读")
                TextField("本机名称", text: $name).disabled(invitation.busy)
                if invitation.busy {
                    HStack { ProgressView(); Text("等待授权，请在管理端查看加入申请…") }
                } else {
                    Button("加入工作空间") { invitation.accept(store: store, name: name) }
                }
                Button("取消", role: .cancel) { invitation.cancel() }
            } header: { Text("工作空间邀请") } footer: { Text("加入后自动同步共享的电脑。请只接受来自自己管理端的邀请。") }
        } else if transfer.request != nil {
            legacyJoin
        } else {
            if !store.devices.isEmpty {
                computers(nil)
                if space.syncing {
                    Section {
                        HStack(spacing: 10) { ProgressView(); Text("正在同步授权…").foregroundStyle(.secondary) }
                    }
                } else {
                    Section {} footer: {
                        Text("用本机邀请其他客户端，需要在配对时勾选「管理这台电脑的授权」。已有配对可在电脑管理页开启远程管理。")
                    }
                }
            }
            Section("接受邀请") {
                if DataScannerViewController.isSupported { scanButton }
                linkField("粘贴管理端的邀请链接")
            }
            Section {
                DisclosureGroup("高级设置", isExpanded: $legacy) {
                    TextField("本机名称", text: $name)
                    Button("生成旧版加入申请") { perform { try transfer.start(name: name) } }
                }
            }
        }
    }

    private var scanButton: some View {
        Button {
            Task {
                if DataScannerViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video),
                   DataScannerViewController.isAvailable { scanning = true }
                else { transfer.message = "相机不可用，请粘贴链接。" }
            }
        } label: { Label("扫描二维码", systemImage: "qrcode.viewfinder") }
    }

    @ViewBuilder private var legacyJoin: some View {
        if let r = transfer.incomingRoster {
            Section("核对管理端的工作空间指纹") {
                Text(r.fingerprint).font(.title2.monospaced().bold())
                ForEach(r.hosts.filter { !$0.removed }) { host in
                    LabeledContent(host.title, value: host.origin.host ?? "")
                }
                Button("指纹一致，加入工作空间") { perform { try transfer.accept(store: store) } }
                Button("取消", role: .cancel) { transfer.stop() }
            }
        } else if let request = transfer.request {
            Section {
                if let image = qr(transfer.link) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .frame(maxWidth: 222).padding(14)
                        .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .accessibilityLabel("加入工作空间二维码")
                }
                LabeledContent("确认码") { Text(request.code).monospaced().bold() }
                copyButton("复制加入链接", transfer.link)
                Button("重新生成") { perform { try transfer.start(name: name) } }
            } header: { Text("请用管理端扫码或粘贴链接") }
            footer: { Text("链接有效期 2 分钟。请保留此页面，核对确认码后在管理端批准。") }
            Section {
                linkField("粘贴管理端返回的确认链接")
            } header: { Text("没有自动收到确认？") }
            footer: { Text("不在同一局域网或网络限制设备互访时，可用确认链接完成加入。") }
            Button("取消申请") { transfer.stop() }
        }
    }

    private func advanced(_ r: SpaceRoster) -> some View {
        Section {
            DisclosureGroup("高级设置", isExpanded: $legacy) {
                LabeledContent("工作空间指纹") { Text(r.fingerprint).monospaced() }
                Button { space.schedule(store, enroll: space.owner) } label: {
                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                }.disabled(space.syncing)
                if space.owner {
                    DisclosureGroup("接收旧版加入申请") {
                        linkField("粘贴新设备的加入链接")
                        if DataScannerViewController.isSupported { scanButton }
                    }.disabled(!space.serviceReady)
                }
                Button("退出工作空间", role: .destructive) { leave = true }
            }
        }
    }

    @ViewBuilder private var inviteClient: some View {
        if applicant != nil || !transfer.reply.isEmpty {
            addClient
        } else if invitation.busy {
            Section {
                if let request = invitation.approval {
                    Button("查看「\(request.name)」的加入申请") { showingApproval = true }
                } else if !invitation.link.isEmpty {
                    if let image = qr(invitation.link) {
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                            .frame(maxWidth: 240).padding(14)
                            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .accessibilityLabel("工作空间邀请二维码")
                    }
                    copyButton("复制邀请链接", invitation.link)
                    Button("取消邀请", role: .cancel) { invitation.cancel() }
                } else {
                    HStack { ProgressView(); Text("正在处理邀请…") }
                }
            } header: { Text(prompt ? "邀请客户端 · 可提问" : "邀请客户端 · 只读") }
            footer: {
                if !invitation.link.isEmpty {
                    Text("分享后请回到此页。新设备申请加入时，核对设备名称和权限后点「允许」。邀请仅限一台设备，2 分钟内有效。")
                }
            }
        }
    }

    private func generateInvite() {
        approving = true
        transfer.message = nil
        Task {
            defer { approving = false }
            do {
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                         localizedReason: "邀请新设备访问工作空间"), space.visible, space.owner else { return }
                invitation.invite(store: store, prompt: prompt)
            } catch { transfer.message = error.localizedDescription }
        }
    }

    @ViewBuilder private var addClient: some View {
        if let join = applicant {
            Section {
                LabeledContent("新设备", value: join.name)
                LabeledContent("确认码") { Text(join.code).monospaced().bold() }
                Toggle("允许提问", isOn: $prompt)
                Button("确认码一致，批准加入") { approve(join) }
                Button("取消", role: .cancel) { applicant = nil }
            } header: { Text("请与新设备核对确认码") }
            footer: { Text("新设备可以读取所有当前和今后共享的电脑。允许提问后，可在已许可的电脑上执行任务。") }
        } else if !transfer.reply.isEmpty {
            Section {
                copyButton("复制确认链接", transfer.reply)
                Button("完成") { transfer.clearReply() }
            } header: { Text("已授权，请在新设备核对指纹") }
            footer: { Text("新设备未自动收到配置时，复制确认链接给它。若未完成加入，请在客户端列表移除该授权。") }
        }
    }

    private func computers(_ roster: SpaceRoster?) -> some View {
        let hosts = (roster?.hosts ?? []).filter { space.owner || !$0.removed }
        return Section("我的电脑") {
            ForEach(hosts) { host in
                let core = store.devices.first { $0.record.credentials.origin == host.origin }
                let os = host.os?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = hostStatus(host, revision: roster?.revision ?? 0)
                NavigationLink {
                    ComputerAccessView(store: store, core: core, host: host)
                } label: {
                    computerRow(space.title(host), os: os?.isEmpty == false ? os : core?.record.os, status: label)
                }
            }
            ForEach(store.devices.filter { device in
                !hosts.contains { $0.origin == device.record.credentials.origin }
            }) { device in
                NavigationLink {
                    ComputerAccessView(store: store, core: device, host: nil)
                } label: {
                    computerRow(device.name, os: device.record.os,
                                status: space.status[device.record.originKey] ?? device.routeLabel ?? "未连接")
                }
            }
        }
    }

    private func computerRow(_ name: String, os: String?, status: String) -> some View {
        HStack {
            WorkspaceDeviceLabel(name: name, kind: .computer(os: os, name: name), computer: true)
            Spacer()
            Text(status).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func hostStatus(_ host: SpaceHost, revision: Int64) -> String {
        if space.paused(host.id) { return "本机已断开" }
        if let confirmed = space.confirmed[host.id], confirmed < revision { return "等待同步" }
        if host.removed { return "已停止共享" }
        if let member = space.roster?.clients.first(where: { $0.key == space.localKey }),
           member.effective(host.id) == .deny { return "禁止访问" }
        if space.status[host.id] == "已同步" { return "已连接" }
        return space.status[host.id] ?? "等待连接"
    }

    private func clients(_ r: SpaceRoster) -> some View {
        Section {
            WorkspaceDeviceLabel(name: space.owner ? "管理端 · 本机" : "管理端",
                                 kind: space.owner ? .current : r.ownerDeviceKind.flatMap(WorkspaceDeviceKind.init(rawValue:)),
                                 owner: true)
            ForEach(r.clients) { member in
                if space.owner {
                    NavigationLink {
                        ClientPermissionsView(store: store, key: member.key)
                    } label: { clientRow(member) }
                } else { clientRow(member) }
            }
            if space.owner {
                Menu {
                    Button("仅允许读取") { prompt = false; generateInvite() }
                    Button("允许提问和执行任务") { prompt = true; generateInvite() }
                } label: {
                    Label("邀请客户端", systemImage: "person.badge.plus")
                }.disabled(!space.serviceReady)
            }
        } header: { Text("我的客户端") }
        footer: {
            if space.owner && !space.serviceReady { Text("连接一台共享电脑后即可邀请。") }
        }
    }

    private func clientRow(_ member: SpaceMember) -> some View {
        let local = space.localKey == member.key
        return HStack {
            WorkspaceDeviceLabel(name: member.name + (local ? " · 本机" : ""),
                                 kind: local ? .current : .client(member.deviceKind, name: member.name))
            Spacer()
            let customized = space.roster?.hosts.contains { host in
                !host.removed && (member.mode(host.id) != .inherit || space.entry(for: member, host: host)?.limit != nil)
            } == true
            Text(customized ? "单独设置" : member.prompt ? "可提问" : "只读")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func copyButton(_ title: String, _ value: String) -> some View {
        Button {
            space.clipboard.copyText(value, privateLink: true)
            copied = value
        } label: {
            Label(copied == value ? "已复制" : title, systemImage: copied == value ? "checkmark" : "doc.on.doc")
        }
    }
    @State private var copied = ""

    private func linkField(_ title: String) -> some View {
        HStack {
            TextField(title, text: $input)
                .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                .onSubmit { parse(input) }
            Button("继续") { parse(input) }.disabled(input.isEmpty).buttonStyle(.borderless)
        }
    }

    private func handleURL() {
        guard let value = space.routedLink else { return }
        if value.hasPrefix(JoinLink.request) && space.owner && !space.serviceReady {
            transfer.message = "请先同步工作空间，连接成功后会自动读取加入链接。"
            space.schedule(store)
            return
        }
        space.routedLink = nil
        parse(value)
    }

    private func parse(_ value: String) {
        perform {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !invitation.busy else { throw OrbitFailure(message: "请先完成当前邀请。") }
            if clean.hasPrefix(SpaceInvite.prefix) {
                guard !space.hasIdentity else { throw OrbitFailure(message: "本机已加入工作空间。") }
                try invitation.prepare(clean)
                transfer.stop()
            } else if space.owner {
                guard space.serviceReady else { throw OrbitFailure(message: "请先同步并让一台电脑信任工作空间。") }
                invitation.cancel()
                applicant = try JoinLink.parse(value)
                prompt = false
            } else {
                try transfer.open(JoinLink.decode(value, prefix: JoinLink.response))
            }
            input = ""
        }
    }

    private func approve(_ join: JoinLink) {
        approving = true
        Task {
            defer { approving = false }
            do {
                let context = LAContext()
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "授权新设备访问工作空间"),
                      applicant?.id == join.id else { return }
                try transfer.approve(join, prompt: prompt, store: store)
                applicant = nil
            } catch { transfer.message = error.localizedDescription }
        }
    }

    private func perform(_ action: () throws -> Void) {
        transfer.message = nil
        space.error = nil
        do { try action() } catch { transfer.message = error.localizedDescription }
    }

    private func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct WorkspaceDeviceIcon: View {
    let kind: WorkspaceDeviceKind?
    var computer = false
    var owner = false
    @ScaledMetric(relativeTo: .body) var size: CGFloat = 22

    var body: some View {
        icon
            .foregroundStyle(Color.primary)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if owner {
                    Image(systemName: "key.fill")
                        .font(.system(size: size * 0.44, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: size * 0.63, height: size * 0.63)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                        .offset(x: size * 0.16, y: size * 0.1)
                }
            }
    }

    @ViewBuilder private var icon: some View {
        switch kind {
        case .mac:
            Image(systemName: "apple.logo").resizable().scaledToFit().frame(height: size * 0.9)
        case .windows:
            Grid(horizontalSpacing: size / 16, verticalSpacing: size / 16) {
                GridRow { Rectangle(); Rectangle() }
                GridRow { Rectangle(); Rectangle() }
            }
            .frame(width: size * 0.82, height: size * 0.82)
            .foregroundStyle(Color(red: 0.03, green: 0.475, blue: 0.91))
        case .linux:
            Image("LinuxMark").renderingMode(.original).resizable().scaledToFit()
        case .iphone:
            Image(systemName: "iphone.gen3").resizable().scaledToFit().frame(height: size * 0.94)
        case .ipad:
            Image(systemName: "ipad.landscape").resizable().scaledToFit()
        case .android:
            androidMark
        case .androidTablet:
            RoundedRectangle(cornerRadius: size * 0.14)
                .strokeBorder(lineWidth: size * 0.075)
                .frame(width: size, height: size * 0.78)
                .overlay { androidMark.frame(width: size * 0.55, height: size * 0.55) }
        case nil:
            Image(systemName: computer ? "desktopcomputer" : "ipad.and.iphone")
                .resizable().scaledToFit().foregroundStyle(Color.secondary)
        }
    }

    private var androidMark: some View {
        Image("AndroidMark").renderingMode(.original).resizable().scaledToFit()
    }
}

private struct WorkspaceDeviceLabel: View {
    let name: String
    let kind: WorkspaceDeviceKind?
    var computer = false
    var owner = false

    var body: some View {
        Label {
            Text(name)
        } icon: {
            WorkspaceDeviceIcon(kind: kind, computer: computer, owner: owner)
        }
        .accessibilityLabel(name.localizedCaseInsensitiveContains(description) ? name : "\(name)，\(description)")
    }

    private var description: String {
        kind?.displayName ?? (computer ? "电脑" : "客户端")
    }
}

extension WorkspaceDeviceKind {
    var displayName: String {
        switch self {
        case .mac: "Mac"
        case .windows: "Windows"
        case .linux: "Linux"
        case .iphone: "iPhone"
        case .ipad: "iPad"
        case .android: "Android 手机"
        case .androidTablet: "Android 平板"
        }
    }
}

#Preview("设备与授权图标") {
    Form {
        Section("我的电脑") {
            WorkspaceDeviceLabel(name: "Mac", kind: .mac, computer: true)
            WorkspaceDeviceLabel(name: "Win", kind: .windows, computer: true)
            WorkspaceDeviceLabel(name: "Ubuntu", kind: .linux, computer: true)
            WorkspaceDeviceLabel(name: "未知电脑", kind: nil, computer: true)
        }
        Section("我的客户端") {
            WorkspaceDeviceLabel(name: "管理端 · 本机", kind: .iphone, owner: true)
            WorkspaceDeviceLabel(name: "iPad", kind: .ipad)
            WorkspaceDeviceLabel(name: "Android 手机", kind: .android)
            WorkspaceDeviceLabel(name: "Android 平板", kind: .androidTablet)
            WorkspaceDeviceLabel(name: "未知客户端", kind: nil)
        }
    }
}

private struct ClientPermissionsView: View {
    let store: DeviceStore
    let key: String
    private var space: Workspace { store.workspace }
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false
    @State private var error: String?

    var body: some View {
        let member = space.roster?.clients.first { $0.key == key }
        Form {
            if let member, space.owner {
                Section {
                    Toggle("允许提问", isOn: Binding(get: { member.prompt }, set: { value in
                        save { try space.setPrompt(member, allowed: value, store: store) }
                    }))
                } header: { Text("默认权限") }
                footer: { Text("关闭后仍可读取项目和对话。单独设置过的电脑保留各自的权限。") }
                Section {
                    ForEach(space.roster?.hosts.filter { !$0.removed } ?? []) { host in
                        accessRow(member, host: host)
                    }
                } header: { Text("电脑访问权限") }
                footer: { Text("选择「跟随默认权限」可清除单独设置。离线电脑收到更新后生效。") }
                if let error {
                    Section {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                }
                Section {
                    Button("移除客户端", role: .destructive) { removing = true }
                }
                .confirmationDialog("移除「\(member.name)」？", isPresented: $removing, titleVisibility: .visible) {
                    Button("移除客户端", role: .destructive) {
                        save {
                            try space.revoke(member, store: store)
                            dismiss()
                        }
                    }
                } message: { Text("移除后将失去已纳入管理的电脑访问权。尚未合并的独立配对不受影响。") }
            }
        }
        .navigationTitle(member?.name ?? "客户端")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func accessRow(_ member: SpaceMember, host: SpaceHost) -> some View {
        let entry = space.entry(for: member, host: host)
        let mode = member.mode(host.id)
        let expected = member.effective(host.id)
        let pending = space.confirmed[host.id] != space.roster?.revision
        let local = entry?.limit == "local"
        let blocked = entry?.limit == "blocked"
        let prior = entry?.limit == "remote"
        let supported = space.upgraded.contains(host.id)
        let selected: HostAccess = prior && !pending ? .read : mode
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(space.title(host))
                Spacer()
                Picker(space.title(host), selection: Binding(get: { selected }, set: { value in
                    save { try space.setAccess(value, member: member, host: host, store: store) }
                })) {
                    ForEach(HostAccess.allCases) { value in
                        Text(value.title).tag(value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .disabled(!supported || blocked)
            }
            Group {
                if !supported {
                    Text("需连接新版 Orbit Core 才能单独设置")
                } else if pending {
                    Text("等待电脑同步")
                } else if blocked {
                    Text("电脑本机已撤销访问")
                } else if expected == .deny {
                    Text("已禁止通过共享访问")
                } else if local {
                    Text("电脑本机限制为只读")
                } else if entry?.id.isEmpty == true {
                    Text("等待客户端连接。已有独立配对将在新版客户端同步时合并。")
                } else if let entry {
                    Text(entry.prompt ? "当前可提问" : "当前只读")
                } else {
                    Text("暂时无法确认实际权限")
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func save(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct ComputerAccessView: View {
    let store: DeviceStore
    let core: Connection?
    let host: SpaceHost?
    private var space: Workspace { store.workspace }
    private var current: SpaceHost? { space.roster?.hosts.first { $0.id == host?.id } }
    @State private var entries = [AccessEntry]()
    @State private var busy = false
    @State private var error: String?
    @State private var removing: AccessEntry?
    @State private var stopSharing = false

    var body: some View {
        Form {
            if let current {
                Section {
                    if space.owner {
                        Toggle("共享给客户端", isOn: Binding(get: { !current.removed }, set: { share in
                            if share { setShared(current, true) } else { stopSharing = true }
                        }))
                    } else if space.paused(current.id) {
                        Button("重新连接") {
                            do { try space.pause(current.id, paused: false, store: store) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    LabeledContent("同步状态", value: space.status[current.id] ?? "等待同步")
                }
                .confirmationDialog("停止共享「\(space.title(current))」？", isPresented: $stopSharing, titleVisibility: .visible) {
                    Button("停止共享", role: .destructive) { setShared(current, false) }
                } message: { Text("已纳入管理的客户端将在同步后断开，保留管理端连接。") }
            }
            if let core {
                Section("本机") {
                    LabeledContent("通讯方式", value: core.policy.title)
                    if let mode = core.hostInfo["mode"] {
                        LabeledContent("访问权限", value: mode == "prompt" ? "可提问" : "只读")
                    }
                }
                if busy {
                    Section {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.clear)
                }
                if !entries.isEmpty { independentDevices }
                if !busy && host == nil && core.hostInfo["manageAccess"] == nil {
                    Section {} footer: {
                        Text("仅本机连接。如需管理普通配对，请在电脑上为本机开启远程管理。")
                    }
                }
            }
            if let error {
                Section {
                    Text(error).font(.callout).foregroundStyle(.red)
                    Button("重新读取") { Task { await update() } }
                }
            }
        }
        .navigationTitle(core?.name ?? current.map { space.title($0) } ?? "电脑")
        .navigationBarTitleDisplayMode(.inline)
        .task { await update() }
        .refreshable { await update() }
    }

    private func setShared(_ host: SpaceHost, _ value: Bool) {
        do { try space.setShared(host, shared: value, store: store) }
        catch { self.error = error.localizedDescription }
    }

    private var independentDevices: some View {
        Section {
            ForEach(entries) { entry in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                        if !entry.protected {
                            Text(entry.prompt ? "允许提问" : "只读")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if entry.protected {
                        Text("管理端").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Toggle("允许\(entry.name)提问", isOn: Binding(
                            get: { entry.prompt },
                            set: { value in Task { await update(["id": entry.id, "allow": value]) } }
                        )).labelsHidden().disabled(!entry.prompt && !entry.canAllow)
                        Button("撤销", role: .destructive) { removing = entry }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                            .padding(.leading, 4)
                    }
                }
            }
        } header: { Text("其他设备") }
        footer: { Text("开关只控制这台电脑的提问权限。已加入的普通客户端连接后会自动合并，其他独立设备可通过邀请加入。") }
        .disabled(busy)
        .confirmationDialog("撤销访问？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { entry in
            Button("撤销「\(entry.name)」的访问", role: .destructive) {
                Task { await update(["id": entry.id, "revoke": true]) }
            }
        }
    }

    private func update(_ body: [String: Any]? = nil) async {
        guard !busy, let core else { return }
        busy = true
        defer { busy = false }
        do {
            if body == nil {
                let info = try await core.refreshHost(force: true)
                error = nil
                guard info["manageAccess"] == "1" else { entries = []; return }
            } else {
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason: "修改「\(core.name)」的设备授权") else { return }
            }
            let result: [AccessEntry] = try await core.request("v1/access", body)
            entries = result.filter { !$0.current && (!$0.workspace || !space.owner || host == nil) }
                .sorted { $0.name < $1.name }
            error = nil
        } catch {
            if Task.isCancelled { return }
            entries = []
            self.error = error.localizedDescription
        }
    }
}
