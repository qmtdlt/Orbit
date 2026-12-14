import SwiftUI
import UniformTypeIdentifiers

struct ClipboardView: View {
    let clipboard: SharedClipboard
    @State private var selecting = false
    @State private var export: ClipboardExport?
    @State private var transfer: Task<Void, Never>?
    @State private var result: String?

    var body: some View {
        Form {
            if clipboard.localKey.isEmpty {
                Section {
                    Text("请先在“设置 → 设备与授权”加入工作空间。")
                }
            } else {
                if clipboard.enabled {
                    currentItem
                    Section {
                        Button { clipboard.publishPasteboard() } label: {
                            Label("共享本机剪贴板", systemImage: "doc.on.clipboard")
                        }
                        Button { selecting = true } label: {
                            Label("选择文件共享", systemImage: "folder")
                        }
                    } footer: {
                        Text("Orbit 在前台时检测新复制的内容。系统可能会询问是否允许粘贴。只通知已选设备，取用时才传输内容。")
                    }
                }
                if let notice = clipboard.notice {
                    Section { Text(notice).foregroundStyle(.secondary).font(.callout) }
                }
                Section {
                    if clipboard.members.isEmpty {
                        Text("在“设备与授权”邀请其他客户端后，即可选择共享设备。").foregroundStyle(.secondary)
                    }
                    ForEach(clipboard.members) { member in
                        ClipPeerRow(clipboard: clipboard, member: member)
                    }
                } header: {
                    Text("共享设备")
                } footer: {
                    Text("双方都勾选对方并打开 Orbit 后才能互通。只与可信设备共享，密码等敏感内容也可能被读取。")
                }
            }
        }
        .navigationTitle("共享剪贴板")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { selection in
            do { clipboard.publishFile(try selection.get()) }
            catch where (error as NSError).code == NSUserCancelledError { return }
            catch { clipboard.notice = error.localizedDescription }
        }
        .sheet(item: $export) { selection in ClipSavePicker(file: selection.file) }
        .onDisappear { transfer?.cancel() }
        .onChange(of: clipboard.current?.id) { _, _ in result = nil }
    }

    private var currentItem: some View {
        Section {
            if clipboard.capturing {
                ProgressView("正在读取本机内容")
            } else if let item = clipboard.current {
                let remote = item.source != clipboard.localKey
                let offline = remote && clipboard.online[item.source] == nil
                ClipSummary(item: item, source: clipboard.source(item), preview: clipboard.preview, detail: nil)
                    .task(id: offline) {
                        if remote && !offline { await clipboard.loadPreview(for: item) }
                    }
                    .id(item.id)
                if item.tooLarge {
                    Text("超过 1 GiB，无法取用。").foregroundStyle(.secondary)
                } else if offline {
                    Text("来源设备离线，请在来源设备上打开 Orbit。").foregroundStyle(.secondary)
                } else if let progress = clipboard.progress {
                    ProgressView("正在取用", value: progress)
                    if transfer != nil { Button("取消") { transfer?.cancel() } }
                } else {
                    if item.kind != .file && item.size <= 20 << 20 {
                        Button("复制到本机剪贴板") { take(item, save: false) }
                    }
                    Button("存储到“文件”") { take(item, save: true) }
                }
                if let result { Text(result).font(.callout).foregroundStyle(.secondary) }
                Button("清空共享剪贴板", role: .destructive) { clipboard.clear() }
            } else {
                Text("暂无共享内容").foregroundStyle(.secondary)
            }
        } header: { Text("最新一条") }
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

private struct ClipboardExport: Identifiable {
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
    @State private var expanded = false
    @State private var address = ""
    @State private var error: String?

    private var config: ClipPeer? { clipboard.selected[member.id] }
    private var active: Binding<Bool> {
        Binding(get: { config != nil }, set: { enabled in
            clipboard.set(enabled ? ClipPeer() : nil, for: member.id)
            expanded = enabled
        })
    }

    var body: some View {
        Toggle(isOn: active) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: member.name)
                if config != nil {
                    Text(clipboard.online[member.id] ?? "离线").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if let config {
            DisclosureGroup("通讯方式", isExpanded: $expanded) {
                Picker("沿用电脑设置", selection: Binding(get: { config.hostID ?? "" }, set: {
                    var next = config
                    next.hostID = $0.isEmpty ? nil : $0
                    clipboard.set(next, for: member.id)
                })) {
                    Text("单独设置").tag("")
                    ForEach(clipboard.hosts) { Text(verbatim: $0.name).tag($0.id) }
                }
                if let hostID = config.hostID {
                    let host = clipboard.hosts.first { $0.id == hostID }
                    Text(host?.policy.title ?? "关联电脑已移除，请重新选择。").foregroundStyle(.secondary)
                } else {
                    Picker("连接方式", selection: Binding(get: { config.policy }, set: {
                        var next = config
                        next.policy = $0
                        clipboard.set(next, for: member.id)
                    })) {
                        ForEach(ConnectionPolicy.allCases) { Text($0.title).tag($0) }
                    }
                }
                TextField("对方 IPv4 地址（局域网可自动发现）", text: $address)
                    .keyboardType(.decimalPad).autocorrectionDisabled()
                    .onChange(of: config.address, initial: true) { _, saved in address = saved; error = nil }
                if address != config.address {
                    Button("保存地址") {
                        let ip = address.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard ip.isEmpty || ClipPeer.isTailnet(ip) || LANDiscovery.localURL(address: ip, port: ClipTransport.port) != nil else {
                            error = "请填写同一局域网或 Tailscale 的 IPv4 地址。"
                            return
                        }
                        var next = config
                        next.address = ip
                        clipboard.set(next, for: member.id)
                        address = ip
                        error = nil
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                Text("跨网时填写对方客户端的 Tailscale IPv4 地址。固定模式只用指定网络。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ClipSummary: View {
    let item: ClipItem
    let source: String
    let preview: Data?
    let detail: String?

    private var title: String {
        if item.kind == .text, let preview, let value = String(data: preview, encoding: .utf8) { return value }
        return item.title
    }

    var body: some View {
        HStack(spacing: 9) {
            if item.kind == .image, let preview, let image = UIImage(data: preview) {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: item.kind == .image ? "photo" : item.kind == .file ? "doc" : "doc.on.clipboard")
                    .foregroundStyle(.secondary).frame(width: 24)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).lineLimit(2).font(.subheadline)
                Text(verbatim: detail ?? "\(source) · \(item.bytes)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// iOS 17 does not expose TextField selection. Ask only the focused editor for
// its current range, without examining other windows or accessing the pasteboard.
private final class ClipCursor: NSObject {
    var range: NSRange?
}

fileprivate extension UIResponder {
    @objc func orbitCaptureClipCursor(_ cursor: ClipCursor) {
        guard let text = self as? UITextInput, let selection = text.selectedTextRange else { return }
        let start = text.offset(from: text.beginningOfDocument, to: selection.start)
        let end = text.offset(from: text.beginningOfDocument, to: selection.end)
        if start >= 0 && end >= start { cursor.range = NSRange(location: start, length: end - start) }
    }
}

struct ClipboardComposer: View {
    let chat: Chat
    let clipboard: SharedClipboard
    let focus: FocusState<Bool>.Binding
    let compact: Bool
    let creating: Bool
    let reveal: Int
    @State private var hidden: String?
    @State private var work: Task<Void, Never>?
    @State private var selectedRange: NSRange?
    @State private var export: ClipboardExport?
    @State private var error: String?
    @Environment(\.scenePhase) private var phase

    private var item: ClipItem? {
        guard phase == .active, focus.wrappedValue, let item = clipboard.remote,
              item.id != hidden else { return nil }
        return item
    }

    private func maximum(_ key: String, _ limit: Int) -> Int {
        guard let value = chat.core.hostInfo[key].flatMap(Int.init), value > 0 else { return limit }
        return min(limit, value)
    }

    private func problem(_ item: ClipItem) -> String? {
        if item.tooLarge { return "超过 1 GiB，无法取用" }
        if creating { return "正在创建会话，完成后即可添加" }
        if item.kind == .text {
            let limit = maximum("chatTextBytes", 32 << 10)
            let replaced = selectedRange.flatMap { Range($0, in: chat.draft) }.map { chat.draft[$0].utf8.count } ?? 0
            if chat.draft.utf8.count - replaced + item.size > limit { return "文字合计最多 \(limit / 1024) KiB" }
        } else {
            if !chat.core.chatDelivery || (item.kind == .file && !chat.core.chatFiles) { return "当前电脑不支持此附件" }
            let maxImage = maximum("chatImageBytes", 8 << 20)
            if item.kind == .image && item.size > maxImage { return "单张图片最多 \(maxImage >> 20) MiB" }
            let maxCount = maximum("chatAttachmentCount", chat.core.multiImage ? 9 : 1)
            if chat.images.count + chat.files.count >= maxCount { return "每条消息最多 \(maxCount) 个附件" }
            let maxBytes = maximum("chatAttachmentBytes", 20 << 20)
            let total = chat.images.reduce(0) { $0 + $1.data.count } + chat.files.reduce(0) { $0 + $1.data.count }
            if total + item.size > maxBytes { return "附件合计最多 \(maxBytes >> 20) MiB" }
            if chat.draft.split(whereSeparator: \.isWhitespace).first == "/goal" { return "目标只支持文字" }
        }
        if clipboard.online[item.source] == nil { return "来源设备离线" }
        return nil
    }

    private var sharedSuggestion: String? {
        guard chat.draft.isEmpty, chat.suggestionText == nil, !chat.hasAttachments, !chat.loadingAttachment,
              let item, item.kind == .text, problem(item) == nil, let preview = clipboard.preview,
              let text = String(data: preview, encoding: .utf8), !text.isEmpty else { return nil }
        return text + (preview.count < item.size ? "…" : "")
    }

    private var draft: Binding<String> {
        Binding(get: { chat.draft }, set: { value in
            let previous = chat.draft
            if previous.isEmpty, value.unicodeScalars.count == 1,
               value.unicodeScalars.first?.properties.generalCategory == .spaceSeparator,
               sharedSuggestion != nil, let item {
                take(item)
            } else {
                chat.draft = value
                chat.acceptSuggestionOnSpace(previous: previous, input: value)
            }
        })
    }

    @available(iOS 18.0, *)
    private var selection: Binding<TextSelection?> {
        Binding(get: {
            guard let selectedRange, let range = Range(selectedRange, in: chat.draft) else { return nil }
            return TextSelection(range: range)
        }, set: { value in
            guard let value, case .selection(let range) = value.indices else { selectedRange = nil; return }
            selectedRange = NSRange(range, in: chat.draft)
        })
    }

    private func cursor() -> NSRange? {
        if #available(iOS 18.0, *) { return selectedRange }
        let value = ClipCursor()
        UIApplication.shared.sendAction(#selector(UIResponder.orbitCaptureClipCursor(_:)), to: nil, from: value, for: nil)
        return value.range
    }

    @ViewBuilder private func input(_ placeholder: String) -> some View {
        if #available(iOS 18.0, *) {
            TextField(placeholder, text: draft, selection: selection, axis: .vertical)
        } else {
            TextField(placeholder, text: draft, axis: .vertical)
        }
    }

    var body: some View {
        let suggestion = chat.suggestionText ?? sharedSuggestion
        VStack(alignment: .leading, spacing: 0) {
            if let item {
                previewRow(item)
                    .id(item.id)
                    .task(id: clipboard.online[item.source]) { await clipboard.loadPreview(for: item) }
            }
            ZStack(alignment: .topLeading) {
                if let suggestion {
                    (Text(verbatim: suggestion) + Text("  按空格接受").font(.caption))
                        .foregroundStyle(.secondary).lineLimit(6).allowsHitTesting(false).accessibilityHidden(true)
                }
                input(suggestion == nil ? "在 \(chat.core.name) 上工作" : "")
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
        }
        .onChange(of: reveal) { _, _ in hidden = nil; error = nil }
        .sheet(item: $export) { selection in ClipSavePicker(file: selection.file) }
        .onChange(of: clipboard.latest?.id) { _, _ in error = nil }
        .onChange(of: ObjectIdentifier(chat)) { _, _ in work?.cancel(); error = nil; selectedRange = nil }
        .onDisappear { work?.cancel() }
    }

    private func previewRow(_ item: ClipItem) -> some View {
        let reason = problem(item)
        let detail = reason ?? error ?? clipboard.previewError
        let preview = sharedSuggestion == nil ? clipboard.preview : nil
        return HStack(spacing: 6) {
            ClipSummary(item: item, source: clipboard.source(item), preview: preview, detail: detail)
            if work != nil {
                ProgressView()
            } else if reason != nil && !item.tooLarge && clipboard.online[item.source] != nil && !creating {
                Button("另存") { save(item) }
                    .font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                    .disabled(clipboard.progress != nil || chat.loadingAttachment)
            } else {
                Button(item.kind == .text ? "插入" : "添加") { take(item) }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    .disabled(reason != nil || chat.loadingAttachment || clipboard.progress != nil)
            }
            Button {
                work?.cancel()
                hidden = item.id
            } label: {
                Image(systemName: "xmark").frame(width: 38, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("收起共享剪贴板")
        }
        .padding(.leading, 12).padding(.trailing, 2)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 7).padding(.top, 6)
        .buttonStyle(.plain)
    }

    private func save(_ item: ClipItem) {
        guard work == nil else { return }
        work = Task {
            defer { work = nil }
            do {
                let file = try await clipboard.download(item)
                try Task.checkCancellation()
                guard item == clipboard.current, phase == .active else { return }
                export = ClipboardExport(file: file)
            } catch {
                if !Task.isCancelled { chat.notice = error.localizedDescription }
            }
        }
    }

    private func take(_ item: ClipItem) {
        guard work == nil, problem(item) == nil, !chat.loadingAttachment,
              clipboard.progress == nil, chat.editingQueueID == nil else { return }
        let original = chat.draft
        let range = cursor()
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
                if let reason = problem(item) { error = reason; return }
                switch item.kind {
                case .text:
                    guard original == target.draft, original.isEmpty || range == cursor() else { error = "草稿或光标已变化，请重新插入"; return }
                    guard let value = String(data: data, encoding: .utf8), ClipItem.validText(value) else {
                        error = "内容无效或包含授权信息"; return
                    }
                    let selection = range.flatMap { Range($0, in: original) } ?? original.endIndex..<original.endIndex
                    let start = selection.lowerBound.utf16Offset(in: original)
                    let updated = original.replacingCharacters(in: selection, with: value)
                    guard updated.utf8.count <= maximum("chatTextBytes", 32 << 10) else {
                        error = "插入后文字超出限制"
                        return
                    }
                    target.draft = updated
                    selectedRange = NSRange(location: start + value.utf16.count, length: 0)
                case .image:
                    try SharedClipboard.checkImage(data)
                    if let image = try? DraftImage(queued: data) { target.images.append(image) }
                    else {
                        let image = try DraftImage(data)
                        let existing = target.images.reduce(0) { $0 + $1.data.count } + target.files.reduce(0) { $0 + $1.data.count }
                        guard image.data.count <= maximum("chatImageBytes", 8 << 20),
                              existing + image.data.count <= maximum("chatAttachmentBytes", 20 << 20) else {
                            error = "图片转换后超出附件限制"; return
                        }
                        target.images.append(image)
                    }
                case .file: target.files.append(DraftFile(name: item.name, data: data))
                case .clear: return
                }
                hidden = item.id
                focus.wrappedValue = true
            } catch is CancellationError {
                if !Task.isCancelled && item == clipboard.current { self.error = "取用已中断，请重试。" }
            } catch { self.error = error.localizedDescription }
        }
    }
}

#Preview("共享文件") {
    ClipSummary(item: ClipItem(id: "sample", at: 0, source: "peer", kind: .file, name: "设备说明.pdf", size: 240_000),
                source: "iPad", preview: nil, detail: nil).padding()
}

#Preview("共享剪贴板 · 未加入工作空间") {
    NavigationStack { ClipboardView(clipboard: SharedClipboard()) }
}
