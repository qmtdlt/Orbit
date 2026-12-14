import Observation
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardView: View {
    let clipboard: SharedClipboard
    var insertReason: String? = nil
    var onInsert: (() -> Void)? = nil

    @State private var selecting = false
    @State private var export: ClipboardExport?
    @State private var transfer: Task<Void, Never>?
    @State private var result: String?
    @State private var editingMember: SharedClipboard.Member?

    var body: some View {
        Group {
            if clipboard.localKey.isEmpty {
                ContentUnavailableView(
                    "请先加入工作空间",
                    systemImage: "doc.on.clipboard",
                    description: Text("在「设置 → 设备与授权」加入工作空间后，即可在可信设备间直连共享剪贴板。")
                )
            } else {
                Form {
                    if clipboard.enabled {
                        currentItemSection
                        quickShareSection
                    }
                    if let notice = clipboard.notice {
                        Section {
                            Label(notice, systemImage: "info.circle")
                                .foregroundStyle(.secondary)
                                .font(.footnote)
                        }
                    }
                    peersSection
                }
            }
        }
        .navigationTitle("共享剪贴板")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $editingMember) { member in
            ClipPeerDetailView(clipboard: clipboard, member: member)
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { selection in
            do { clipboard.publishFile(try selection.get()) }
            catch where (error as NSError).code == NSUserCancelledError { return }
            catch { clipboard.notice = error.localizedDescription }
        }
        .sheet(item: $export) { selection in ClipSavePicker(file: selection.file) }
        .onDisappear { transfer?.cancel() }
        .onChange(of: clipboard.current?.id) { _, _ in result = nil }
    }

    private var currentItemSection: some View {
        Section {
            if clipboard.capturing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取本机内容…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else if let item = clipboard.current {
                let remote = item.source != clipboard.localKey
                let offline = remote && clipboard.online[item.source] == nil
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 11) {
                        clipThumbnail(item: item, preview: remote ? clipboard.preview : nil, size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: cardTitle(item, remote: remote))
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(verbatim: "\(clipboard.source(item)) · \(item.bytes)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if clipboard.progress == nil {
                            Button(role: .destructive) { clipboard.clear() } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("清空共享剪贴板")
                        }
                    }

                    if remote, item.kind == .text, let preview = clipboard.preview,
                       let value = String(data: preview, encoding: .utf8), !value.isEmpty {
                        Text(verbatim: value)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Color(uiColor: .tertiarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if item.tooLarge {
                        Label("超过 1 GiB，无法取用。", systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else if offline {
                        Label("来源设备离线，请在来源设备上打开 Orbit。", systemImage: "wifi.slash")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    } else if let progress = clipboard.progress {
                        HStack(spacing: 10) {
                            ProgressView("正在取用", value: progress)
                            if transfer != nil {
                                Button("取消") { transfer?.cancel() }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    } else if remote {
                        if let previewError = clipboard.previewError {
                            Text(previewError).font(.footnote).foregroundStyle(.secondary)
                        }
                        if onInsert != nil, let insertReason {
                            Text("\(insertReason)，仍可保存到本机。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        VStack(spacing: 8) {
                            if let onInsert, insertReason == nil {
                                Button(action: onInsert) {
                                    Text(item.kind == .text ? "插入输入框" : "添加到对话")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.regular)
                            }
                            HStack(spacing: 8) {
                                if item.kind != .file && item.size <= 20 << 20 {
                                    Button { take(item, save: false) } label: {
                                        Label("复制到本机", systemImage: "doc.on.doc")
                                            .font(.subheadline.weight(.medium))
                                            .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.regular)
                                }
                                Button { take(item, save: true) } label: {
                                    Label("存到文件", systemImage: "folder")
                                        .font(.subheadline.weight(.medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.regular)
                            }
                        }
                    } else {
                        Text(clipboard.online.isEmpty ? "等待共享设备连接，请确认双方已互选并打开 Orbit。" : "已连接的设备可以预览或取用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let result {
                        Text(result).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                .task(id: clipboard.connectionID(for: item)) {
                    if remote && !offline { await clipboard.loadPreview(for: item) }
                }
                .id(item.id)
            } else {
                HStack(spacing: 11) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("暂无共享内容")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("在已选设备上复制文字、图片或文件后会自动显示")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 6)
            }
        } header: {
            Text("最新内容")
        }
    }

    private var quickShareSection: some View {
        Section {
            HStack(spacing: 10) {
                PasteButton(supportedContentTypes: [.image, .text, .url, .data]) { providers in
                    clipboard.publishPaste(providers)
                }
                .controlSize(.regular)
                .accessibilityHint("将粘贴的内容共享给已开启的设备")

                Button { selecting = true } label: {
                    Label("选择文件", systemImage: "folder")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(.vertical, 2)
        } header: {
            Text("从本机共享")
        } footer: {
            Text("在 Orbit 内点复制会自动共享。在其他 App 复制后，点这里的“粘贴”才会共享。")
        }
    }

    private var peersSection: some View {
        Section {
            if clipboard.members.isEmpty {
                Text("在「设备与授权」邀请其他客户端后，即可选择共享设备。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(clipboard.members) { member in
                    ClipPeerRow(clipboard: clipboard, member: member) {
                        editingMember = member
                    }
                }
            }
        } header: {
            HStack {
                Text("共享设备")
                Spacer()
                if clipboard.enabled {
                    Text(clipboard.online.isEmpty ? "等待连接" : "\(clipboard.online.count) 台在线")
                        .font(.caption)
                        .foregroundStyle(clipboard.online.isEmpty ? Color.secondary : Color.green)
                }
            }
            .textCase(nil)
        } footer: {
            Text("双方开启对方并打开 Orbit 后互通。点设备可设置通讯方式和地址。仅与可信设备共享，密码等敏感内容也可能被读取。")
        }
    }

    private func cardTitle(_ item: ClipItem, remote: Bool) -> String {
        if item.kind == .text {
            return remote ? "来自 \(clipboard.source(item)) 的文字" : "本机文字"
        }
        return item.title
    }

    private func take(_ item: ClipItem, save: Bool) {
        guard transfer == nil else { return }
        result = nil
        transfer = Task {
            defer { transfer = nil }
            do {
                let file = try await clipboard.download(item)
                try Task.checkCancellation()
                if save { export = ClipboardExport(file: file) }
                else {
                    try clipboard.copyToPasteboard(item, file: file)
                    result = "已复制到本机剪贴板"
                }
            } catch is CancellationError {
                if !Task.isCancelled && clipboard.current == item { result = "取用已中断，请重试。" }
            } catch { result = error.localizedDescription }
        }
    }
}

@ViewBuilder private func clipThumbnail(item: ClipItem, preview: Data?, size: CGFloat, tint: Color = .accentColor) -> some View {
    if item.kind == .image, let preview, let image = UIImage(data: preview) {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
            }
    } else {
        let symbol = item.kind == .image ? "photo" : item.kind == .file ? "doc" : "doc.text"
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}

struct ClipboardExport: Identifiable {
    let id = UUID()
    let file: ClipFile
}

private struct ClipSavePicker: UIViewControllerRepresentable {
    let file: ClipFile
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [file.url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

private struct ClipPeerRow: View {
    let clipboard: SharedClipboard
    let member: SharedClipboard.Member
    let openDetail: () -> Void

    private var config: ClipPeer? { clipboard.selected[member.id] }
    private var needsConfirm: Bool { config?.needsConfirmation == true }
    private var active: Binding<Bool> {
        Binding(get: { config != nil && !needsConfirm }, set: { enabled in
            if enabled, needsConfirm {
                openDetail()
                return
            }
            clipboard.set(enabled ? ClipPeer() : nil, for: member.id)
        })
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: openDetail) {
                HStack(spacing: 11) {
                    WorkspaceDeviceIcon(kind: member.deviceKind, owner: member.isOwner)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: member.name)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        statusSubtitle
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: active)
                .labelsHidden()
                .accessibilityLabel("与 \(member.name) 共享剪贴板")
        }
    }

    @ViewBuilder private var statusSubtitle: some View {
        if needsConfirm {
            HStack(spacing: 5) {
                Circle().fill(.orange).frame(width: 6, height: 6)
                Text("已暂停 · 请确认连接方式").lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.orange)
        } else if let config {
            let route = clipboard.online[member.id]
            HStack(spacing: 5) {
                Circle()
                    .fill(route != nil ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 6, height: 6)
                Text(verbatim: "\(route.map { "在线 · \($0)" } ?? "等待连接") · \(config.policy.title)")
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
            Text("未开启")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ClipPeerDetailView: View {
    let clipboard: SharedClipboard
    let member: SharedClipboard.Member
    @State private var draftPolicy: ConnectionPolicy = .automatic
    @State private var address = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var config: ClipPeer? { clipboard.selected[member.id] }
    private var needsConfirm: Bool { config?.needsConfirmation == true }
    private var active: Bool { config != nil && !needsConfirm }

    var body: some View {
        Form {
            Section {
                if needsConfirm {
                    Label("连接方式需要重新确认，共享已暂停。", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else {
                    Toggle("允许与此设备共享", isOn: Binding(get: { active }, set: { enabled in
                        clipboard.set(enabled ? ClipPeer(policy: draftPolicy, address: address.trimmingCharacters(in: .whitespacesAndNewlines)) : nil, for: member.id)
                    }))
                    if active {
                        let status = clipboard.online[member.id].map { "在线 · \($0)" } ?? "等待连接"
                        LabeledContent("当前状态") {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(clipboard.online[member.id] != nil ? Color.green : Color.secondary.opacity(0.5))
                                    .frame(width: 7, height: 7)
                                Text(status)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if active || needsConfirm {
                Section {
                    Picker("连接方式", selection: Binding(get: {
                        active ? (config?.policy ?? draftPolicy) : draftPolicy
                    }, set: { nextPolicy in
                        draftPolicy = nextPolicy
                        if active, var next = config {
                            next.policy = nextPolicy
                            clipboard.set(next, for: member.id)
                        }
                    })) {
                        ForEach(ConnectionPolicy.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("通讯方式")
                } footer: {
                    Text("智能选择优先使用局域网。固定模式仅使用指定网络。")
                }

                Section {
                    TextField(draftPolicy == .tailscaleOnly ? "100.x.x.x" : "自动发现，或填写 IPv4", text: $address)
                        .keyboardType(.decimalPad)
                        .autocorrectionDisabled()
                    if active && address.trimmingCharacters(in: .whitespacesAndNewlines) != (config?.address ?? "") {
                        Button("保存地址") { saveAddress() }
                    }
                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("对方地址")
                } footer: {
                    Group {
                        switch active ? (config?.policy ?? draftPolicy) : draftPolicy {
                        case .automatic:
                            Text("优先使用局域网。跨网时双方开启 Tailscale，任意一端填写对方的 Tailscale IPv4 地址即可。")
                        case .lanOnly:
                            Text("仅在同一局域网内自动发现，也可填写对方的局域网 IPv4 地址。")
                        case .tailscaleOnly:
                            Text("双方开启 Tailscale，任意一端填写对方的 Tailscale IPv4 地址即可。")
                        }
                    }
                }

                if needsConfirm {
                    Section {
                        Button("确认并恢复共享") { confirmAndRestore() }
                        Button("清除已保存的设置", role: .destructive) {
                            clipboard.set(nil, for: member.id)
                            dismiss()
                        }
                    }
                }
            }
        }
        .navigationTitle(member.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { syncDraft() }
        .onChange(of: config) { _, _ in syncDraft() }
    }

    private func syncDraft() {
        if let config {
            draftPolicy = config.policy
            address = config.address
        }
        error = nil
    }

    private func validatedAddress() -> String? {
        let ip = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ip.isEmpty || ClipPeer.isTailnet(ip) || LANDiscovery.localURL(address: ip, port: ClipTransport.port) != nil else {
            error = "请填写同一局域网或 Tailscale 的 IPv4 地址。"
            return nil
        }
        return ip
    }

    private func saveAddress() {
        guard let ip = validatedAddress(), var next = config else { return }
        next.address = ip
        clipboard.set(next, for: member.id)
        address = ip
        error = nil
    }

    private func confirmAndRestore() {
        guard let ip = validatedAddress() else { return }
        clipboard.set(ClipPeer(policy: draftPolicy, address: ip), for: member.id)
        error = nil
    }
}

// Keep UTF-16 offsets together with the exact text the editor reported.
// Canonically equivalent strings can have different offsets.
struct ClipboardSelection: Equatable {
    private let text: String
    private let offsets: NSRange

    init?(text: String, start: Int, end: Int) {
        guard start >= 0, start <= end, end <= text.utf16.count else { return nil }
        let offsets = NSRange(location: start, length: end - start)
        guard Range(offsets, in: text) != nil else { return nil }
        self.text = text
        self.offsets = offsets
    }

    func range(in draft: String) -> Range<String.Index>? {
        guard text.utf8.elementsEqual(draft.utf8) else { return nil }
        return Range(offsets, in: draft)
    }
}

private final class ClipCursor: NSObject {
    var selection: ClipboardSelection?
}

fileprivate extension UIResponder {
    @objc func orbitCaptureClipCursor(_ cursor: ClipCursor) {
        guard isFirstResponder, let input = self as? UITextInput, input.markedTextRange == nil,
              let selection = input.selectedTextRange,
              let document = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
              let text = input.text(in: document) else { return }
        let start = input.offset(from: input.beginningOfDocument, to: selection.start)
        let end = input.offset(from: input.beginningOfDocument, to: selection.end)
        cursor.selection = ClipboardSelection(text: text, start: start, end: end)
    }
}

@MainActor @Observable final class ClipboardDraftModel {
    var revealedID: String?
    var work: Task<Void, Never>?
    var selectedRange: ClipboardSelection?
    var insertedDraft: String?
    var export: ClipboardExport?
    var error: String?

    func activeItem(chat: Chat, clipboard: SharedClipboard, phase: ScenePhase,
                    focused: Bool, creating: Bool) -> ClipItem? {
        guard phase == .active, focused, let item = clipboard.remote else { return nil }
        if work != nil { return revealedID == item.id ? item : nil }
        guard chat.editingQueueID == nil, !chat.loadingAttachment, clipboard.progress == nil else { return nil }
        guard clipboard.canSuggest(item, alreadyVisible: revealedID == item.id) else { return nil }
        guard problem(item, chat: chat, clipboard: clipboard, creating: creating) == nil else { return nil }
        return item
    }

    private func maximum(_ key: String, _ limit: Int, chat: Chat) -> Int {
        guard let value = chat.core.hostInfo[key].flatMap(Int.init), value > 0 else { return limit }
        return min(limit, value)
    }

    func problem(_ item: ClipItem, chat: Chat, clipboard: SharedClipboard,
                 creating: Bool, selection: ClipboardSelection? = nil) -> String? {
        if item.tooLarge { return "超过 1 GiB，无法取用" }
        if creating { return "正在创建会话，完成后即可添加" }
        if item.kind == .text {
            let limit = maximum("chatTextBytes", 32 << 10, chat: chat)
            let draft = chat.draft
            let replaced = (selection ?? selectedRange)?.range(in: draft).map { draft[$0].utf8.count } ?? 0
            if draft.utf8.count - replaced + item.size > limit { return "文字合计最多 \(limit / 1024) KiB" }
        } else {
            if !chat.core.chatDelivery || (item.kind == .file && !chat.core.chatFiles) { return "当前电脑不支持此附件" }
            let maxImage = maximum("chatImageBytes", 8 << 20, chat: chat)
            if item.kind == .image && item.size > maxImage { return "单张图片最多 \(maxImage >> 20) MiB" }
            let maxCount = maximum("chatAttachmentCount", chat.core.multiImage ? 9 : 1, chat: chat)
            if chat.images.count + chat.files.count >= maxCount { return "每条消息最多 \(maxCount) 个附件" }
            let maxBytes = maximum("chatAttachmentBytes", 20 << 20, chat: chat)
            let total = chat.images.reduce(0) { $0 + $1.data.count } + chat.files.reduce(0) { $0 + $1.data.count }
            if total + item.size > maxBytes { return "附件合计最多 \(maxBytes >> 20) MiB" }
            if chat.draft.split(whereSeparator: \.isWhitespace).first == "/goal" { return "目标只支持文字" }
        }
        if clipboard.online[item.source] == nil { return "来源设备离线" }
        return nil
    }

    func cursor(chat: Chat, focused: Bool, allowAnyKind: Bool = false, clipboard: SharedClipboard) -> ClipboardSelection? {
        guard focused, !chat.draft.isEmpty, allowAnyKind || clipboard.remote?.kind == .text else { return nil }
        let value = ClipCursor()
        UIApplication.shared.sendAction(#selector(UIResponder.orbitCaptureClipCursor(_:)), to: nil, from: value, for: nil)
        guard let selection = value.selection, selection.range(in: chat.draft) != nil else { return nil }
        return selection
    }

    func resetForChat() {
        work?.cancel()
        revealedID = nil
        error = nil
        selectedRange = nil
        insertedDraft = nil
    }

    func cancel() {
        work?.cancel()
    }

    func endSuggestion(_ id: String) {
        if revealedID == id { revealedID = nil }
    }

    func take(_ item: ClipItem, chat: Chat, clipboard: SharedClipboard,
              creating: Bool, phase: ScenePhase, focused: Bool, fromSheet: Bool = false,
              onFocus: @escaping () -> Void) {
        guard work == nil, !chat.loadingAttachment,
              clipboard.progress == nil, chat.editingQueueID == nil else { return }
        let original = chat.draft
        let liveCursor = cursor(chat: chat, focused: focused, allowAnyKind: true, clipboard: clipboard)
        let captured = liveCursor ?? (selectedRange?.range(in: original) != nil ? selectedRange : nil)
        func report(_ message: String) {
            if fromSheet || revealedID != item.id || !clipboard.canSuggest(item, alreadyVisible: true) {
                chat.notice = message
            } else { self.error = message }
        }
        if item.kind == .text, !fromSheet, !original.isEmpty, captured == nil {
            report("请先在输入框中确认光标位置，再插入文字")
            return
        }
        if let reason = problem(item, chat: chat, clipboard: clipboard, creating: creating, selection: captured) {
            report(reason)
            return
        }
        let target = chat
        error = nil
        target.loadingAttachment = true
        work = Task {
            defer { target.loadingAttachment = false; work = nil }
            do {
                let file = try await clipboard.download(item)
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: file.url) }.value
                try Task.checkCancellation()
                guard item == clipboard.current, target.core.isPaired, target.editingQueueID == nil, phase == .active else { return }
                if let reason = problem(item, chat: target, clipboard: clipboard, creating: creating, selection: captured) {
                    report(reason); return
                }
                switch item.kind {
                case .text:
                    if !fromSheet {
                        let currentCursor = cursor(chat: target, focused: focused, allowAnyKind: true, clipboard: clipboard)
                        guard original.utf8.elementsEqual(target.draft.utf8), original.isEmpty || captured == (currentCursor ?? captured) else {
                            report("草稿或光标已变化，请重新插入"); return
                        }
                    } else if !original.utf8.elementsEqual(target.draft.utf8) {
                        report("草稿已变化，请重新插入"); return
                    }
                    guard let value = String(data: data, encoding: .utf8), ClipItem.validText(value) else {
                        report("内容无效或包含授权信息"); return
                    }
                    let selection = captured?.range(in: original) ?? original.endIndex..<original.endIndex
                    let start = selection.lowerBound.utf16Offset(in: original)
                    let updated = original.replacingCharacters(in: selection, with: value)
                    guard updated.utf8.count <= maximum("chatTextBytes", 32 << 10, chat: target) else {
                        report("插入后文字超出限制")
                        return
                    }
                    if updated != original { insertedDraft = updated }
                    target.draft = updated
                    let caret = start + value.utf16.count
                    selectedRange = ClipboardSelection(text: updated, start: caret, end: caret)
                case .image:
                    try SharedClipboard.checkImage(data)
                    if let image = try? DraftImage(queued: data) { target.images.append(image) }
                    else {
                        let image = try DraftImage(data)
                        let existing = target.images.reduce(0) { $0 + $1.data.count } + target.files.reduce(0) { $0 + $1.data.count }
                        guard image.data.count <= maximum("chatImageBytes", 8 << 20, chat: target),
                              existing + image.data.count <= maximum("chatAttachmentBytes", 20 << 20, chat: target) else {
                            report("图片转换后超出附件限制"); return
                        }
                        target.images.append(image)
                    }
                case .file: target.files.append(DraftFile(name: item.name, data: data))
                case .clear: return
                }
                endSuggestion(item.id)
                onFocus()
            } catch is CancellationError {
                if !Task.isCancelled && item == clipboard.current { report("取用已中断，请重试。") }
            } catch { report(error.localizedDescription) }
        }
    }
}

struct ClipboardSuggestionPill: View {
    let chat: Chat
    let clipboard: SharedClipboard
    @Bindable var model: ClipboardDraftModel
    let accent: Color
    let focused: Bool
    let creating: Bool
    let onFocus: () -> Void
    @Environment(\.scenePhase) private var phase

    private var item: ClipItem? {
        model.activeItem(chat: chat, clipboard: clipboard, phase: phase, focused: focused, creating: creating)
    }

    private func inlineText(_ item: ClipItem) -> String {
        if item.kind == .text {
            if let preview = clipboard.preview, let value = String(data: preview, encoding: .utf8) {
                let compact = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return compact.isEmpty ? "共享文字" : compact
            }
            return clipboard.previewError != nil ? "共享文字" : "正在加载预览…"
        }
        return item.title
    }

    var body: some View {
        Group {
            if let item {
                let detail = model.error ?? clipboard.previewError
                HStack(spacing: 4) {
                    Button {
                        model.take(item, chat: chat, clipboard: clipboard, creating: creating,
                                   phase: phase, focused: focused, onFocus: onFocus)
                    } label: {
                        HStack(spacing: 9) {
                            clipThumbnail(item: item, preview: clipboard.preview, size: 36, tint: accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: inlineText(item))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(verbatim: detail ?? "来自 \(clipboard.source(item)) · \(item.bytes)")
                                    .font(.caption)
                                    .foregroundStyle(detail != nil ? Color.red : Color.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if model.work != nil {
                                ProgressView().controlSize(.small)
                                    .padding(.horizontal, 6)
                            } else {
                                Text(item.kind == .text ? "插入" : "添加")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(accent.opacity(0.14), in: Capsule())
                            }
                        }
                        .padding(.vertical, 5)
                        .padding(.leading, 6)
                        .padding(.trailing, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.work != nil || chat.loadingAttachment || clipboard.progress != nil)

                    Button {
                        model.cancel()
                        model.endSuggestion(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收起共享剪贴板")
                }
                .padding(.trailing, 4)
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
                .padding(.bottom, 6)
                .id(item.id)
                .task(id: item.id) {
                    let remaining = clipboard.claimSuggestion(item)
                    guard remaining > 0 else { return }
                    model.revealedID = item.id
                    do { try await Task.sleep(for: .milliseconds(remaining)) }
                    catch { return }
                    if model.work == nil { model.endSuggestion(item.id) }
                }
                .onDisappear { model.endSuggestion(item.id) }
                .task(id: clipboard.connectionID(for: item)) { await clipboard.loadPreview(for: item) }
            }
        }
        .sheet(item: $model.export) { selection in ClipSavePicker(file: selection.file) }
        .onChange(of: clipboard.latest?.id) { _, _ in model.error = nil }
    }
}

struct ClipboardComposer: View {
    @Bindable var chat: Chat
    let clipboard: SharedClipboard
    @Bindable var model: ClipboardDraftModel
    let focus: FocusState<Bool>.Binding
    let compact: Bool

    @available(iOS 18.0, *)
    private var selection: Binding<TextSelection?> {
        Binding(get: {
            guard let range = model.selectedRange?.range(in: chat.draft) else { return nil }
            return TextSelection(range: range)
        }, set: { value in
            // SwiftUI may deliver indices from an earlier edit or the placeholder.
            // Never apply those String.Index values to the current draft.
            model.selectedRange = value == nil ? nil : model.cursor(chat: chat, focused: focus.wrappedValue, clipboard: clipboard)
        })
    }

    @ViewBuilder private func input(_ placeholder: String) -> some View {
        if #available(iOS 18.0, *), clipboard.enabled {
            TextField(placeholder, text: $chat.draft, selection: selection, axis: .vertical)
        } else {
            TextField(placeholder, text: $chat.draft, axis: .vertical)
        }
    }

    var body: some View {
        let suggestion = chat.suggestionText
        ZStack(alignment: .topLeading) {
            if let suggestion {
                (Text(verbatim: suggestion) + Text("  按空格接受").font(.caption))
                    .foregroundStyle(.secondary).lineLimit(6).allowsHitTesting(false).accessibilityHidden(true)
            }
            input(suggestion == nil ? "在 \(chat.core.name) 上工作" : "")
                // Let the editor commit the space before replacing it.
                // A second write inside the binding setter can be lost.
                .onChange(of: chat.draft) { previous, input in
                    // A shared item can itself be a single space.
                    if let insertedDraft = model.insertedDraft {
                        model.insertedDraft = nil
                        if input == insertedDraft { return }
                    }
                    chat.acceptSuggestionOnSpace(previous: previous, input: input)
                }
                .focused(focus)
                .accessibilityIdentifier("compose")
                .accessibilityLabel("消息")
                .accessibilityHint(suggestion.map { "建议：\($0)。按空格接受。" } ?? "")
                .lineLimit(1...(compact ? 3 : 6))
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = true }
        .onChange(of: ObjectIdentifier(chat)) { _, _ in model.resetForChat() }
        .onDisappear { model.cancel() }
    }
}

#Preview("共享剪贴板 · 未加入工作空间") {
    NavigationStack { ClipboardView(clipboard: SharedClipboard()) }
}
