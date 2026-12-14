import Foundation
import Observation
import Network
import Security
import OSLog
import CryptoKit

struct OrbitFailure: LocalizedError {
    let message: String
    var status = 0
    var code: String?
    var errorDescription: String? { message }
}

enum Vault {
    static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.qmtdlt.OrbitMobile",
         kSecAttrAccount as String: key]
    }
    static func load<T: Decodable>(_ key: String) -> T? {
        try? read(key)
    }
    static func read<T: Decodable>(_ key: String) throws -> T? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw OrbitFailure(message: "无法读取钥匙串，请解锁后重试。")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
    static func save<T: Encodable>(_ item: T, key: String) throws {
        let data = try JSONEncoder().encode(item)
        let q = query(key)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = q
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            attributes[kSecValueData as String] = data
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw OrbitFailure(message: "无法保存到本机钥匙串，请解锁后重试。") }
    }
    static func remove(_ key: String) { try? delete(key) }
    static func delete(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw OrbitFailure(message: "无法删除钥匙串中的配置，请解锁后重试。")
        }
    }
}

struct Credentials: Codable, Equatable {
    let origin: URL
    let ticket: String
}

struct Invitation {
    let origin: URL
    let token: String
    init(_ input: String) throws {
        guard var c = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "https", c.host?.isEmpty == false,
              c.user == nil, c.password == nil, c.query == nil, ["", "/"].contains(c.path),
              let fragment = c.fragment, fragment.hasPrefix("pair=") else {
            throw OrbitFailure(message: "请使用电脑生成的完整 HTTPS 配对链接。")
        }
        token = String(fragment.dropFirst(5))
        guard !token.isEmpty, token.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw OrbitFailure(message: "配对链接缺少有效邀请码。")
        }
        c.fragment = nil
        c.path = ""
        guard let url = c.url else { throw OrbitFailure(message: "主机地址无效。") }
        origin = url
    }
}

enum OrbitHTTP {
    static let log = Logger(subsystem: "com.qmtdlt.OrbitMobile", category: "network")

    // Route templates keep device addresses, session IDs and attachment IDs out of diagnostics.
    static func route(_ path: String) -> String {
        var parts = path.split(separator: "/").map(String.init)
        if parts.count >= 3 && ["projects", "sessions"].contains(parts[1]) { parts[2] = "{id}" }
        if parts.count == 5 && parts[3] == "images" { parts[4] = "{image}" }
        return parts.joined(separator: "/")
    }

    static func makeSession(for endpoint: OrbitEndpoint? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 105
        config.timeoutIntervalForResource = 150
        if endpoint?.isLAN == true {
            config.allowsCellularAccess = false
            config.connectionProxyDictionary = [:]
        }
        return URLSession(configuration: config, delegate: NoRedirect(endpoint: endpoint), delegateQueue: nil)
    }

    private static let pairingSession = makeSession()

    // Only these requests can be interrupted and replayed. A POST to the same
    // project sessions URL as a GET creates a conversation.
    static func readTimeout(_ path: String, body: [String: Any]?) -> TimeInterval? {
        switch (route(path), body == nil) {
        case ("v1/host", true), ("v1/sessions/{id}/writer", true): return 7
        case ("v1/sessions/{id}/images/{image}", true), ("v1/sessions/{id}/reply-image", false): return 45
        case ("v1/sessions/{id}/outbox/file", false): return 105
        case ("v1/conversations", true), ("v1/projects", true), ("v1/projects/{id}/sessions", true): return 30
        case ("v1/sessions/{id}/live", false): return 32 // Core waits up to 20s for a change.
        case ("v1/sessions/{id}/side", false) where body?["action"] as? String == "read": return 15
        case ("v1/sessions/{id}/updates", false):
            return (body?["cursor"] as? String)?.isEmpty == false ? 15 : 45
        default: return nil
        }
    }

    static func retryBody(_ path: String, _ body: [String: Any]?) -> [String: Any]? {
        guard route(path) == "v1/sessions/{id}/live", var fields = body else { return body }
        // Keep the epoch and offset for a delta, but do not wait for a new event.
        fields["after"] = 0
        return fields
    }

    static func connectionMessage(_ error: URLError) -> String {
        switch error.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot:
            return "无法验证电脑的 HTTPS 证书（\(error.code.rawValue)），请检查 Tailscale 和电脑端口。"
        case .secureConnectionFailed: return "与电脑建立 TLS 连接失败（\(error.code.rawValue)）。"
        case .timedOut: return "等待电脑响应超时。"
        case .notConnectedToInternet: return "当前网络不可用。"
        default: return "到电脑的连接中断（\(error.code.rawValue)）。"
        }
    }

    static func pair<T: Decodable>(_ path: String, _ body: [String: Any], at origin: URL) async throws -> T {
        let (data, _) = try await fetch(path, body, at: origin, ticket: nil)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func fetch(_ path: String, _ body: [String: Any]?, at origin: URL, ticket: String?,
                      session: URLSession? = nil, timeout: TimeInterval = 105,
                      pairedOrigin: URL? = nil, audio: Data? = nil, video: VideoChunk? = nil) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        var req = URLRequest(url: origin.appendingPathComponent(path))
        req.timeoutInterval = timeout
        if let ticket {
            req.setValue("__Host-orbit-device=" + ticket, forHTTPHeaderField: "Cookie")
        }
        if body != nil || audio != nil || video != nil {
            req.httpMethod = "POST"
            req.setValue((pairedOrigin ?? origin).absoluteString, forHTTPHeaderField: "Origin")
            req.setValue("1", forHTTPHeaderField: "X-Orbit-Permissions")
            if let video {
                video.apply(to: &req)
            } else if let audio {
                req.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
                req.httpBody = audio
            } else if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
            }
        }
        let started = ProcessInfo.processInfo.systemUptime
        let route = route(path)
        let data: Data, response: URLResponse
        do {
            try Task.checkCancellation()
            (data, response) = try await (session ?? pairingSession).data(for: req)
        } catch {
            let failure = error as NSError
            if !Task.isCancelled && (error as? URLError)?.code != .cancelled {
                let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError
                log.error("route=\(route, privacy: .public) duration_ms=\(ms) error=\(failure.domain, privacy: .public)/\(failure.code, privacy: .public) cause=\(cause?.domain ?? "-", privacy: .public)/\(cause?.code ?? 0, privacy: .public)")
            }
            throw error
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw OrbitFailure(message: "电脑响应无效。") }
        let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        log.debug("route=\(route, privacy: .public) duration_ms=\(ms) status=\(http.statusCode)")
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode([String: String].self, from: data)
            let message = detail?["error"] ?? "连接失败（HTTP \(http.statusCode)）"
            log.error("route=\(route, privacy: .public) duration_ms=\(ms) status=\(http.statusCode)")
            throw OrbitFailure(message: message, status: http.statusCode, code: detail?["code"])
        }
        return (data, http)
    }
}

// A request retains its sessions while encoding its body and awaiting a response.
// Retiring a generation must not invalidate a pending upload before data(for:) starts.
@MainActor final class HostSessions {
    enum Channel {
        case live, history, other
        init(_ path: String) {
            switch OrbitHTTP.route(path) {
            case "v1/sessions/{id}/live": self = .live
            case "v1/sessions/{id}/updates": self = .history
            default: self = .other
            }
        }
    }

    final class Reader {
        let session: URLSession
        init(_ endpoint: OrbitEndpoint) { session = OrbitHTTP.makeSession(for: endpoint) }
        deinit { session.finishTasksAndInvalidate() }
    }

    private var reads = [Channel: Reader]()
    let endpoint: OrbitEndpoint
    let transfers: URLSession

    init(_ endpoint: OrbitEndpoint) {
        self.endpoint = endpoint
        transfers = OrbitHTTP.makeSession(for: endpoint)
    }

    func checkReady(timeout: TimeInterval) async throws {
        var request = URLRequest(url: endpoint.url.appendingPathComponent("orbit/ready"))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (_, response) = try await reader(.other).session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        // The previous Core has no readiness route after a rollback.
        guard status == 204 || (!endpoint.isLAN && status == 404) else { throw URLError(.badServerResponse) }
    }

    func reader(_ channel: Channel) -> Reader {
        if let reader = reads[channel] { return reader }
        let reader = Reader(endpoint)
        reads[channel] = reader
        return reader
    }

    // Requests retain their own reader until data(for:) has returned.
    func retire(_ channel: Channel, reader: Reader) {
        if reads[channel] === reader { reads[channel] = nil }
    }

    func cancelReads(only target: Channel? = nil) {
        for (channel, reader) in reads where target == nil || target == channel {
            reader.session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }

    deinit {
        transfers.finishTasksAndInvalidate()
    }
}

struct PairedHost: Codable, Equatable {
    let credentials: Credentials
    var name: String?
    var nickname: String?
    var os: String?

    var pushRegistered: Bool?
    var policy: ConnectionPolicy?
    var lan: LANIdentity?
    var workspaceHost: String?

    // Kept in the local keychain only. A retired credential must not be reused
    // for HTTP, even if its original storage namespace survives ticket rotation.
    var originalScope: String?
    var promptScope: String?
    var writeScope: String?
    var renewal: Renewal?
    struct Renewal: Codable, Equatable {
        let root, member: String
    }
    var dataKey: String { originalScope ?? credentials.ticket }
    var promptKey: String { promptScope ?? dataKey }

    var ticketBinding: String {
        SHA256.hash(data: Data(credentials.ticket.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func matches(_ host: SpaceHost, identity: Renewal) -> Bool {
        renewal == identity && workspaceHost == host.id && !host.removed && credentials.origin == host.origin
    }

    mutating func inheritRoute(from previous: PairedHost) {
        policy = previous.policy ?? policy
        if previous.lan?.key == lan?.key { lan?.lastAddress = previous.lan?.lastAddress }
    }

    mutating func inheritData(from previous: PairedHost, renewedFrom: String?) -> Bool {
        guard previous.ticketBinding == renewedFrom, workspaceHost != nil,
              previous.workspaceHost == workspaceHost, previous.credentials.origin == credentials.origin else { return false }
        originalScope = previous.dataKey
        promptScope = previous.promptScope
        writeScope = previous.writeScope
        nickname = previous.nickname ?? nickname
        inheritRoute(from: previous)
        return true
    }

    // A write grant can be revoked and reissued without changing the ticket.
    // Never let a previous pending send cross that boundary.
    mutating func updateWriteScope(_ value: String?) -> Bool {
        guard let value, value != writeScope else { return false }
        let changed = writeScope != nil || value == "read"
        writeScope = value
        if changed { promptScope = UUID().uuidString }
        return changed
    }

    var originKey: String {
        let url = credentials.origin
        return (url.host ?? "").lowercased() + ":" + String(url.port ?? 443)
    }
}

struct SessionPreferences {
    static let modelKeys: Set<String> = ["model", "reasoning_effort", "fast-mode"]
    struct Choice {
        fileprivate let id = UUID()
        let fields: [String: String]
    }
    @MainActor private static var latestChoice: [String: UUID] = [:]
    private let prefix: String
    private let modeKey: String
    private let defaults: UserDefaults

    init(host: PairedHost, agent: ProjectAgent, defaults: UserDefaults = .standard) {
        // Preserve existing model and effort keys. Approval belongs to one pairing only.
        let prefix = agent == .antigravity ? "orbit.last.agy." : "orbit.last."
        let scope = Data((host.originKey + "/" + host.promptKey).utf8)
        self.prefix = prefix
        modeKey = prefix + "mode." + Data(SHA256.hash(data: scope)).base64EncodedString()
        self.defaults = defaults
    }

    // Capture the whole visible combination at the tap. A later reply from
    // another conversation must never overwrite this choice.
    @MainActor func beginChoice(_ key: String, value: String, options: [Option]) -> Choice? {
        guard Self.modelKeys.contains(key) else { return nil }
        var values = [key: value]
        for option in options where Self.modelKeys.contains(option.id) && option.id != key && !option.currentValue.isEmpty {
            values[option.id] = option.currentValue
        }
        let choice = Choice(fields: values)
        Self.latestChoice[prefix] = choice.id
        return choice
    }

    @MainActor func confirmChoice(_ choice: Choice) {
        guard Self.latestChoice[prefix] == choice.id else { return }
        defaults.set(choice.fields, forKey: prefix + "modelOptions")
        Self.latestChoice[prefix] = nil
    }

    func rememberApproval(_ value: String) { defaults.set(value, forKey: modeKey) }
    func discardApproval() { defaults.removeObject(forKey: modeKey) }

    var creationFields: [String: String] {
        if let saved = defaults.dictionary(forKey: prefix + "modelOptions") as? [String: String] {
            return saved.filter { Self.modelKeys.contains($0.key) }
        }
        // Read pre-upgrade preferences until the next manual selection.
        var fields: [String: String] = [:]
        for key in ["model", "reasoning_effort"] {
            fields[key] = defaults.string(forKey: prefix + key)
        }
        return fields
    }

    func restoreFields(creation: [String: String]? = nil) -> [String: String] {
        var fields = (creation ?? [:]).filter { Self.modelKeys.contains($0.key) }
        fields["mode"] = defaults.string(forKey: modeKey)
        return fields
    }

    static func requestFields(_ fields: [String: String], capabilities: [String: String]) -> [String: String] {
        fields.filter { key, _ in
            if key == "requestId" { return true }
            guard capabilities["sessionDefaults"] == "1" else { return false }
            if key == "fast-mode" { return capabilities["sessionFastMode"] == "1" }
            return key == "model" || key == "reasoning_effort"
        }
    }
}

@MainActor @Observable final class DeviceStore {
    let history = RecentHistory()
    let workspace = Workspace()
    private(set) var devices: [Connection] = []
    // Save suspended and active pairings together. A crash cannot publish a
    // rotated ticket without its namespace or expose a suspended connection.
    @ObservationIgnored private var suspended: [PairedHost] = []
    private(set) var loaded = false
    var notice: String?

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var previousPath: NWPath?
    @ObservationIgnored private(set) var backgrounded = false
    @ObservationIgnored private var recovery: Task<Void, Never>?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                defer { self.previousPath = path }
                guard let previous = self.previousPath, previous != path else { return }
                self.workspace.clipboard.networkChanged()
                if path.status != .satisfied {
                    self.recovery?.cancel()
                    for device in self.devices { device.suspendRouting() }
                    return
                }
                self.scheduleRecovery()
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }

    func setBackgrounded(_ background: Bool) {
        if !background && !backgrounded {
            // The local-network permission sheet can cause inactive → active
            // without a background transition or an NWPath change.
            for device in devices { device.retryLANDiscovery() }
            return
        }
        backgrounded = background
        if background {
            recovery?.cancel()
            for device in devices { device.suspendRouting() }
        } else {
            for device in devices { device.refreshHostAfterSync() }
        }
    }

    private func scheduleRecovery() {
        guard !backgrounded else { return }
        recovery?.cancel()
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            for device in self?.devices ?? [] { device.recoverConnection() }
            if let self { self.workspace.schedule(self) }
        }
    }

    func restore() {
        guard !loaded else { return }
        do {
            let records: [PairedHost]
            if let saved: [PairedHost] = try Vault.read("paired-hosts") {
                records = saved
            } else if let old: Credentials = try Vault.read("paired") {
                records = [PairedHost(credentials: old)]
                try Vault.save(records, key: "paired-hosts")
            } else {
                records = []
            }
            Vault.remove("paired")
            suspended = records.filter { $0.renewal != nil }
            devices = records.filter { $0.renewal == nil }.map { Connection(record: $0, store: self) }
            loaded = true
            notice = nil
            do {
                try workspace.restore()
                workspace.applyOrder(to: self)
            }
            catch { workspace.error = error.localizedDescription }
        } catch { notice = error.localizedDescription }
    }

    fileprivate func suspend(_ device: Connection) {
        guard device.isPaired, let root = workspace.roster?.root, !workspace.localKey.isEmpty,
              device.record.workspaceHost != nil else { return }
        var retired = device.record
        retired.renewal = .init(root: root, member: workspace.localKey)
        let next = devices.filter { $0 !== device }
        do {
            try Vault.save(next.map(\.record) + suspended + [retired], key: "paired-hosts")
            suspended.append(retired)
            devices = next
            device.suspendForRenewal()
            notice = "正在重新确认电脑访问权限。"
        } catch { notice = error.localizedDescription }
    }

    func previousPairing(for host: SpaceHost) -> PairedHost? {
        guard let root = workspace.roster?.root else { return nil }
        let identity = PairedHost.Renewal(root: root, member: workspace.localKey)
        return suspended.first { $0.matches(host, identity: identity) }
    }

    func forgetSuspended(where remove: (PairedHost) -> Bool) throws {
        let removed = suspended.filter(remove)
        guard !removed.isEmpty else { return }
        let next = suspended.filter { !remove($0) }
        try Vault.save(devices.map(\.record) + next, key: "paired-hosts")
        suspended = next
        for record in removed {
            Connection(record: record, store: self).discardCache()
            history.forget(host: record.originKey)
        }
    }

    func add(_ newRecord: PairedHost, renewedFrom: String? = nil) throws {
        var record = newRecord
        guard loaded else { throw OrbitFailure(message: "请先解锁并重新读取设备列表。") }
        if let existing = devices.first(where: { $0.record.credentials == record.credentials }) {
            try update(existing, name: record.name, os: record.os, lan: record.lan)
            return
        }
        let previous = suspended.first { $0.originKey == record.originKey }
        var continuity = false
        if let previous, let roster = workspace.roster,
           let host = roster.hosts.first(where: { $0.id == record.workspaceHost }),
           previous.matches(host, identity: .init(root: roster.root, member: workspace.localKey)) {
            continuity = record.inheritData(from: previous, renewedFrom: renewedFrom)
        }
        let connection = Connection(record: record, store: self)
        let replaced = devices.first { $0.record.originKey == record.originKey }
        var next = devices
        if let index = next.firstIndex(where: { $0.record.originKey == record.originKey }) {
            connection.record.nickname = next[index].record.nickname
            if record.lan != nil || next[index].policy != .lanOnly {
                connection.record.policy = next[index].record.policy
            }
            next[index] = connection
        } else {
            next.append(connection)
        }
        let waiting = suspended.filter { $0.originKey != record.originKey }
        try Vault.save(next.map(\.record) + waiting, key: "paired-hosts")
        suspended = waiting
        devices = next
        if let previous, !continuity {
            Connection(record: previous, store: self).discardCache()
            history.forget(host: previous.originKey)
        }
        replaced?.discardCache()
        notice = nil
        workspace.schedule(self, enroll: workspace.owner)
    }

    func remove(_ device: Connection, reason: String? = nil) {
        guard devices.contains(where: { $0 === device }) else { return }
        let record = device.record
        let next = devices.filter { $0 !== device }
        do {
            if reason == nil, let id = record.workspaceHost {
                try workspace.pause(id, paused: true, store: self)
            }
            try Vault.save(next.map(\.record) + suspended, key: "paired-hosts")
            devices = next
            device.discardCache()
            history.forget(host: record.originKey)
            if reason == nil, record.pushRegistered == true {
                Task { await device.unregisterPushAfterRemoval() }
            }
            notice = reason
        } catch { notice = error.localizedDescription }
    }

    func update(_ device: Connection, name: String? = nil, os: String? = nil, pushRegistered: Bool? = nil,
                nickname: String? = nil, policy: ConnectionPolicy? = nil, lan: LANIdentity? = nil,
                workspaceHost: String? = nil, writeScope: String? = nil) throws {
        guard let index = devices.firstIndex(where: { $0 === device }) else { throw CancellationError() }
        var record = device.record
        record.name = name?.isEmpty == false ? name : record.name
        record.os = os?.isEmpty == false ? os : record.os
        record.pushRegistered = pushRegistered ?? record.pushRegistered
        record.policy = policy ?? record.policy
        record.lan = lan ?? record.lan
        record.workspaceHost = workspaceHost ?? record.workspaceHost
        let changedGrant = record.updateWriteScope(writeScope)
        if let nickname {
            let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            record.nickname = trimmed.isEmpty ? nil : trimmed
        }
        guard record != device.record else { return }
        var records = devices.map(\.record)
        records[index] = record
        try Vault.save(records + suspended, key: "paired-hosts")
        if changedGrant {
            devices[index] = Connection(record: record, store: self)
            device.invalidatePrompts()
            device.suspendRouting()
            throw CancellationError()
        }
        device.record = record
        if workspace.owner && (nickname != nil || policy != nil) { workspace.schedule(self) }
    }

    func reorder(_ orderedIDs: [UUID]) throws {
        guard loaded else { throw OrbitFailure(message: "请先解锁并重新读取设备列表。") }
        let byID = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        var next = [Connection]()
        var seen = Set<UUID>()
        for id in orderedIDs {
            if let device = byID[id], seen.insert(id).inserted {
                next.append(device)
            }
        }
        for device in devices where seen.insert(device.id).inserted {
            next.append(device)
        }
        guard next.map(\.id) != devices.map(\.id) else { return }
        try Vault.save(next.map(\.record) + suspended, key: "paired-hosts")
        devices = next
    }

    func applyWorkspaceOrder(_ orderedHostIDs: [String], roster: SpaceRoster) {
        guard loaded, devices.count > 1, !orderedHostIDs.isEmpty else { return }
        let rank = Dictionary(uniqueKeysWithValues: orderedHostIDs.enumerated().map { ($1, $0) })
        let indexed = devices.enumerated().map { index, device -> (Connection, Int, Int) in
            let wsID = device.record.workspaceHost
                ?? device.hostInfo["workspaceHost"]
                ?? roster.hosts.first(where: { !$0.removed && $0.origin == device.record.credentials.origin })?.id
            return (device, wsID.flatMap { rank[$0] } ?? Int.max, index)
        }
        let next = indexed.sorted { lhs, rhs in
            lhs.1 != rhs.1 ? lhs.1 < rhs.1 : lhs.2 < rhs.2
        }.map(\.0)
        guard next.map(\.id) != devices.map(\.id) else { return }
        do {
            try Vault.save(next.map(\.record) + suspended, key: "paired-hosts")
            devices = next
        } catch {
            notice = error.localizedDescription
        }
    }
}

@MainActor @Observable final class Connection: Identifiable {
    let id = UUID()
    fileprivate(set) var record: PairedHost
    @ObservationIgnored private weak var store: DeviceStore?
    var name: String {
        if let space = store?.workspace, let host = space.computer(for: self) { return space.title(host) }
        if let nickname = record.nickname, !nickname.isEmpty { return nickname }
        if let name = record.name, !name.isEmpty { return name }
        return record.credentials.origin.host ?? "电脑"
    }
    let cache: OfflineCache
    let activity: ConversationActivity
    let unconfirmed: UnconfirmedFiles
    let chatImages = ChatImageStore()
    var cachedLibrary: HostLibrary?
    @ObservationIgnored var libraryRequest: Task<HostLibrary, Error>?
    @ObservationIgnored var libraryUpdated: Date?
    @ObservationIgnored var libraryRevision = 0
    @ObservationIgnored var restoredLibrary = false
    private(set) var hostInfo: [String: String] = [:]
    @ObservationIgnored private var hostUpdated: Date?
    @ObservationIgnored private var hostRequest: Task<[String: String], Error>?
    // Reopening a chat must not reconcile an edit before the remove completes.
    @ObservationIgnored var queueEditsInFlight = Set<String>()
    @ObservationIgnored var pendingRequestIDs = [String: String]()
    // Only used after a local write failure when another draft already occupies
    // the composer, or the chat was closed before the failure arrived.
    @ObservationIgnored var unsavedPrompts = [String: PendingPrompt]()
    // A quick reopen must not reuse a lease while the previous page is releasing it.
    @ObservationIgnored var closingChats = [String: Task<Void, Never>]()
    // Keep unsent choices across navigation, scoped to the current writer lease.
    var nextTurnSettings: [String: (lease: String, values: [String: String])] = [:]
    // Keep polling separate from uploads and commands. A bad connection to one
    // computer must not interrupt a send, or the connection to another computer.
    private let router = HostRouter()
    var policy: ConnectionPolicy { record.policy ?? .automatic }
    var lanReady: Bool { record.lan != nil }
    var workspaceSSH: SpaceSSH? {
        store?.workspace.roster?.hosts.first {
            !$0.removed && $0.origin == record.credentials.origin
        }?.ssh
    }
    var routeLabel: String? { router.label }
    var connectedLANAddress: String? {
        guard router.label != nil, let endpoint = router.active?.endpoint, endpoint.isLAN else { return nil }
        return endpoint.url.host
    }
    // A replaced read connection invalidates the last live status even while
    // fetch is transparently retrying the request on the new connection.
    private(set) var readGeneration = 0
    private(set) var refreshGeneration = 0
    private(set) var agents: [ProjectAgent]?
    private(set) var modern = false
    private(set) var multiImage = false
    private(set) var chatFiles = false
    private(set) var chatDelivery = false
    private(set) var outboxSendNow = false
    private(set) var htmlPreview = false

    init(record: PairedHost, store: DeviceStore) {
        self.record = record
        cache = OfflineCache(record)
        activity = ConversationActivity(record)
        unconfirmed = UnconfirmedFiles(record.credentials, scope: record.promptKey)
        self.store = store
    }

    private(set) var awaitingRenewal = false

    fileprivate func suspendForRenewal() {
        awaitingRenewal = true
        libraryRequest?.cancel()
        hostRequest?.cancel()
        router.reset()
    }

    fileprivate func invalidatePrompts(removingCache: Bool = false) {
        for agent in ProjectAgent.allCases {
            SessionPreferences(host: record, agent: agent).discardApproval()
        }
        let visits = store?.history.conversations.ids.filter { $0.host == record.originKey }.map(\.item) ?? []
        let sessions = Set(visits).union(cachedLibrary?.index.sessions.map(\.id) ?? [])
            .union(pendingRequestIDs.keys).union(queueEditsInFlight)
        unconfirmed.discard(legacySessions: sessions)
        queueEditsInFlight.removeAll()
        pendingRequestIDs.removeAll()
        unsavedPrompts.removeAll()
        nextTurnSettings.removeAll()
        Task { [cache, unconfirmed] in
            if let index = await cache.library() {
                let remaining = Set(index.sessions.map(\.id)).subtracting(sessions)
                if !remaining.isEmpty { unconfirmed.discard(legacySessions: remaining) }
            }
            if removingCache { await cache.invalidate() }
        }
    }

    func discardCache() {
        Vault.remove(record.sshKey)
        invalidatePrompts(removingCache: true)
        activity.discard()
        chatImages.invalidate()
        libraryRequest?.cancel()
        hostRequest?.cancel()
        router.reset()
        cachedLibrary = nil
    }

    var refreshInFlight: Bool { hostRequest != nil || libraryRequest != nil }

    func setPolicy(_ policy: ConnectionPolicy) throws {
        guard isPaired, let store else { throw CancellationError() }
        guard policy != self.policy else { return }
        guard policy != .lanOnly || lanReady else {
            throw OrbitFailure(message: "请先通过 Tailscale 连接已更新的 Orbit Core。")
        }
        try store.update(self, policy: policy)
        reconnect()
        refreshHostAfterSync()
    }

    // Explicit retry must not join the very request the user is trying to escape.
    func reconnect() {
        guard isPaired else { return }
        refreshGeneration += 1
        libraryRequest?.cancel()
        hostRequest?.cancel()
        libraryRequest = nil
        hostRequest = nil
        replaceSessions()
    }

    fileprivate func recoverConnection() {
        guard isPaired else { return }
        replaceSessions()
        refreshHostAfterSync()
    }

    fileprivate func suspendRouting() {
        replaceSessions()
    }

    fileprivate func retryLANDiscovery() {
        guard lanReady, policy != .tailscaleOnly else { return }
        if router.active == nil {
            // The permission alert may have outlasted the discovery window.
            // Wake pre-dispatch waiters so they can retry with the new grant.
            replaceSessions()
            refreshHostAfterSync()
        } else {
            router.considerLAN(for: record, force: true)
        }
    }

    private func replaceSessions() {
        readGeneration += 1
        hostUpdated = nil
        libraryUpdated = nil
        router.reset()
        OrbitHTTP.log.info("Recreated host network sessions")
    }

    func restoreAgents(_ names: [String]?) {
        if agents == nil, let names { agents = names.compactMap(ProjectAgent.init(rawValue:)) }
    }

    func refreshHostAfterSync() {
        // A cached chat may recover before the initial capability request.
        guard hostUpdated == nil, hostRequest == nil, isPaired else { return }
        Task { _ = try? await refreshHost() }
    }

    @discardableResult
    func refreshHost(force: Bool = false) async throws -> [String: String] {
        if let hostRequest { return try await hostRequest.value }
        if !force, let hostUpdated, Date().timeIntervalSince(hostUpdated) < 30 { return hostInfo }
        let generation = refreshGeneration
        let task = Task { try await self.loadHost() }
        hostRequest = task
        defer { if generation == refreshGeneration { hostRequest = nil } }
        return try await task.value
    }

    private func loadHost() async throws -> [String: String] {
        let info: [String: String] = try await request("v1/host")
        try Task.checkCancellation()
        let reported = (info["agent"] ?? "").split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
        let known = ProjectAgent.allCases.filter { reported.contains($0.rawValue) }
        agents = known.isEmpty ? [.codex] : known
        modern = info["mobileProtocol"] == "2"
        multiImage = info["multiImage"] == "1"
        chatFiles = info["chatFiles"] == "1"
        chatDelivery = info["chatDelivery"] == "1"
        outboxSendNow = info["outboxSendNow"] == "1"
        htmlPreview = info["htmlPreview"] == "1"
        let lan = LANIdentity(info: info, previous: record.lan)
        let changed = lan != nil && lan != record.lan
        try store?.update(self, name: info["name"], os: info["os"], lan: lan, writeScope: info["writeScope"])
        router.considerLAN(for: record, force: changed)
        hostInfo = info
        hostUpdated = Date()
        return info
    }

    func newSessionFields(id: String = UUID().uuidString, agent: ProjectAgent = .codex) -> [String: String] {
        // Keep the full initial selection for the first lease on older hosts.
        var fields = SessionPreferences(host: record, agent: agent).creationFields
        fields["requestId"] = id
        return fields
    }

    func registerPush(_ token: String, showDetails: Bool = false) async throws {
        var fields: [String: Any] = ["token": token]
        if showDetails { fields["details"] = true }
        let _: Bool = try await request("v1/push", fields)
        try store?.update(self, name: nil, os: nil, pushRegistered: !token.isEmpty)
    }

    fileprivate func unregisterPushAfterRemoval() async {
        defer { router.reset() }
        guard let sessions = try? await router.sessions(for: record) else { return }
        _ = try? await OrbitHTTP.fetch("v1/push", ["token": ""], at: sessions.endpoint.url,
                                       ticket: record.credentials.ticket, session: sessions.transfers,
                                       pairedOrigin: record.credentials.origin)
    }

    func request<T: Decodable>(_ path: String, _ body: [String: Any]? = nil) async throws -> T {
        let (data, _) = try await fetch(path, body)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func speech(_ text: String, voice: String) async throws -> Data {
        if hostInfo["speech"] != "1" {
            let info = try await refreshHost(force: true)
            guard info["speech"] == "1" else {
                throw OrbitFailure(message: "这台电脑未启用 OpenAI 朗读。请更新 Orbit Core、配置 API 密钥并允许此设备提问。")
            }
        }
        let (audio, response) = try await fetch("v1/speech", ["text": text, "voice": voice])
        guard response.mimeType == "audio/wav", !audio.isEmpty else {
            throw OrbitFailure(message: "电脑未返回有效的朗读音频。")
        }
        return audio
    }

    func transcribe(_ audio: Data) async throws -> String {
        struct Transcript: Decodable { let text: String }
        let (data, _) = try await fetch("v1/transcriptions", audio: audio)
        return try JSONDecoder().decode(Transcript.self, from: data).text
    }

    private func monitorRead(_ path: String, on sessions: HostSessions) -> Task<Void, Never>? {
        guard policy == .automatic, lanReady,
              path == "v1/host" || path == "v1/conversations" || path.hasSuffix("/updates"),
              sessions.endpoint.isLAN || LANDiscovery.hasLocalInterface else { return nil }
        return Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            if !sessions.endpoint.isLAN, self?.router.active?.endpoint.isLAN == true {
                // A slow remote response can be normal for a large history.
                // Abandon it only if the old connection also fails readiness.
                do { try await sessions.checkReady(timeout: 2) }
                catch { if !Task.isCancelled { sessions.cancelReads() } }
                return
            }
            self?.router.checkAfterStall(sessions) { [weak self] in
                self?.router.failed(sessions, invalidate: true)
                self?.readGeneration += 1
            }
        }
    }

    func fetch(_ path: String, _ body: [String: Any]? = nil, audio: Data? = nil,
               video: VideoChunk? = nil) async throws -> (Data, HTTPURLResponse) {
        // A submitted recording may already have incurred a charge. Use the
        // normal paired transfer channel, never the automatic read retry.
        let readTimeout = audio == nil && video == nil ? OrbitHTTP.readTimeout(path, body: body) : nil
        let channel = HostSessions.Channel(path)
        var timeout = readTimeout ?? (["v1/workspace", "v1/workspace/invite", QuickPromptTransfer.path,
                                       "v1/access", "v1/access/policy"].contains(path) ? 10 : 105)
        var retry = false
        var reselected = false
        while true {
            guard isPaired, store?.backgrounded == false, !Task.isCancelled else { throw CancellationError() }
            let generation = router.generation
            let current: HostSessions
            do {
                current = try await router.sessions(for: record)
                guard generation == router.generation else { throw URLError(.networkConnectionLost) }
            } catch {
                // A path change before dispatch is safe even for commands.
                guard generation != router.generation, !reselected, !Task.isCancelled else { throw error }
                reselected = true
                continue
            }
            guard isPaired, !Task.isCancelled else { throw CancellationError() }
            let reader = readTimeout == nil ? nil : current.reader(channel)
            let monitor = reader == nil ? nil : monitorRead(path, on: current)
            defer {
                monitor?.cancel()
                withExtendedLifetime((current, reader)) {}
            }
            let session = reader?.session ?? current.transfers
            let fields = retry ? OrbitHTTP.retryBody(path, body) : body
            do {
                let result = try await OrbitHTTP.fetch(path, fields, at: current.endpoint.url,
                                                       ticket: record.credentials.ticket, session: session, timeout: timeout,
                                                       pairedOrigin: record.credentials.origin, audio: audio, video: video)
                guard isPaired, !Task.isCancelled else { throw CancellationError() }
                if readTimeout != nil, generation != router.generation { throw URLError(.cancelled) }
                router.connected(current)
                if case let .lan(url, key) = current.endpoint, var lan = record.lan, lan.key == key,
                   router.active === current, lan.lastAddress != url.host {
                    lan.lastAddress = url.host
                    try? store?.update(self, lan: lan)
                }
                return result
            } catch let error as OrbitFailure {
                if readTimeout != nil, generation != router.generation {
                    // In particular, a late session_missing must not erase a new transcript.
                    guard !retry else { throw URLError(.cancelled) }
                    retry = true
                    continue
                } else if error.status == 401 {
                    if record.workspaceHost != nil, let store {
                        store.suspend(self)
                        store.workspace.schedule(store)
                    } else {
                        store?.remove(self, reason: "这台电脑需要重新配对。")
                    }
                }
                throw error
            } catch let error as URLError {
                guard isPaired, !Task.isCancelled else { throw CancellationError() }
                let stillCurrent = router.active === current
                // A failed write may already have reached Core. Invalidate its
                // path for subsequent work, but never dispatch the write twice.
                if stillCurrent {
                    let invalidate = current.endpoint.isLAN || (policy == .automatic && lanReady)
                    router.failed(current, invalidate: invalidate)
                    if invalidate {
                        readGeneration += 1
                    } else {
                        guard error.code != .cancelled else { throw error }
                        if let reader { current.retire(channel, reader: reader) }
                        if channel == .live { readGeneration += 1 }
                    }
                }
                guard reader != nil, !retry else { throw error }
                retry = true
                // An expired cursor can turn a small delta into a full replay.
                // Give that one retry the Core's complete history-read budget.
                if error.code == .timedOut, path.hasSuffix("/updates") {
                    _ = try await refreshHost()
                    timeout = 105
                }
                if stillCurrent && router.active != nil { try await Task.sleep(for: .milliseconds(350)) }
            }
        }
    }

    var isPaired: Bool { store?.devices.contains { $0 === self } == true }
}
