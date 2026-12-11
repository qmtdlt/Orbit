import Foundation
import Observation
import Security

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

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum OrbitHTTP {
    private static let network: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 105
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func pair<T: Decodable>(_ path: String, _ body: [String: Any], at origin: URL) async throws -> T {
        let (data, _) = try await fetch(path, body, at: origin, ticket: nil)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func fetch(_ path: String, _ body: [String: Any]?, at origin: URL, ticket: String?) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: origin.appendingPathComponent(path))
        if let ticket {
            req.setValue("__Host-orbit-device=" + ticket, forHTTPHeaderField: "Cookie")
        }
        if let body {
            req.httpMethod = "POST"
            req.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await network.data(for: req)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw OrbitFailure(message: "电脑响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode([String: String].self, from: data)
            let message = detail?["error"] ?? "连接失败（HTTP \(http.statusCode)）"
            throw OrbitFailure(message: message, status: http.statusCode, code: detail?["code"])
        }
        return (data, http)
    }
}

struct PairedHost: Codable {
    let credentials: Credentials
    var name: String?
    var os: String?

    var originKey: String {
        let url = credentials.origin
        return (url.host ?? "").lowercased() + ":" + String(url.port ?? 443)
    }
}

@MainActor @Observable final class DeviceStore {
    private(set) var devices: [Connection] = []
    private(set) var loaded = false
    var notice: String?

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
        let connection = Connection(record: record, store: self)
        var next = devices
        if let index = next.firstIndex(where: { $0.record.originKey == record.originKey }) {
            next[index] = connection
        } else {
            next.append(connection)
        }
        try Vault.save(next.map(\.record), key: "paired-hosts")
        devices = next
        notice = nil
    }

    func remove(_ device: Connection, reason: String? = nil) {
        guard devices.contains(where: { $0 === device }) else { return }
        let next = devices.filter { $0 !== device }
        do {
            try Vault.save(next.map(\.record), key: "paired-hosts")
            devices = next
            notice = reason
        } catch { notice = error.localizedDescription }
    }

    func update(_ device: Connection, name: String?, os: String?) throws {
        guard let index = devices.firstIndex(where: { $0 === device }) else { throw CancellationError() }
        var record = device.record
        record.name = name?.isEmpty == false ? name : record.name
        record.os = os?.isEmpty == false ? os : record.os
        guard record.name != device.record.name || record.os != device.record.os else { return }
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
        if let name = record.name, !name.isEmpty { return name }
        return record.credentials.origin.host ?? "电脑"
    }
    private(set) var modern = false
    private(set) var chatDelivery = false
    private(set) var htmlPreview = false

    init(record: PairedHost, store: DeviceStore) {
        self.record = record
        self.store = store
    }

    @discardableResult
    func refreshHost() async throws -> [String: String] {
        let info: [String: String] = try await request("v1/host")
        modern = info["mobileProtocol"] == "2"
        chatDelivery = info["chatDelivery"] == "1"
        htmlPreview = info["htmlPreview"] == "1"
        try store?.update(self, name: info["name"], os: info["os"])
        return info
    }

    func request<T: Decodable>(_ path: String, _ body: [String: Any]? = nil) async throws -> T {
        let (data, _) = try await fetch(path, body)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func fetch(_ path: String, _ body: [String: Any]? = nil) async throws -> (Data, HTTPURLResponse) {
        guard isPaired else { throw CancellationError() }
        do {
            let result = try await OrbitHTTP.fetch(path, body, at: record.credentials.origin, ticket: record.credentials.ticket)
            guard isPaired else { throw CancellationError() }
            return result
        } catch let error as OrbitFailure {
            if error.status == 401 { store?.remove(self, reason: "\(name) 需要重新配对。") }
            throw error
        }
    }

    private var isPaired: Bool { store?.devices.contains { $0 === self } == true }
}
