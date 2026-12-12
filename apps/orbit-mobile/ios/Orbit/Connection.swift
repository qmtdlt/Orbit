import Foundation
import Observation
import Network
import Security
import OSLog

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
    static func remove(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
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

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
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

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 105
        config.timeoutIntervalForResource = 150
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private static let pairingSession = makeSession()

    // Only these requests can be interrupted and replayed. A POST to the same
    // project sessions URL as a GET creates a conversation.
    static func readTimeout(_ path: String, body: [String: Any]?) -> TimeInterval? {
        switch (route(path), body == nil) {
        case ("v1/host", true): return 7
        case ("v1/sessions/{id}/images/{image}", true), ("v1/sessions/{id}/reply-image", false): return 45
        case ("v1/sessions/{id}/outbox/file", false): return 105
        case ("v1/conversations", true), ("v1/projects", true), ("v1/projects/{id}/sessions", true): return 30
        case ("v1/sessions/{id}/live", false): return 32 // Core waits up to 20s for a change.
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
                      session: URLSession? = nil, timeout: TimeInterval = 105) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        var req = URLRequest(url: origin.appendingPathComponent(path))
        req.timeoutInterval = timeout
        if let ticket {
            req.setValue("__Host-orbit-device=" + ticket, forHTTPHeaderField: "Cookie")
        }
        if let body {
            req.httpMethod = "POST"
            req.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("1", forHTTPHeaderField: "X-Orbit-Permissions")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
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
@MainActor private final class HostSessions {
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
        let session = OrbitHTTP.makeSession()
        deinit { session.finishTasksAndInvalidate() }
    }

    private var reads = [Channel: Reader]()
    let transfers = OrbitHTTP.makeSession()

    func reader(_ channel: Channel) -> Reader {
        if let reader = reads[channel] { return reader }
        let reader = Reader()
        reads[channel] = reader
        return reader
    }

    // Requests retain their own reader until data(for:) has returned.
    func retire(_ channel: Channel, reader: Reader) {
        if reads[channel] === reader { reads[channel] = nil }
    }

    func cancelReads() {
        for reader in reads.values {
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

    var originKey: String {
        let url = credentials.origin
        return (url.host ?? "").lowercased() + ":" + String(url.port ?? 443)
    }
}

@MainActor @Observable final class DeviceStore {
    let history = RecentHistory()
    private(set) var devices: [Connection] = []
    private(set) var loaded = false
    var notice: String?

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var previousPath: NWPath?
    @ObservationIgnored private var backgrounded = false
    @ObservationIgnored private var recovery: Task<Void, Never>?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                defer { self.previousPath = path }
                guard let previous = self.previousPath, previous != path, path.status == .satisfied else { return }
                self.scheduleRecovery()
            }
        }
        monitor.start(queue: .main)
    }

    deinit { monitor.cancel() }

    func setBackgrounded(_ background: Bool) {
        guard backgrounded != background else { return }
        backgrounded = background
        if background { recovery?.cancel() }
        else { scheduleRecovery() }
    }

    private func scheduleRecovery() {
        guard !backgrounded else { return }
        recovery?.cancel()
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            for device in self?.devices ?? [] { device.recoverConnection() }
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
            devices = records.map { Connection(record: $0, store: self) }
            loaded = true
            notice = nil
        } catch { notice = error.localizedDescription }
    }

    func add(_ record: PairedHost) throws {
        guard loaded else { throw OrbitFailure(message: "请先解锁并重新读取设备列表。") }
        if let existing = devices.first(where: { $0.record.credentials == record.credentials }) {
            try update(existing, name: record.name, os: record.os)
            return
        }
        let connection = Connection(record: record, store: self)
        let replaced = devices.first { $0.record.originKey == record.originKey }
        var next = devices
        if let index = next.firstIndex(where: { $0.record.originKey == record.originKey }) {
            connection.record.nickname = next[index].record.nickname
            next[index] = connection
        } else {
            next.append(connection)
        }
        try Vault.save(next.map(\.record), key: "paired-hosts")
        devices = next
        replaced?.discardCache()
        notice = nil
    }

    func remove(_ device: Connection, reason: String? = nil) {
        guard devices.contains(where: { $0 === device }) else { return }
        let record = device.record
        let next = devices.filter { $0 !== device }
        do {
            try Vault.save(next.map(\.record), key: "paired-hosts")
            devices = next
            device.discardCache()
            history.forget(host: record.originKey)
            if reason == nil, record.pushRegistered == true {
                Task { _ = try? await OrbitHTTP.fetch("v1/push", ["token": ""], at: record.credentials.origin, ticket: record.credentials.ticket) }
            }
            notice = reason
        } catch { notice = error.localizedDescription }
    }

    func update(_ device: Connection, name: String? = nil, os: String? = nil, pushRegistered: Bool? = nil, nickname: String? = nil) throws {
        guard let index = devices.firstIndex(where: { $0 === device }) else { throw CancellationError() }
        var record = device.record
        record.name = name?.isEmpty == false ? name : record.name
        record.os = os?.isEmpty == false ? os : record.os
        record.pushRegistered = pushRegistered ?? record.pushRegistered
        if let nickname {
            let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            record.nickname = trimmed.isEmpty ? nil : trimmed
        }
        guard record != device.record else { return }
        var records = devices.map(\.record)
        records[index] = record
        try Vault.save(records, key: "paired-hosts")
        device.record = record
    }
}

@MainActor @Observable final class Connection: Identifiable {
    let id = UUID()
    fileprivate(set) var record: PairedHost
    @ObservationIgnored private weak var store: DeviceStore?
    var name: String {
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
    // Keep polling separate from uploads and commands. A bad connection to one
    // computer must not interrupt a send, or the connection to another computer.
    @ObservationIgnored private var network = HostSessions()
    @ObservationIgnored private var lastReset: TimeInterval?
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
        unconfirmed = UnconfirmedFiles(record.credentials)
        self.store = store
    }

    func discardCache() {
        activity.discard()
        let visits = store?.history.conversations.ids.filter { $0.host == record.originKey }.map(\.item) ?? []
        let sessions = Set(visits).union(cachedLibrary?.index.sessions.map(\.id) ?? [])
            .union(pendingRequestIDs.keys).union(queueEditsInFlight)
        unconfirmed.discard(legacySessions: sessions)
        chatImages.invalidate()
        queueEditsInFlight.removeAll()
        pendingRequestIDs.removeAll()
        libraryRequest?.cancel()
        hostRequest?.cancel()
        network.cancelReads()
        cachedLibrary = nil
        Task { [cache, unconfirmed] in
            if let index = await cache.library() {
                let remaining = Set(index.sessions.map(\.id)).subtracting(sessions)
                if !remaining.isEmpty { unconfirmed.discard(legacySessions: remaining) }
            }
            await cache.invalidate()
        }
    }

    var refreshInFlight: Bool { hostRequest != nil || libraryRequest != nil }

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
        let now = ProcessInfo.processInfo.systemUptime
        if let lastReset, now - lastReset < 1 { return }
        replaceSessions()
        refreshHostAfterSync()
    }

    private func replaceSessions() {
        readGeneration += 1
        lastReset = ProcessInfo.processInfo.systemUptime
        hostUpdated = nil
        libraryUpdated = nil
        network.cancelReads()
        network = HostSessions()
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
        try store?.update(self, name: info["name"], os: info["os"])
        hostInfo = info
        hostUpdated = Date()
        return info
    }

    func newSessionFields(id: String = UUID().uuidString) -> [String: String] {
        var fields = ["requestId": id]
        if hostInfo["sessionDefaults"] == "1" {
            for key in ["model", "reasoning_effort"] {
                fields[key] = UserDefaults.standard.string(forKey: "orbit.last." + key)
            }
        }
        return fields
    }

    func registerPush(_ token: String) async throws {
        let _: Bool = try await request("v1/push", ["token": token])
        try store?.update(self, name: nil, os: nil, pushRegistered: !token.isEmpty)
    }

    func request<T: Decodable>(_ path: String, _ body: [String: Any]? = nil) async throws -> T {
        let (data, _) = try await fetch(path, body)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func fetch(_ path: String, _ body: [String: Any]? = nil) async throws -> (Data, HTTPURLResponse) {
        let readTimeout = OrbitHTTP.readTimeout(path, body: body)
        let channel = HostSessions.Channel(path)
        var timeout = readTimeout ?? 105
        var retry = false
        while true {
            guard isPaired, !Task.isCancelled else { throw CancellationError() }
            let current = network
            let reader = readTimeout == nil ? nil : current.reader(channel)
            defer { withExtendedLifetime((current, reader)) {} }
            let session = reader?.session ?? current.transfers
            let fields = retry ? OrbitHTTP.retryBody(path, body) : body
            do {
                let result = try await OrbitHTTP.fetch(path, fields, at: record.credentials.origin,
                                                       ticket: record.credentials.ticket, session: session, timeout: timeout)
                guard isPaired, !Task.isCancelled else { throw CancellationError() }
                if readTimeout != nil, current !== network { throw URLError(.cancelled) }
                return result
            } catch let error as OrbitFailure {
                if error.status == 401 {
                    store?.remove(self, reason: "这台电脑需要重新配对。")
                } else if readTimeout != nil, current !== network {
                    // In particular, a late session_missing must not erase a new transcript.
                    guard !retry else { throw URLError(.cancelled) }
                    retry = true
                    continue
                }
                throw error
            } catch let error as URLError {
                guard isPaired, !Task.isCancelled else { throw CancellationError() }
                guard let reader, !retry else { throw error }
                let stillCurrent = current === network
                if stillCurrent {
                    guard error.code != .cancelled else { throw error }
                    current.retire(channel, reader: reader)
                    if channel == .live { readGeneration += 1 }
                }
                retry = true
                // An expired cursor can turn a small delta into a full replay.
                // Give that one retry the Core's complete history-read budget.
                if error.code == .timedOut, path.hasSuffix("/updates") {
                    _ = try await refreshHost()
                    timeout = 105
                }
                if stillCurrent { try await Task.sleep(for: .milliseconds(350)) }
            }
        }
    }

    var isPaired: Bool { store?.devices.contains { $0 === self } == true }
}
