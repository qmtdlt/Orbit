import Foundation
import CryptoKit

/// Only confirmed history and listing metadata are cached. A pairing owns its files.
actor OfflineCache {
    struct Transcript: Codable {
        var messages: [Message]
        var cursor: String
    }

    private let directory: URL
    private var active = true

    init(_ host: PairedHost) {
        let scope = host.originKey + "/" + host.credentials.ticket
        directory = URL.cachesDirectory.appending(path: "OrbitHistory", directoryHint: .isDirectory)
            .appending(path: Self.digest(scope), directoryHint: .isDirectory)
    }

    private static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func read<T: Decodable>(_ file: String) -> T? {
        guard active, let data = try? Data(contentsOf: directory.appending(path: file)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to file: String) {
        guard active else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: directory.appending(path: file), options: [.atomic, .completeFileProtection])
        } catch {
            // An evicted or temporarily unavailable cache can be rebuilt from Core.
        }
    }

    func library() -> LibraryIndex? { read("library") }
    func save(_ index: LibraryIndex) { write(index, to: "library") }

    func transcript(_ id: String) -> Transcript? { read(Self.digest(id)) }

    func save(_ messages: [Message], cursor: String, for id: String) {
        guard active else { return }
        // Keep a small first screen. Only a complete snapshot may resume its cursor.
        var budget = 256 * 1024
        var recent: [Message] = []
        var complete = true
        for var message in messages.suffix(100).reversed() {
            let size = message.text.utf8.count
            if size > budget {
                if recent.isEmpty {
                    message.text = "…" + String(decoding: message.text.utf8.suffix(budget), as: UTF8.self)
                    recent.append(message)
                }
                complete = false
                break
            }
            recent.append(message)
            budget -= size
        }
        complete = complete && recent.count == messages.count
        let file = Self.digest(id)
        write(Transcript(messages: recent.reversed(), cursor: complete ? cursor : ""), to: file)
        let key = URLResourceKey.contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [key]) else { return }
        let transcripts = files.filter { $0.lastPathComponent != "library" }
        if transcripts.count > 16 {
            let dated = transcripts.map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
            for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(16) { try? FileManager.default.removeItem(at: url) }
        }
    }

    func forgetTranscript(_ id: String) { try? FileManager.default.removeItem(at: directory.appending(path: Self.digest(id))) }

    func invalidate() {
        active = false
        try? FileManager.default.removeItem(at: directory)
    }
}
