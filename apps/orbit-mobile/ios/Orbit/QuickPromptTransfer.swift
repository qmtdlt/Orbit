import SwiftUI

// Only these fields cross the wire. IDs, drafts and local backups stay on the device.
struct QuickPromptItem: Codable, Equatable {
    let title, text: String

    static func validate(_ items: [Self]) throws {
        guard items.count <= 1000, items.reduce(0, { $0 + $1.title.utf8.count + $1.text.utf8.count }) <= 512 * 1024 else {
            throw OrbitFailure(message: "快捷提示词最多 1000 条，标题和正文合计不能超过 512 KiB。")
        }
        guard items.allSatisfy({
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { throw OrbitFailure(message: "快捷提示词的标题和正文不能为空。") }
    }
}

struct QuickPromptRequest: Decodable {
    let id, peer: String
}

private struct PromptPeer: Identifiable, Equatable {
    let id, name: String
    let kind: WorkspaceDeviceKind?
}

@MainActor private extension Workspace {
    var promptPeers: [PromptPeer] {
        guard let roster, localKey == roster.root || roster.clients.contains(where: { $0.key == localKey }) else { return [] }
        let kind = WorkspaceDeviceKind.client(roster.ownerDeviceKind, name: "管理端")
        let owner = PromptPeer(id: roster.root, name: kind.map { "管理端 · " + $0.displayName } ?? "管理端", kind: kind)
        return ([owner] + roster.clients.map {
            PromptPeer(id: $0.key, name: $0.name, kind: .client($0.deviceKind, name: $0.name))
        }).filter { $0.id != localKey }
    }
}

// One id per pull across all shared computers. Binding both identities prevents
// a delayed dialog or preview from being used after switching workspaces.
struct QuickPromptTransfer: Hashable {
    static let path = "v1/workspace/quick-prompts"
    let id, root, local, peer: String

    @MainActor func isCurrent(in space: Workspace) -> Bool {
        space.roster?.root == root && space.localKey == local && space.promptPeers.contains { $0.id == peer }
    }

    @MainActor func permits(_ core: Connection, in space: Workspace) -> Bool {
        guard core.isPaired, isCurrent(in: space), let host = space.computer(for: core),
              !space.paused(host.id), let roster = space.roster else { return false }
        return !roster.clients.contains { ($0.key == local || $0.key == peer) && $0.effective(host.id) == .deny }
    }

    func fields(_ action: String) -> [String: Any] {
        var body = ["action": action, "id": id, "root": root]
        if action == "request" || action == "reply" || action == "reject" { body["peer"] = peer }
        return body
    }

    private struct Reply: Decodable {
        let state: String
        let items: [QuickPromptItem]?
    }

    private enum Result {
        case received([QuickPromptItem])
        case failed(String)
        case unavailable(String)
    }

    @MainActor private func poll(_ core: Connection, in space: Workspace) async -> Result {
        do {
            let info = try await core.refreshHost()
            guard info["quickPromptPull"] == "1" else { return .unavailable("请更新电脑端 Orbit Core 后再试。") }
            guard permits(core, in: space), info["workspaceHost"] == space.computer(for: core)?.id else {
                return .unavailable("工作空间连接已更改，请重试。")
            }
            try Task.checkCancellation()
            defer {
                // Run independently so leaving the sheet also retires the requests.
                Task {
                    guard core.isPaired, space.roster?.root == root, space.localKey == local else { return }
                    _ = try? await core.fetch(Self.path, fields("cancel"))
                }
            }
            var action = "request"
            while permits(core, in: space) {
                try Task.checkCancellation()
                let reply: Reply = try await core.request(Self.path, fields(action))
                try Task.checkCancellation()
                guard permits(core, in: space) else { break }
                switch reply.state {
                case "ready":
                    guard let items = reply.items, !items.isEmpty else { return .failed("对方没有快捷提示词，本机内容已保留。") }
                    try QuickPromptItem.validate(items)
                    return .received(items)
                case "rejected": return .failed("对方已拒绝本次拉取。")
                case "pending":
                    action = "poll"
                    try await Task.sleep(for: .seconds(2))
                default: return .unavailable("本次拉取已失效，请重试。")
                }
            }
            return .unavailable("工作空间连接已更改，请重试。")
        } catch let error as URLError {
            return .unavailable(OrbitHTTP.connectionMessage(error))
        } catch { return .unavailable(error.localizedDescription) }
    }

    @MainActor func pull(from devices: DeviceStore) async throws -> [QuickPromptItem] {
        let space = devices.workspace
        let routes = devices.devices.filter { permits($0, in: space) }
        guard !routes.isEmpty else { throw OrbitFailure(message: "请确认两台设备可以连接同一台工作空间电脑。") }
        let result = await withTaskGroup(of: Result.self) { group -> Result in
            for core in routes {
                group.addTask { await poll(core, in: space) }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(90))
                return .failed("等待超时。请打开对方设备上的 Orbit，并确认两端均已更新。")
            }
            defer { group.cancelAll() }
            var remaining = routes.count
            for await outcome in group {
                if case .unavailable = outcome {
                    remaining -= 1
                    if remaining > 0 { continue }
                }
                return outcome
            }
            return .failed("本次拉取已取消。")
        }
        try Task.checkCancellation()
        guard isCurrent(in: space) else { throw OrbitFailure(message: "工作空间已更改，请重新选择设备。") }
        switch result {
        case .received(let items): return items
        case .failed(let message), .unavailable(let message): throw OrbitFailure(message: message)
        }
    }
}

@MainActor @Observable final class QuickPromptInbox {
    private(set) var incoming: QuickPromptTransfer?
    var error: String?
    private var routes = Set<UUID>()
    private var handled: [QuickPromptTransfer: Date] = [:]
    @ObservationIgnored private var expiration: Task<Void, Never>?

    func reset() {
        clear()
        handled.removeAll()
        error = nil
    }

    private func clear() {
        expiration?.cancel()
        expiration = nil
        incoming = nil
        routes.removeAll()
    }

    func revalidate(in space: Workspace) {
        if let incoming, !incoming.isCurrent(in: space) { clear() }
    }

    func receive(_ request: QuickPromptRequest?, root: String, via core: Connection, in space: Workspace) {
        guard space.roster?.root == root else { return }
        let transfer = request.map { QuickPromptTransfer(id: $0.id, root: root, local: space.localKey, peer: $0.peer) }
        if incoming != transfer, routes.remove(core.id) != nil, routes.isEmpty { clear() }
        guard let transfer, transfer.permits(core, in: space) else { return }
        handled = handled.filter { $0.value > Date() }
        guard handled[transfer] == nil, incoming == nil || incoming == transfer else { return }
        routes.insert(core.id)
        guard incoming == nil else { return }
        incoming = transfer
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            if self?.incoming == transfer { self?.clear() }
        }
    }

    func respond(_ transfer: QuickPromptTransfer, items: [QuickPrompt]?, devices: DeviceStore) {
        let space = devices.workspace
        guard incoming == transfer, transfer.isCurrent(in: space) else { return }
        let candidates = devices.devices.filter { routes.contains($0.id) }
        handled[transfer] = Date().addingTimeInterval(120)
        clear()
        var payload = items?.map { QuickPromptItem(title: $0.title, text: $0.text) }
        if let list = payload {
            do { try QuickPromptItem.validate(list) }
            catch {
                self.error = error.localizedDescription
                payload = nil
            }
        }
        var body = transfer.fields(payload == nil ? "reject" : "reply")
        body["items"] = payload?.map { ["title": $0.title, "text": $0.text] }
        Task {
            for core in candidates where transfer.permits(core, in: space) {
                if (try? await core.fetch(QuickPromptTransfer.path, body)) != nil { return }
            }
            if transfer.isCurrent(in: space), self.error == nil {
                self.error = "未能回复拉取请求。请检查电脑连接或让对方重新发起。"
            }
        }
    }
}

struct QuickPromptApproval: ViewModifier {
    let devices: DeviceStore
    var enabled = true
    @Environment(QuickPromptStore.self) private var store
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let space = devices.workspace
        let inbox = space.promptInbox
        let active = phase == .active && enabled
        let incoming = active ? inbox.incoming : nil
        let name = space.promptPeers.first { $0.id == incoming?.peer }?.name ?? "其他设备"
        return content
            .alert("允许「\(name)」拉取快捷提示词？",
                   isPresented: Binding(get: { incoming != nil }, set: { _ in }), presenting: incoming) { transfer in
                Button("拒绝", role: .cancel) { inbox.respond(transfer, items: nil, devices: devices) }
                Button("允许一次") { inbox.respond(transfer, items: store.items, devices: devices) }
            } message: { _ in
                Text("将发送本机 \(store.items.count) 条提示词的标题和正文。对方可选择是否替换，本机内容不变。")
            }
            .alert("无法分享快捷提示词", isPresented: Binding(
                get: { active && inbox.error != nil }, set: { if !$0 { inbox.error = nil } }
            )) {
                Button("好") { inbox.error = nil }
            } message: { Text(inbox.error ?? "") }
    }
}

struct QuickPromptPullView: View {
    let devices: DeviceStore
    @Environment(QuickPromptStore.self) private var store
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var pending: QuickPromptTransfer?
    @State private var preview: Preview?
    @State private var restore = false
    @State private var error: String?

    private struct Preview {
        let transfer: QuickPromptTransfer
        let items: [QuickPromptItem]
    }
    private var space: Workspace { devices.workspace }
    private func name(_ key: String) -> String { space.promptPeers.first { $0.id == key }?.name ?? "对方设备" }

    var body: some View {
        List {
            Section {
                if let pending {
                    HStack {
                        ProgressView()
                        Text("等待「\(name(pending.peer))」允许…")
                    }
                    Button("取消拉取", role: .cancel) { self.pending = nil }
                } else if space.promptPeers.isEmpty {
                    Text("请先在「设备与授权」中将其他设备加入同一工作空间。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(space.promptPeers) { peer in
                        Button {
                            guard let root = space.roster?.root else { return }
                            error = nil
                            pending = QuickPromptTransfer(id: UUID().uuidString, root: root, local: space.localKey, peer: peer.id)
                        } label: {
                            Label {
                                Text(verbatim: peer.name)
                            } icon: {
                                WorkspaceDeviceIcon(kind: peer.kind, owner: peer.id == space.roster?.root)
                            }
                        }
                    }
                }
            } header: {
                Text("选择来源设备")
            } footer: {
                Text("请在来源设备上打开 Orbit 并允许本次拉取。两端需连接同一台工作空间电脑。确认替换后会备份本机列表，之后各端独立编辑。")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            if let backup = store.backup {
                Section {
                    Button("恢复上一次备份（\(backup.count) 条）") { restore = true }
                        .disabled(pending != nil)
                } footer: {
                    Text("本机当前有 \(store.items.count) 条快捷提示词。")
                }
            }
        }
        .navigationTitle("从其他设备拉取")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: pending) {
            guard let request = pending else { return }
            do {
                let items = try await request.pull(from: devices)
                guard pending == request, !Task.isCancelled else { return }
                preview = Preview(transfer: request, items: items)
            } catch {
                guard pending == request, !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            pending = nil
        }
        .onChange(of: phase) { _, next in
            if next == .background, pending != nil {
                pending = nil
                error = "拉取已中止，请保持 Orbit 在前台并重试。"
            }
        }
        .onChange(of: space.roster?.revision) { _, _ in checkTransfer() }
        .onChange(of: space.localKey) { _, _ in checkTransfer() }
        .alert("替换本机快捷提示词？", isPresented: Binding(
            get: { preview != nil }, set: { if !$0 { preview = nil } }
        ), presenting: preview) { copy in
            Button("取消", role: .cancel) { preview = nil }
            Button("备份并替换", role: .destructive) {
                apply {
                    guard copy.transfer.isCurrent(in: space) else { throw OrbitFailure(message: "工作空间已更改，请重新拉取。") }
                    try store.replace(with: copy.items)
                }
            }
        } message: { copy in
            Text("将用「\(name(copy.transfer.peer))」的 \(copy.items.count) 条提示词替换本机 \(store.items.count) 条，保留对方的排列顺序。本机原列表将成为最新备份。")
        }
        .alert("恢复上一次备份？", isPresented: $restore) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) { apply { try store.restoreBackup() } }
        } message: {
            Text("将用备份中的 \(store.backup?.count ?? 0) 条提示词替换本机 \(store.items.count) 条，当前列表将成为最新备份。")
        }
    }

    private func checkTransfer() {
        guard let transfer = pending ?? preview?.transfer, !transfer.isCurrent(in: space) else { return }
        pending = nil
        preview = nil
        error = "工作空间已更改，请重新选择设备。"
    }

    private func apply(_ change: () throws -> Void) {
        do {
            try change()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
