import CryptoKit
import Foundation
import Observation
import UIKit

// Display hints only. Keep the wire fields optional so older and newer peers can still join.
enum WorkspaceDeviceKind: String {
    case mac, windows, linux, iphone, ipad, android, androidTablet

    @MainActor static var current: Self {
        if ProcessInfo.processInfo.isiOSAppOnMac { return .mac }
        return UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
    }

    static func computer(os: String?, name: String) -> Self? {
        switch os?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "darwin", "macos", "mac": return .mac
        case "windows", "win", "win32": return .windows
        case "linux", "ubuntu": return .linux
        case nil, "": break
        default: return nil
        }
        let lower = name.lowercased()
        if lower.range(of: #"(?<![a-z])i?mac(?:os|book(?:air|pro)?|mini|pro|studio)?(?![a-z])"#, options: .regularExpression) != nil {
            return .mac
        }
        if lower.range(of: #"(?<![a-z])win(?:dows)?(?![a-z])"#, options: .regularExpression) != nil { return .windows }
        if lower.contains("linux") || lower.contains("ubuntu") { return .linux }
        return nil
    }

    static func client(_ reported: String?, name: String) -> Self? {
        if let reported, let kind = Self(rawValue: reported) { return kind }
        // Before deviceKind, clients sent only a display name, often Android's Build.MODEL.
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("iphone") { return .iphone }
        if lower.contains("ipad") { return .ipad }
        if lower.contains("android") || lower.contains("安卓") {
            return lower.contains("tablet") || lower.contains("平板") ? .androidTablet : .android
        }
        if lower == "dt1901a" || lower == "dt1902a" { return .android }
        return computer(os: nil, name: lower)
    }
}

enum HostAccess: String, Codable, CaseIterable, Identifiable {
    case inherit, prompt, read, deny
    var id: String { rawValue }
    var title: String {
        switch self {
        case .inherit: "跟随默认权限"
        case .prompt: "允许提问"
        case .read: "仅允许读取"
        case .deny: "禁止访问"
        }
    }
}

struct SpaceMember: Codable, Identifiable, Equatable {
    let key: String
    let name: String
    var prompt: Bool
    var access: [String: HostAccess]?
    var deviceKind: String?
    var id: String { key }

    func mode(_ host: String) -> HostAccess { access?[host] ?? .inherit }
    func effective(_ host: String) -> HostAccess {
        let value = mode(host)
        return value == .inherit ? (prompt ? .prompt : .read) : value
    }
}

struct AccessEntry: Decodable, Identifiable {
    let id, name: String
    let prompt, workspace, canAllow, current, protected: Bool
    let memberKey, limit: String?
}

// Deliberate allowlist. PairedHost contains credentials, push registration and
// local address history and must never be serialized as a shared profile.
struct SpaceSSH: Codable, Equatable {
    let username: String
    let port: Int
}

struct SpaceHost: Codable, Identifiable, Equatable {
    let id: String
    let origin: URL
    let name: String?
    var nickname: String?
    let os: String?
    let policy: ConnectionPolicy
    var lan: LANIdentity?
    let ssh: SpaceSSH?
    var removed = false

    init(_ record: PairedHost, id: String) {
        self.id = id
        origin = record.credentials.origin
        name = record.name
        nickname = record.nickname
        os = record.os
        policy = record.policy ?? .automatic
        lan = record.lan
        lan?.lastAddress = nil
        let profile: SSHProfile? = Vault.load(record.sshKey)
        ssh = profile.map { SpaceSSH(username: $0.username, port: $0.port) }
    }

    var title: String { nickname ?? name ?? origin.host ?? "电脑" }

    func record(ticket: String) -> PairedHost {
        PairedHost(credentials: Credentials(origin: origin, ticket: ticket), name: name, nickname: nickname,
                   os: os, policy: policy, lan: lan, workspaceHost: id)
    }
}

struct SpaceRoster: Codable {
    let root: String
    var revision: Int64
    var hosts: [SpaceHost]
    var clients: [SpaceMember]
    var ownerDeviceKind: String?
    var fingerprint: String {
        SHA256.hash(data: Data(root.utf8)).prefix(5).map { String(format: "%02X", $0) }.joined()
    }
}

struct SignedRoster: Codable {
    let payload: Data
    let signature: Data

    init(_ roster: SpaceRoster, signer: Curve25519.Signing.PrivateKey) throws {
        payload = try JSONEncoder().encode(roster)
        guard payload.count <= 96 * 1024 else { throw OrbitFailure(message: "工作空间配置过大。") }
        signature = try signer.signature(for: payload)
    }

    func verified(root: String? = nil) throws -> SpaceRoster {
        let r = try JSONDecoder().decode(SpaceRoster.self, from: payload)
        guard payload.count <= 96 * 1024, root == nil || root == r.root,
              let bytes = Data(base64Encoded: r.root),
              try Curve25519.Signing.PublicKey(rawRepresentation: bytes).isValidSignature(signature, for: payload),
              r.revision > 0, r.hosts.count <= 64, r.clients.count <= 64,
              Set(r.hosts.map(\.id)).count == r.hosts.count,
              Set(r.clients.map(\.key)).count == r.clients.count,
              r.clients.allSatisfy({ member in
                  member.access?.keys.allSatisfy { id in r.hosts.contains { $0.id == id } } ?? true
              }),
              r.hosts.allSatisfy({ host in
                  let url = host.origin
                  return !host.id.isEmpty && url.scheme == "https" && url.host != nil &&
                      url.user == nil && url.password == nil && url.query == nil &&
                      url.fragment == nil && url.path.isEmpty
              }) else { throw OrbitFailure(message: "工作空间签名或电脑配置无效。") }
        return r
    }

    var fields: [String: String] {
        ["payload": payload.base64EncodedString(), "signature": signature.base64EncodedString()]
    }
}

// Only an explicit edit sets pending. An empty string clears the nickname.
struct WorkspaceName: Codable, Equatable {
    let host: String
    let version: Int64
    let nickname: String
    var pending: String?

    func title(_ computer: SpaceHost) -> String {
        let value = pending ?? nickname
        return value.isEmpty ? (computer.name ?? computer.origin.host ?? "电脑") : value
    }

    func receiving(_ remote: WorkspaceName, sent: String?) -> WorkspaceName {
        var next = remote
        next.pending = pending == sent ? nil : pending
        return next
    }
}

struct WorkspaceOrder: Codable, Equatable {
    let version: Int64
    let hosts: [String]
    var pending: Bool?
}

private struct SpaceIdentity: Codable {
    let secret: Data
    var envelope: SignedRoster
    var disconnected = Set<String>()
    var usedLinks: [String: Int64]?
    var names: [String: WorkspaceName]?
    var order: WorkspaceOrder?
}

private struct SpaceRevision: Decodable {
    let quickPromptRequest: QuickPromptRequest?
    let root: String
    let revision: Int64
    let computerName: WorkspaceName?
    let hostOrder: WorkspaceOrder?
}

private struct SpaceResponse: Decodable {
    let quickPromptRequest: QuickPromptRequest?
    let pending: Bool?
    let envelope: SignedRoster?
    let ticket: String?
    let renewedFrom: String?
    let bound: Bool?
    let computerName: WorkspaceName?
    let hostOrder: WorkspaceOrder?
}

@MainActor @Observable final class Workspace {
    let transfer = WorkspaceTransfer()
    let clipboard = SharedClipboard()
    let promptInbox = QuickPromptInbox()
    var routedLink: String?
    var visible = false
    var presentInSheet = false
    private static let vaultKey = "orbit.workspace.v1"
    private var identity: SpaceIdentity?
    private var unavailable = false
    private(set) var roster: SpaceRoster?
    private(set) var localKey = ""
    private(set) var syncing = false
    private(set) var status = [String: String]()
    private(set) var confirmed = [String: Int64]()
    private(set) var permissions = [String: [AccessEntry]]()
    private(set) var upgraded = Set<String>()
    var error: String?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var repeatSync = false
    @ObservationIgnored private var requestEnrollment = false

    var owner: Bool { roster?.root == localKey }
    var hasIdentity: Bool { identity != nil }
    var serviceReady: Bool {
        roster?.hosts.contains { !$0.removed && confirmed[$0.id] != nil } == true
    }

    func restore() throws {
        unavailable = true
        if let saved: SpaceIdentity = try Vault.read(Self.vaultKey) { try install(saved, persist: false) }
        unavailable = false
    }

    private func install(_ next: SpaceIdentity, persist: Bool = true) throws {
        let r = try next.envelope.verified()
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: next.secret)
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        guard r.root == pub || r.clients.contains(where: { $0.key == pub }) else {
            if r.root == roster?.root, pub == localKey {
                clipboard.leave()
                promptInbox.reset()
            }
            throw OrbitFailure(message: "此客户端已被移除。")
        }
        var installed = next
        let member = r.clients.first { $0.key == pub }
        installed.names = next.names?.filter { id, _ in
            r.hosts.contains { $0.id == id && !$0.removed } &&
                (pub == r.root || member?.effective(id) != .deny)
        }
        if persist { try Vault.save(installed, key: Self.vaultKey) }
        localKey = pub
        identity = installed
        roster = r
        promptInbox.revalidate(in: self)
        clipboard.configure(r, signing: key)
    }

    func create(_ store: DeviceStore) throws {
        if unavailable { try restore() }
        guard store.loaded, identity == nil, !store.devices.isEmpty else { return }
        let key = Curve25519.Signing.PrivateKey()
        let r = SpaceRoster(root: key.publicKey.rawRepresentation.base64EncodedString(),
                            revision: 1, hosts: [], clients: [], ownerDeviceKind: WorkspaceDeviceKind.current.rawValue)
        try install(SpaceIdentity(secret: key.rawRepresentation, envelope: SignedRoster(r, signer: key)))
        schedule(store, enroll: true)
    }

    func join(_ envelope: SignedRoster, secret: Data, store: DeviceStore) throws {
        if unavailable { try restore() }
        guard store.loaded, identity == nil else { throw OrbitFailure(message: "请先退出已有工作空间。") }
        try install(SpaceIdentity(secret: secret, envelope: envelope))
        schedule(store)
    }

    func leave(_ store: DeviceStore) throws {
        guard !syncing else { throw OrbitFailure(message: "请等待本次同步完成。") }
        scheduled?.cancel()
        for device in store.devices where device.record.workspaceHost != nil {
            store.remove(device, reason: "已退出工作空间")
            if device.isPaired { throw OrbitFailure(message: "无法移除本机配对，请重试。") }
        }
        try store.forgetSuspended { _ in true }
        try Vault.delete(Self.vaultKey)
        clipboard.leave()
        promptInbox.reset()
        identity = nil
        roster = nil
        localKey = ""
        confirmed = [:]
        status = [:]
        permissions = [:]
        upgraded = []
        error = nil
    }

    private func edit(consume link: JoinLink? = nil, order: WorkspaceOrder? = nil,
                      _ change: (inout SpaceRoster) throws -> Void) throws -> SignedRoster {
        guard var r = roster, owner, var next = identity else { throw OrbitFailure(message: "需要管理端授权。") }
        if let link {
            let now = Int64(Date().timeIntervalSince1970)
            var used = (next.usedLinks ?? [:]).filter { $0.value > now }
            guard link.valid, used[link.id] == nil else { throw JoinLink.invalid }
            used[link.id] = link.expires
            next.usedLinks = used
        }
        if let order { next.order = order }
        try change(&r)
        r.ownerDeviceKind = WorkspaceDeviceKind.current.rawValue
        r.revision += 1
        next.envelope = try SignedRoster(r, signer: Curve25519.Signing.PrivateKey(rawRepresentation: next.secret))
        try install(next)
        return next.envelope
    }

    func authorize(_ link: JoinLink, prompt: Bool, store: DeviceStore) throws -> SignedRoster {
        let member = SpaceMember(key: link.id, name: link.name, prompt: prompt,
                                 deviceKind: link.deviceKind.flatMap(WorkspaceDeviceKind.init(rawValue:))?.rawValue)
        let result = try edit(consume: link) { r in
            guard r.clients.count < 64, !r.clients.contains(where: { $0.key == member.key }), member.key != r.root else {
                throw OrbitFailure(message: "设备已存在或客户端数量已达上限。")
            }
            r.clients.append(member)
        }
        schedule(store)
        return result
    }

    func revoke(_ member: SpaceMember, store: DeviceStore) throws {
        _ = try edit { $0.clients.removeAll { $0.key == member.key } }
        schedule(store)
    }

    func setPrompt(_ member: SpaceMember, allowed: Bool, store: DeviceStore) throws {
        _ = try edit { r in
            guard let index = r.clients.firstIndex(where: { $0.key == member.key }) else {
                throw OrbitFailure(message: "该客户端已移除。")
            }
            r.clients[index].prompt = allowed
        }
        schedule(store)
    }

    func setAccess(_ value: HostAccess, member: SpaceMember, host: SpaceHost, store: DeviceStore) throws {
        guard upgraded.contains(host.id) else { throw OrbitFailure(message: "请先连接新版 Orbit Core。") }
        _ = try edit { r in
            guard r.hosts.contains(where: { $0.id == host.id && !$0.removed }),
                  let index = r.clients.firstIndex(where: { $0.key == member.key }) else {
                throw OrbitFailure(message: "设备已移除或已停止共享。")
            }
            var access = r.clients[index].access ?? [:]
            // Explicit inherit also clears the previous generation's single-host restriction.
            if value == .inherit && access[host.id] == .inherit { access[host.id] = nil }
            else { access[host.id] = value }
            r.clients[index].access = access
        }
        schedule(store)
    }

    func entry(for member: SpaceMember, host: SpaceHost) -> AccessEntry? {
        permissions[host.id]?.first { $0.memberKey == member.key }
    }

    func setShared(_ host: SpaceHost, shared: Bool, store: DeviceStore) throws {
        _ = try edit { r in
            if let i = r.hosts.firstIndex(where: { $0.id == host.id }) { r.hosts[i].removed = !shared }
        }
        schedule(store, enroll: shared)
    }

    func pause(_ id: String, paused: Bool, store: DeviceStore) throws {
        guard var state = identity else { return }
        if paused { state.disconnected.insert(id) } else { state.disconnected.remove(id) }
        try install(state)
        if paused { try store.forgetSuspended { $0.workspaceHost == id } }
        else { schedule(store) }
    }

    func paused(_ id: String) -> Bool { identity?.disconnected.contains(id) == true }

    // An independently paired administrator may also be a verified member.
    // Its credential and local nickname stay untouched when it joins or leaves.
    func computer(for device: Connection) -> SpaceHost? {
        let id = device.record.workspaceHost ?? device.hostInfo["workspaceHost"]
        guard let r = roster, let host = r.hosts.first(where: {
            $0.origin == device.record.credentials.origin && !$0.removed &&
                ($0.id == id || (id == nil && (owner || identity?.names?[$0.id] != nil)))
        }) else { return nil }
        if owner { return host }
        guard r.clients.contains(where: { $0.key == localKey && $0.effective(host.id) != .deny }),
              device.record.workspaceHost == host.id || confirmed[host.id] != nil ||
              identity?.names?[host.id] != nil else { return nil }
        return host
    }

    func title(_ host: SpaceHost) -> String {
        identity?.names?[host.id]?.title(host) ?? host.title
    }

    func namePending(_ host: SpaceHost) -> Bool { identity?.names?[host.id]?.pending != nil }

    private func saveName(_ value: WorkspaceName) throws {
        guard var state = identity, state.names?[value.host] != value else { return }
        if state.names == nil { state.names = [:] }
        state.names?[value.host] = value
        try Vault.save(state, key: Self.vaultKey)
        identity = state
    }

    func rename(_ device: Connection, to draft: String, store: DeviceStore) throws {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.unicodeScalars.count <= 50,
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw OrbitFailure(message: "电脑名称最多 50 个字符，不能包含控制字符。")
        }
        guard let host = computer(for: device) else {
            try store.update(device, nickname: value)
            return
        }
        guard value != title(host) else { return }
        var label = identity?.names?[host.id] ?? WorkspaceName(host: host.id, version: 0, nickname: host.nickname ?? "")
        label.pending = value
        try saveName(label)
        schedule(store)
    }

    private func receiveName(_ remote: WorkspaceName?, for host: SpaceHost, sent: String?, store: DeviceStore) throws {
        guard let remote, remote.host == host.id, remote.version >= 0, !host.removed, let roster,
              roster.hosts.contains(where: { $0.id == host.id && $0.origin == host.origin && !$0.removed }),
              owner || roster.clients.contains(where: { $0.key == localKey && $0.effective(host.id) != .deny })
        else { return }
        let previous = identity?.names?[host.id]
        let next = (previous ?? remote).receiving(remote, sent: sent)
        try saveName(next)
        if let sent, previous?.pending == sent, sent != remote.nickname {
            store.notice = "另一端已更新电脑名称，已同步为「\(next.title(host))」。如需更改，请重新编辑。"
        }
        // Keep the owner's signed fallback current for invitations and older readers.
        if owner && previous?.nickname != next.nickname && (host.nickname ?? "") != next.nickname { repeatSync = true }
    }

    private func effectiveOrderIDs(_ r: SpaceRoster, order: WorkspaceOrder?) -> [String] {
        let active = r.hosts.filter { !$0.removed }
        let activeSet = Set(active.map(\.id))
        var ids = [String]()
        var seen = Set<String>()
        if let order, order.version > 0 {
            for id in order.hosts where activeSet.contains(id) && seen.insert(id).inserted {
                ids.append(id)
            }
        }
        for host in active where seen.insert(host.id).inserted {
            ids.append(host.id)
        }
        return ids
    }

    func applyOrder(to store: DeviceStore) {
        guard let r = roster else { return }
        store.applyWorkspaceOrder(effectiveOrderIDs(r, order: identity?.order), roster: r)
    }

    private func saveOrder(_ value: WorkspaceOrder) throws {
        guard var state = identity, state.order != value else { return }
        state.order = value
        try Vault.save(state, key: Self.vaultKey)
        identity = state
    }

    private func receiveOrder(_ remote: WorkspaceOrder?, sent: Int64?, store: DeviceStore) throws {
        guard let remote, remote.version >= 0, let r = roster, let state = identity else { return }
        let local = state.order
        let localVersion = local?.version ?? 0
        if remote.version > localVersion {
            let next = WorkspaceOrder(version: remote.version, hosts: remote.hosts, pending: nil)
            try saveOrder(next)
            store.applyWorkspaceOrder(effectiveOrderIDs(r, order: next), roster: r)
        } else if let local, local.pending == true, remote.version == local.version, sent == local.version {
            let next = WorkspaceOrder(version: remote.version, hosts: remote.hosts, pending: nil)
            try saveOrder(next)
            store.applyWorkspaceOrder(effectiveOrderIDs(r, order: next), roster: r)
        }
    }

    func reorder(_ ids: [UUID], store: DeviceStore) throws {
        try store.reorder(ids)
        guard let r = roster, let state = identity else { return }
        let activeIDs = Set(r.hosts.filter { !$0.removed }.map(\.id))
        var wsOrder = [String]()
        var added = Set<String>()
        for device in store.devices {
            if let host = computer(for: device), activeIDs.contains(host.id), added.insert(host.id).inserted {
                wsOrder.append(host.id)
            }
        }
        for id in effectiveOrderIDs(r, order: state.order) where added.insert(id).inserted {
            wsOrder.append(id)
        }
        guard !wsOrder.isEmpty else { return }
        let previous = effectiveOrderIDs(r, order: state.order)
        guard wsOrder != previous else { return }
        let nextOrder = WorkspaceOrder(version: (state.order?.version ?? 0) + 1, hosts: wsOrder, pending: true)
        if owner {
            let rank = Dictionary(uniqueKeysWithValues: wsOrder.enumerated().map { ($1, $0) })
            _ = try edit(order: nextOrder) { draft in
                let indexed = draft.hosts.enumerated().map { ($0.element, rank[$0.element.id] ?? Int.max, $0.offset) }
                draft.hosts = indexed.sorted { lhs, rhs in
                    lhs.1 != rhs.1 ? lhs.1 < rhs.1 : lhs.2 < rhs.2
                }.map(\.0)
            }
        } else {
            try saveOrder(nextOrder)
        }
        schedule(store)
    }

    func schedule(_ store: DeviceStore, enroll: Bool = false) {
        guard identity != nil || !store.devices.isEmpty else { return }
        requestEnrollment = requestEnrollment || enroll
        if syncing { repeatSync = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self, weak store] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, let store else { return }
            await sync(store)
        }
    }

    func sync(_ store: DeviceStore) async {
        guard store.loaded, !store.backgrounded, !syncing else { return }
        syncing = true
        let enroll = requestEnrollment
        requestEnrollment = false
        defer {
            syncing = false
            if repeatSync { repeatSync = false; schedule(store) }
        }
        if identity == nil {
            // Only an explicit management grant at pairing can bootstrap an owner.
            // A regular client must remain free to open an invitation instead.
            guard !unavailable, !store.devices.isEmpty else { return }
            await withTaskGroup(of: Void.self) { group in
                for device in store.devices where device.record.workspaceHost == nil {
                    group.addTask { @MainActor in _ = try? await device.refreshHost() }
                }
            }
            guard identity == nil, !Task.isCancelled, !store.backgrounded,
                  store.devices.contains(where: { $0.hostInfo["workspaceEnroll"] == "1" }) else { return }
            do { try create(store) } catch { self.error = error.localizedDescription }
        }
        if owner {
            let devices = store.devices.filter { $0.record.workspaceHost == nil }
            await withTaskGroup(of: Void.self) { group in
                for device in devices {
                    group.addTask { @MainActor in
                        do {
                            let info = try await device.refreshHost()
                            guard let id = info["workspaceHost"] else {
                                self.status[device.record.originKey] = "请升级 Orbit Core"
                                return
                            }
                            if info["unifiedAccess"] == "1" { self.upgraded.insert(id) }
                            else { self.upgraded.remove(id) }
                            if info["workspaceEnroll"] != "1" && info["workspaceOwner"] != "1" &&
                                self.roster?.hosts.contains(where: { $0.id == id }) != true {
                                self.status[device.record.originKey] = "仅本机连接"
                                return
                            }
                            try self.capture(device, id: id)
                            self.status[device.record.originKey] = nil
                        } catch { self.status[device.record.originKey] = error.localizedDescription }
                    }
                }
            }
        }
        guard let r = roster, let state = identity, !store.backgrounded, !Task.isCancelled else {
            requestEnrollment = requestEnrollment || enroll
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for host in r.hosts {
                group.addTask { @MainActor in
                    do {
                        try await self.exchange(host, state: state, store: store, enroll: enroll)
                        if self.owner, self.upgraded.contains(host.id), self.confirmed[host.id] != nil,
                           let core = store.devices.first(where: { $0.record.credentials.origin == host.origin }) {
                            let entries: [AccessEntry]? = try? await core.request("v1/access/policy")
                            self.permissions[host.id] = entries
                        }
                    } catch let failure as OrbitFailure where failure.code == "workspace_denied" && !self.owner {
                        self.confirmed[host.id] = nil
                        self.status[host.id] = "禁止访问"
                        do { try store.forgetSuspended { $0.workspaceHost == host.id } }
                        catch { self.error = error.localizedDescription }
                        if let device = store.devices.first(where: { $0.record.workspaceHost == host.id }) {
                            store.remove(device, reason: "此电脑已禁止访问")
                        }
                    } catch {
                        self.permissions[host.id] = nil
                        self.confirmed[host.id] = nil
                        self.status[host.id] = (error as? URLError).map(OrbitHTTP.connectionMessage) ?? error.localizedDescription
                    }
                }
            }
        }
    }

    private func capture(_ device: Connection, id: String) throws {
        guard device.isPaired, let current = roster else { return }
        var host = SpaceHost(device.record, id: id)
        if let label = identity?.names?[id] {
            host.nickname = label.nickname.isEmpty ? nil : label.nickname
        }
        if let old = current.hosts.first(where: { $0.id == id }),
           old.removed || (host == old && current.ownerDeviceKind != nil) { return }
        _ = try edit { r in
            if let i = r.hosts.firstIndex(where: { $0.id == id }) { r.hosts[i] = host }
            else {
                guard r.hosts.count < 64 else { throw OrbitFailure(message: "电脑数量已达上限。") }
                r.hosts.append(host)
            }
        }
    }

    private func accept(_ envelope: SignedRoster, store: DeviceStore) throws -> SpaceRoster {
        guard var next = identity, let current = roster else { throw CancellationError() }
        let r = try envelope.verified(root: current.root)
        if r.revision > current.revision {
            next.envelope = envelope
            try install(next)
            repeatSync = true
            try store.forgetSuspended { record in
                guard let id = record.workspaceHost, let host = r.hosts.first(where: { $0.id == id }),
                      record.matches(host, identity: .init(root: r.root, member: localKey)) else { return true }
                return !owner && r.clients.first { $0.key == localKey }?.effective(id) != .prompt
            }
            for device in store.devices {
                guard let id = device.record.workspaceHost else { continue }
                guard let host = r.hosts.first(where: { $0.id == id && !$0.removed }),
                      host.origin == device.record.credentials.origin else {
                    store.remove(device, reason: "已取消共享这台电脑。")
                    continue
                }
                let previous = current.hosts.first(where: { $0.id == id })
                if previous != host {
                    try store.update(device, name: host.name, os: host.os,
                                     nickname: host.nickname ?? "", lan: host.lan)
                    if previous?.policy != host.policy { try device.setPolicy(host.policy) }
                }
            }
            applyOrder(to: store)
        }
        return r
    }

    private func pairingProof(host: SpaceHost, device: Connection, state: SpaceIdentity, adopt: Bool = false) throws -> String {
        let hash = SHA256.hash(data: Data(device.record.credentials.ticket.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: state.secret)
        let message = Data((adopt ? "orbit-adopt-v1:\(host.id):\(roster?.root ?? ""):\(hash)" :
                            "orbit-rebind-v1:\(host.id):\(hash)").utf8)
        return try key.signature(for: message).base64EncodedString()
    }

    private func exchange(_ host: SpaceHost, state: SpaceIdentity, store: DeviceStore, enroll: Bool) async throws {
        guard !store.backgrounded, !Task.isCancelled else { throw CancellationError() }
        if !owner && (host.removed || paused(host.id)) { return }
        let device = store.devices.first { $0.record.credentials.origin == host.origin }
        let result: SpaceResponse
        let label = state.names?[host.id]
        let localOrder = state.order
        var sentName: String?
        var sentOrder: Int64?
        var fields: [String: Any] = ["envelope": state.envelope.fields]
        if let device, !host.removed,
           (label?.pending != nil || (localOrder?.pending == true && device.hostInfo["workspaceOrder"] == nil)) {
            let info = try await device.refreshHost()
            guard info["workspaceHost"] == host.id else { throw OrbitFailure(message: "电脑身份不匹配。") }
            if let label, let pending = label.pending, info["workspaceNames"] == "1" {
                sentName = pending
                fields["rename"] = ["host": host.id, "version": label.version, "nickname": pending] as [String: Any]
            }
        }
        let canOrder = device != nil && !host.removed &&
            device?.hostInfo["workspaceOrder"] == "1" && (localOrder?.version ?? 0) > 0
        if label?.pending == nil, let device, let current = roster, !enroll, confirmed[host.id] == current.revision,
           (owner ? device.hostInfo["workspaceHost"] == host.id : device.record.workspaceHost == host.id) {
            let remote: SpaceRevision = try await device.request("v1/workspace")
            let needsOrderPush = canOrder && (localOrder?.version ?? 0) > (remote.hostOrder?.version ?? 0)
            if remote.root == current.root && remote.revision == current.revision && !needsOrderPush {
                promptInbox.receive(remote.quickPromptRequest, root: remote.root, via: device, in: self)
                try receiveName(remote.computerName, for: host, sent: nil, store: store)
                try receiveOrder(remote.hostOrder, sent: nil, store: store)
                return
            }
        }
        if canOrder, let localOrder {
            sentOrder = localOrder.version
            fields["order"] = ["version": localOrder.version, "hosts": localOrder.hosts] as [String: Any]
        }
        if owner {
            guard let device, device.hostInfo["workspaceHost"] == host.id else {
                confirmed[host.id] = nil
                status[host.id] = status[host.record(ticket: "").originKey] ?? "等待管理端连接电脑"
                return
            }
            // An offline computer can first come online long after creation.
            let bind = !host.removed && (enroll || device.hostInfo["workspaceEnroll"] == "1")
            fields["enroll"] = bind
            if bind {
                fields["ownerProof"] = try pairingProof(host: host, device: device, state: state)
            }
            result = try await device.request("v1/workspace", fields)
        } else {
            if let device {
                if device.record.workspaceHost == nil {
                    let info = try await device.refreshHost()
                    guard info["workspaceHost"] == host.id else { throw OrbitFailure(message: "电脑身份不匹配。") }
                    let adopt = info["unifiedAccess"] == "1" && info["manageAccess"] == nil
                    if adopt { fields["adopt"] = true }
                    fields["memberKey"] = localKey
                    fields["memberProof"] = try pairingProof(host: host, device: device, state: state, adopt: adopt)
                } else if device.record.workspaceHost != host.id { throw OrbitFailure(message: "电脑身份不匹配。") }
                do {
                    result = try await device.request("v1/workspace", fields)
                } catch let failure as OrbitFailure where failure.code == "workspace_denied" {
                    if fields["adopt"] as? Bool == true, device.isPaired {
                        store.remove(device, reason: "此电脑已禁止访问")
                    }
                    throw failure
                }
            } else {
                result = try await claim(host, state: state, previous: store.previousPairing(for: host))
            }
        }
        if result.pending == true {
            confirmed[host.id] = nil
            status[host.id] = "配对时未授权共享，请在电脑管理页确认"
            return
        }
        guard let envelope = result.envelope else { throw OrbitFailure(message: "未收到工作空间配置。") }
        let previousRevision = roster?.revision
        let remote = try accept(envelope, store: store)
        guard let current = roster?.hosts.first(where: { $0.id == host.id }) else { return }
        if !owner, result.bound == true, let device, device.record.workspaceHost == nil {
            try store.update(device, workspaceHost: host.id)
            _ = try? await device.refreshHost(force: true)
        } else if !owner, let device, device.record.workspaceHost == host.id,
                  previousRevision != remote.revision || confirmed[host.id] != remote.revision {
            _ = try? await device.refreshHost(force: true)
        }
        if let ticket = result.ticket, !current.removed, !paused(host.id), current.origin == host.origin,
           !store.devices.contains(where: { $0.record.originKey == current.record(ticket: "").originKey }) {
            try store.add(current.record(ticket: ticket), renewedFrom: result.renewedFrom)
        }
        confirmed[host.id] = remote.revision
        if let device {
            promptInbox.receive(result.quickPromptRequest, root: remote.root, via: device, in: self)
        }
        try receiveName(result.computerName, for: current, sent: sentName, store: store)
        try receiveOrder(result.hostOrder, sent: sentOrder, store: store)
        applyOrder(to: store)
        if namePending(current) {
            status[host.id] = result.computerName == nil ? "名称待同步，请升级 Orbit Core" : "名称待同步"
            return
        }
        status[host.id] = current.removed ? "已停止共享" :
            (!owner && device != nil && device?.record.workspaceHost == nil ? "已同步 · 保留独立配对" : "已同步")
    }

    private func claim(_ host: SpaceHost, state: SpaceIdentity, previous: PairedHost?) async throws -> SpaceResponse {
        let router = HostRouter()
        defer { router.reset() }
        var route = host.record(ticket: "")
        if let previous { route.inheritRoute(from: previous) }
        let sessions = try await router.sessions(for: route)
        func post<T: Decodable>(_ fields: [String: Any]) async throws -> T {
            let (data, _) = try await OrbitHTTP.fetch("workspace/claim", fields, at: sessions.endpoint.url,
                                                     ticket: nil, session: sessions.transfers, timeout: 10,
                                                     pairedOrigin: host.origin)
            return try JSONDecoder().decode(T.self, from: data)
        }
        struct Challenge: Decodable { let nonce: String; let host: String; let renewal: String? }
        let challenge: Challenge = try await post(["key": localKey])
        guard challenge.host == host.id, let root = roster?.root else {
            throw OrbitFailure(message: "电脑身份已改变，请在管理端核对。")
        }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: state.secret)
        let proof = try key.signature(for: Data("orbit-claim-v1:\(host.id):\(root):\(challenge.nonce)".utf8))
        var fields: [String: Any] = ["key": localKey, "nonce": challenge.nonce, "proof": proof.base64EncodedString(),
                                     "envelope": state.envelope.fields]
        if challenge.renewal == "1" { fields["previousBinding"] = previous?.ticketBinding }
        return try await post(fields)
    }
}
