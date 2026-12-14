import CryptoKit
import Foundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

// Only older keychain entries refer to a computer. Resolve the effective
// policy once and write back just the independent clipboard settings.
struct SavedClipPeer: Decodable {
    let policy: ConnectionPolicy
    let address: String
    let needsConfirmation: Bool?
    let hostID: String?

    func independentPolicy(in roster: SpaceRoster, records: [PairedHost]) -> ClipPeer {
        var peer = ClipPeer(policy: policy, address: address, needsConfirmation: needsConfirmation)
        guard let hostID else { return peer }
        guard let host = roster.hosts.first(where: { $0.id == hostID && !$0.removed }),
              let paired = records.first(where: {
                  $0.renewal == nil && $0.credentials.origin == host.origin &&
                  ($0.workspaceHost == nil || $0.workspaceHost == hostID)
              }) else {
            peer.needsConfirmation = true
            return peer
        }
        peer.policy = paired.policy ?? .automatic
        return peer
    }
}

struct ClipFrame: Codable {
    var op: String
    var id: String?
    var at: Int64?
    var kind: String?
    var name: String?
    var size: Int?
    var request: String?
    var offset: Int?
    var data: Data?
    var message: String?
}

struct ClipItem: Identifiable, Equatable {
    enum Kind: String { case text, image, file, clear }

    let id: String
    let at: Int64
    let source: String
    let kind: Kind
    let name: String
    let size: Int

    var offer: ClipFrame { ClipFrame(op: "offer", id: id, at: at, kind: kind.rawValue, name: name, size: size) }
    var title: String {
        switch kind {
        case .text: return "文字"
        case .image: return name.isEmpty ? "图片" : name
        case .file: return name
        case .clear: return ""
        }
    }
    var bytes: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
    var tooLarge: Bool { size > ClipFile.limit }

    static func safeName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
            !name.contains("/") && !name.contains("\\") &&
            !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl }
    }

    static func validText(_ value: String) -> Bool {
        let text = value.lowercased()
        return !text.isEmpty && !text.contains("orbit://") && !text.contains("otpauth://") &&
            !text.contains("private key-----") && !text.contains("#pair=") && !text.contains("easycopy1:") &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("file://")
    }

    func newer(than current: ClipItem?) -> Bool {
        guard let current else { return true }
        return id != current.id && (at > current.at || (at == current.at && id > current.id))
    }

    func mayMirrorPasteboard(from device: WorkspaceDeviceKind?, now: Int64) -> Bool {
        // Other platforms and old offers replayed at reconnect cannot explain
        // a newly changed Apple Universal Clipboard.
        guard kind != .clear, at >= now - 3_000 else { return false }
        return device == .mac || device == .iphone || device == .ipad
    }
}

// Snapshots and downloads are private, short-lived files. A file provider's
// original URL may expire as soon as its completion handler returns.
final class ClipFile: @unchecked Sendable {
    static let limit = 1 << 30
    static let chunk = 256 << 10
    let url: URL
    private let folder: URL
    // A force quit can skip deinit. Only remove this app's clipboard staging
    // directory, before the first snapshot or download of the new process.
    private static let staging: URL = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-clipboard", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        return root
    }()

    init(name: String) throws {
        guard ClipItem.safeName(name) else { throw OrbitFailure(message: "文件名无效。") }
        folder = Self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func part(offset: Int, size: Int) throws -> Data {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        try reader.seek(toOffset: UInt64(offset))
        let count = min(Self.chunk, size - offset)
        let data = try reader.read(upToCount: count) ?? Data()
        guard data.count == count else { throw OrbitFailure(message: "文件已变更，请重新复制。") }
        return data
    }

    func preview(_ kind: ClipItem.Kind) throws -> Data {
        switch kind {
        case .text:
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let prefix = try file.read(upToCount: 4096) ?? Data()
            return Data(String(decoding: prefix, as: UTF8.self).prefix(160).utf8)
        case .image:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 240
                  ] as CFDictionary),
                  let data = UIImage(cgImage: picture).jpegData(compressionQuality: 0.7), data.count <= 96 << 10 else {
                throw OrbitFailure(message: "无法生成图片预览。")
            }
            return data
        default: throw OrbitFailure(message: "此内容不提供预览。")
        }
    }
}

private struct ClipSnapshot {
    let kind: ClipItem.Kind
    let name: String
    let size: Int
    let content: ClipFile?

    static func text(_ value: String) throws -> Self {
        guard ClipItem.validText(value) else {
            throw OrbitFailure(message: "未共享空内容、授权链接或本地路径。")
        }
        let file = try ClipFile(name: "文字.txt")
        let bytes = Data(value.utf8)
        try bytes.write(to: file.url, options: .completeFileProtection)
        return Self(kind: .text, name: "", size: bytes.count, content: file)
    }

    static func copy(_ url: URL, as suggested: String? = nil, image: Bool = false) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size >= 0 else { throw OrbitFailure(message: "只支持单个普通文件。") }
        let name = suggested ?? url.lastPathComponent
        guard ClipItem.safeName(name) else { throw OrbitFailure(message: "文件名无效。") }
        let kind: ClipItem.Kind = image ? .image : .file
        guard size <= ClipFile.limit else { return Self(kind: kind, name: name, size: size, content: nil) }
        let file = try ClipFile(name: name)
        try FileManager.default.copyItem(at: url, to: file.url)
        guard try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else {
            throw OrbitFailure(message: "文件已变更，请重新复制。")
        }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.url.path)
        return Self(kind: kind, name: name, size: size, content: file)
    }
}

@MainActor @Observable final class SharedClipboard {
    struct Member: Identifiable, Hashable {
        let id: String
        let name: String
        var deviceKind: WorkspaceDeviceKind? = nil
        var isOwner: Bool = false
    }

    private(set) var members = [Member]()
    private(set) var selected = [String: ClipPeer]()
    private(set) var online = [String: String]()
    private(set) var localKey = ""
    private(set) var latest: ClipItem?
    private(set) var preview: Data?
    private(set) var previewError: String?
    private(set) var progress: Double?
    private(set) var capturing = false
    var notice: String?

    var current: ClipItem? { latest?.kind == .clear ? nil : latest }
    var remote: ClipItem? { current?.source == localKey ? nil : current }
    var enabled: Bool { selected.values.contains { $0.needsConfirmation != true } }
    func source(_ item: ClipItem) -> String {
        item.source == localKey ? "本机" : members.first { $0.id == item.source }?.name ?? "其他设备"
    }

    @ObservationIgnored private var root = ""
    @ObservationIgnored private var signing: Curve25519.Signing.PrivateKey?
    @ObservationIgnored private var transport: ClipTransport?
    @ObservationIgnored private var activeRoutes = [String: ClipPeer]()
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var pasteCount: Int?
    @ObservationIgnored private var pendingPaste: (count: Int, observedAt: Int64, ready: ContinuousClock.Instant)?
    @ObservationIgnored private var skipPasteUntil = ContinuousClock.now
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var capture: Task<Void, Never>?
    @ObservationIgnored private var content: ClipFile?
    @ObservationIgnored private var waiting = [String: Pending]()
    @ObservationIgnored private var fetchToken: UUID?
    @ObservationIgnored private var previewID: String?
    private var preferenceKey: String { "orbit.clip.v1." + root + "." + localKey }
    private static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    func configure(_ roster: SpaceRoster, signing: Curve25519.Signing.PrivateKey) {
        let key = signing.publicKey.rawRepresentation.base64EncodedString()
        if localKey != key || roster.root != root {
            reset()
            localKey = key
            root = roster.root
            self.signing = signing
            do {
                let saved: [String: SavedClipPeer] = try Vault.read(preferenceKey) ?? [:]
                let migrating = saved.values.contains { $0.hostID != nil }
                let records: [PairedHost] = migrating ? try Vault.read("paired-hosts") ?? [] : []
                selected = saved.mapValues { $0.independentPolicy(in: roster, records: records) }
                if migrating { try Vault.save(selected, key: preferenceKey) }
            } catch {
                selected = [:]
                notice = "无法恢复共享设备设置。请解锁设备后重新打开 Orbit。"
            }
        }
        members = ([Member(id: roster.root, name: "管理端",
                           deviceKind: WorkspaceDeviceKind.client(roster.ownerDeviceKind, name: "管理端"),
                           isOwner: true)] +
            roster.clients.map {
                Member(id: $0.key, name: $0.name,
                       deviceKind: WorkspaceDeviceKind.client($0.deviceKind, name: $0.name))
            }).filter { $0.id != key }
        let allowed = Set(members.map(\.id))
        let valid = selected.filter { allowed.contains($0.key) }
        if valid != selected {
            selected = valid
            do { try Vault.save(valid, key: preferenceKey) }
            catch { Vault.remove(preferenceKey) }
        }
        refresh()
    }

    func leave() {
        Vault.remove(preferenceKey)
        reset()
        root = ""
        localKey = ""
        signing = nil
        members = []
    }

    func set(_ peer: ClipPeer?, for key: String) {
        guard members.contains(where: { $0.id == key }) else { return }
        var next = selected
        next[key] = peer
        do {
            try Vault.save(next, key: preferenceKey)
            selected = next
            notice = nil
            refresh()
        } catch { notice = error.localizedDescription }
    }

    func setForeground(_ value: Bool) {
        foreground = value
        refresh()
    }

    func networkChanged() {
        guard foreground, !activeRoutes.isEmpty, let signing else { return }
        // Keep observing and preparing the current local item across a
        // network change. Its changeCount has already been consumed.
        stopNetwork()
        startNetwork(signing)
    }

    private func reset() {
        selected = [:]
        refresh()
        notice = nil
    }

    private func refresh() {
        let routes = selected.filter { $0.value.needsConfirmation != true }
        if !enabled {
            pasteCount = nil
            skipPasteUntil = .now
            replace(nil)
        } else if let latest, latest.source != localKey && routes[latest.source] == nil {
            replace(nil)
        }
        if !foreground || routes != activeRoutes {
            stop()
        }
        guard foreground, let signing, !routes.isEmpty, transport == nil else { return }
        activeRoutes = routes
        startNetwork(signing)
        if pasteCount == nil { pasteCount = UIPasteboard.general.changeCount }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkPasteboard()
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            }
        }
    }

    private func stop() {
        watcher?.cancel()
        pendingPaste = nil
        capture?.cancel()
        if capturing && latest?.source == localKey { replace(nil) }
        capturing = false
        stopNetwork()
        activeRoutes.removeAll()
    }

    private func startNetwork(_ signing: Curve25519.Signing.PrivateKey) {
        let network = ClipTransport(root: root, signing: signing, peers: activeRoutes, owner: self)
        transport = network
        network.start()
    }

    private func stopNetwork() {
        transport?.stop()
        transport = nil
        online.removeAll()
        cancelRequests()
    }

    private func checkPasteboard() {
        guard UIApplication.shared.applicationState == .active,
              let previous = pasteCount else { return }
        let count = UIPasteboard.general.changeCount
        guard count != previous else { return }

        // Universal Clipboard and an Orbit offer can arrive in either order.
        // Only inspect the change count until the offer has had time to arrive.
        let now = ContinuousClock.now
        if now < skipPasteUntil {
            skipPasteUntil = now
            pasteCount = count
            pendingPaste = nil
            return
        }
        guard let pendingPaste, pendingPaste.count == count else {
            let observedAt = max(Self.now, (latest?.at ?? 0) + 1)
            self.pendingPaste = (count, observedAt, now.advanced(by: .milliseconds(1500)))
            return
        }
        guard now >= pendingPaste.ready else { return }
        // Don't give a delayed read a newer timestamp than a copy that won
        // while waiting for a possible Universal Clipboard notification.
        if let latest, latest.at > pendingPaste.observedAt {
            pasteCount = count
            self.pendingPaste = nil
            return
        }
        publishPasteboard()
    }

    private func consumePasteboardChange() {
        pendingPaste = nil
        skipPasteUntil = .now
        pasteCount = enabled ? UIPasteboard.general.changeCount : nil
    }

    func publishPasteboard() {
        guard transport != nil else { notice = "请先开启有效的共享设备。"; return }
        let board = UIPasteboard.general
        consumePasteboardChange()
        guard board.numberOfItems == 1, let provider = board.itemProviders.first else {
            invalidateLocalCopy()
            notice = board.numberOfItems > 1 ? "一次只能共享一个项目。" : "未读取到内容，请允许粘贴或选择文件。"
            return
        }
        let types = provider.registeredTypeIdentifiers
        if let type = types.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            let suffix = UTType(type)?.preferredFilenameExtension ?? "png"
            var name = provider.suggestedName ?? "图片"
            if (name as NSString).pathExtension.isEmpty { name += "." + suffix }
            importProvider(provider, type: type, name: name, image: true)
        } else if types.contains(UTType.fileURL.identifier) {
            // Never dereference an arbitrary file:// string from another app.
            // Require a provider-backed payload or an explicit document pick.
            guard let type = types.first(where: {
                guard let value = UTType($0) else { return false }
                return value.conforms(to: .data) && !value.conforms(to: .url) && !value.conforms(to: .text)
            }) else {
                invalidateLocalCopy()
                notice = "无法读取文件，请点“选择文件共享”。"
                return
            }
            importProvider(provider, type: type, name: provider.suggestedName, image: false)
        } else if let text = board.string ?? board.url?.absoluteString {
            publishText(text)
        } else if let type = types.first(where: { UTType($0)?.conforms(to: .data) == true }) {
            importProvider(provider, type: type, name: provider.suggestedName, image: false)
        } else {
            invalidateLocalCopy()
            notice = "无法读取剪贴板，请允许粘贴或选择文件。"
        }
    }

    func publishFile(_ url: URL) {
        consumePasteboardChange()
        publish { try await Task.detached { try ClipSnapshot.copy(url) }.value }
    }

    func copyText(_ value: String, privateLink: Bool = false) {
        let board = UIPasteboard.general
        var options: [UIPasteboard.OptionsKey: Any] = [:]
        if privateLink { options[.expirationDate] = Date().addingTimeInterval(120) }
        if enabled { options[.localOnly] = true }
        board.setItems([[UTType.utf8PlainText.identifier: value]], options: options)

        // We already have the text. Skip the external pasteboard read and its delay.
        guard enabled else { return }
        consumePasteboardChange()
        guard !privateLink, transport != nil else { return }
        publishText(value)
    }

    private func publishText(_ value: String) {
        publish { try await Task.detached { try ClipSnapshot.text(value) }.value }
    }

    private func importProvider(_ provider: NSItemProvider, type: String, name: String?, image: Bool) {
        publish {
            try await withCheckedThrowingContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    do {
                        guard let url else { throw error ?? OrbitFailure(message: "无法读取剪贴板，请选择文件。") }
                        continuation.resume(returning: try ClipSnapshot.copy(url, as: name, image: image))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
    }

    private func publish(_ snapshot: @escaping () async throws -> ClipSnapshot) {
        guard transport != nil else { notice = "请先开启有效的共享设备。"; return }
        capture?.cancel()
        content = nil
        capturing = true
        notice = nil
        let at = max(Self.now, (latest?.at ?? 0) + 1)
        let id = UUID().uuidString.lowercased()
        capture = Task {
            defer { if !Task.isCancelled { capturing = false } }
            do {
                let value = try await snapshot()
                guard !Task.isCancelled else { return }
                let item = ClipItem(id: id, at: at, source: localKey, kind: value.kind, name: value.name, size: value.size)
                guard item.newer(than: latest) else { return }
                replace(item, file: value.content)
                transport?.broadcast(item.offer)
            } catch {
                guard !Task.isCancelled else { return }
                if at > (latest?.at ?? 0) { invalidateLocalCopy() }
                notice = error.localizedDescription
            }
        }
    }

    func clear() {
        consumePasteboardChange()
        clearSharedItem()
    }

    private func invalidateLocalCopy() {
        // A denied paste or unsupported local format must not erase a
        // different device's valid offer.
        capture?.cancel()
        capturing = false
        if current?.source == localKey { clearSharedItem() }
    }

    private func clearSharedItem() {
        capture?.cancel()
        capturing = false
        let item = ClipItem(id: UUID().uuidString.lowercased(), at: max(Self.now, (latest?.at ?? 0) + 1),
                            source: localKey, kind: .clear, name: "", size: 0)
        replace(item)
        transport?.broadcast(item.offer)
    }

    private func replace(_ item: ClipItem?, file: ClipFile? = nil) {
        cancelRequests()
        content = file
        latest = item
        preview = nil
        previewID = nil
        previewError = nil
    }

    func connected(_ channel: ClipChannel) {
        online[channel.peer] = ClipPeer.isTailnet(channel.address) ? "Tailscale" : "局域网"
        if let latest, latest.source == localKey, !capturing {
            Task { try? await channel.send(latest.offer) }
        }
    }

    func connectionID(for item: ClipItem) -> ObjectIdentifier? {
        guard online[item.source] != nil, let channel = transport?.channel(item.source) else { return nil }
        return ObjectIdentifier(channel)
    }

    func disconnected(_ channel: ClipChannel) {
        online[channel.peer] = nil
        if channel.peer == latest?.source { cancelRequests() }
    }

    func received(_ frame: ClipFrame, on channel: ClipChannel) async throws {
        guard transport?.channel(channel.peer) === channel else { throw CancellationError() }
        switch frame.op {
        case "ping": break
        case "offer":
            guard let id = frame.id, UUID(uuidString: id)?.uuidString.lowercased() == id,
                  let at = frame.at, at > 0, at <= Self.now + 300_000,
                  let kind = ClipItem.Kind(rawValue: frame.kind ?? ""),
                  let size = frame.size, size >= 0, kind != .clear || size == 0 else { return }
            let name = frame.name ?? ""
            guard kind == .file ? ClipItem.safeName(name) : name.isEmpty || ClipItem.safeName(name) else { return }
            let item = ClipItem(id: id, at: at, source: channel.peer, kind: kind, name: name, size: size)
            if item.newer(than: latest) {
                let device = members.first { $0.id == channel.peer }?.deviceKind
                skipPasteUntil = .now
                if item.mayMirrorPasteboard(from: device, now: Self.now) {
                    if let pendingPaste {
                        pasteCount = pendingPaste.count
                        self.pendingPaste = nil
                    } else {
                        skipPasteUntil = .now.advanced(by: .seconds(3))
                    }
                }
                replace(item)
            }
        case "get", "preview":
            guard let id = frame.id, UUID(uuidString: id) != nil, let token = frame.request, UUID(uuidString: token) != nil,
                  let offset = frame.offset, offset >= 0 else { return }
            var reply = ClipFrame(op: "error", id: id, request: token, offset: offset, message: "共享内容已更新。")
            if let item = current, item.source == localKey, item.id == id, !item.tooLarge, let content,
               offset < item.size || (item.size == 0 && offset == 0), frame.op != "preview" || offset == 0 {
                do {
                    let bytes = try await Task.detached(priority: .userInitiated) {
                        if frame.op == "preview" { return try content.preview(item.kind) }
                        return try content.part(offset: offset, size: item.size)
                    }.value
                    if item == current, self.content === content {
                        reply = ClipFrame(op: "data", id: id, request: token, offset: offset, data: bytes)
                    }
                } catch { reply.message = "无法读取共享内容。" }
            }
            guard transport?.channel(channel.peer) === channel else { return }
            try await channel.send(reply)
        case "data", "error":
            guard let request = frame.request, let pending = waiting[request], pending.channel === channel,
                  pending.id == frame.id, current?.id == frame.id, pending.offset == frame.offset else { return }
            if frame.op == "data", let data = frame.data {
                finish(request, .success(data))
            } else {
                finish(request, .failure(OrbitFailure(message: "来源设备无法提供此内容，请重新复制。")))
            }
        default: break
        }
    }

    private struct Pending {
        let id: String
        let channel: ClipChannel
        let offset: Int
        let timeout: Task<Void, Never>
        let callback: CheckedContinuation<Data, Error>
    }

    private func finish(_ request: String, _ result: Result<Data, Error>) {
        guard let pending = waiting.removeValue(forKey: request) else { return }
        pending.timeout.cancel()
        pending.callback.resume(with: result)
    }

    private func cancelRequests() {
        for key in Array(waiting.keys) { finish(key, .failure(CancellationError())) }
        fetchToken = nil
        progress = nil
        previewID = nil
    }

    private func request(_ item: ClipItem, offset: Int, preview: Bool) async throws -> Data {
        try Task.checkCancellation()
        guard item == current, let channel = transport?.channel(item.source) else {
            throw OrbitFailure(message: "来源设备离线，请在来源设备上打开 Orbit。")
        }
        let token = UUID().uuidString.lowercased()
        let frame = ClipFrame(op: preview ? "preview" : "get", id: item.id, request: token, offset: offset)
        let bytes: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeout = Task {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    finish(token, .failure(OrbitFailure(message: "取用超时，请重试。")))
                }
                waiting[token] = Pending(id: item.id, channel: channel, offset: offset, timeout: timeout, callback: continuation)
                Task {
                    do { try await channel.send(frame) }
                    catch { finish(token, .failure(OrbitFailure(message: "来源设备已断开。"))) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(token, .failure(CancellationError())) }
        }
        try Task.checkCancellation()
        guard current == item, transport?.channel(item.source) === channel else { throw CancellationError() }
        guard preview ? bytes.count <= 96 << 10 : bytes.count == min(ClipFile.chunk, item.size - offset) else {
            throw OrbitFailure(message: "共享内容不完整，请重新复制。")
        }
        return bytes
    }

    func loadPreview(for item: ClipItem) async {
        guard !item.tooLarge, preview == nil, item == remote, item.kind == .text || item.kind == .image,
              online[item.source] != nil, previewID == nil else { return }
        let identity = UUID().uuidString
        previewID = identity
        previewError = nil
        defer { if previewID == identity { previewID = nil } }
        do {
            let bytes = try await request(item, offset: 0, preview: true)
            guard previewID == identity else { return }
            if item.kind == .text {
                guard bytes.count <= 4096, let text = String(data: bytes, encoding: .utf8), ClipItem.validText(text) else {
                    throw OrbitFailure(message: "文字预览无效。")
                }
            } else {
                try Self.checkImage(bytes, maxPixels: 1_000_000)
            }
            preview = bytes
        } catch {
            if !Task.isCancelled && previewID == identity { previewError = "暂时无法预览" }
        }
    }

    static func checkImage(_ bytes: Data, maxPixels: Int = 40_000_000) throws {
        guard let image = CGImageSourceCreateWithData(bytes as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maxPixels / height else {
            throw OrbitFailure(message: "图片无效或超过 4000 万像素，无法添加到对话。")
        }
    }

    func download(_ item: ClipItem) async throws -> ClipFile {
        guard !item.tooLarge else { throw OrbitFailure(message: "超过 1 GiB，无法取用。") }
        guard item == current, foreground else { throw CancellationError() }
        if item.source == localKey, let content { return content }
        guard progress == nil else { throw OrbitFailure(message: "正在取用共享内容，请稍候。") }
        let token = UUID()
        fetchToken = token
        progress = 0
        defer { if fetchToken == token { progress = nil; fetchToken = nil } }
        let name = item.kind == .text ? "文字.txt" : item.name.isEmpty ? "图片.png" : item.name
        let file = try ClipFile(name: name)
        let writer = try ClipWriter(url: file.url)
        var offset = 0
        repeat {
            let bytes = try await request(item, offset: offset, preview: false)
            offset += bytes.count
            try await writer.append(bytes, final: offset == item.size)
            try Task.checkCancellation()
            guard current == item, fetchToken == token, foreground else { throw CancellationError() }
            progress = Double(offset) / Double(max(item.size, 1))
        } while offset < item.size
        return file
    }

    func copyToPasteboard(_ item: ClipItem, file: ClipFile) throws {
        guard item == current, foreground else { throw CancellationError() }
        guard item.size <= 20 << 20 else { throw OrbitFailure(message: "内容较大，请存储到“文件”。") }
        let data = try Data(contentsOf: file.url)
        let board = UIPasteboard.general
        switch item.kind {
        case .text:
            guard let text = String(data: data, encoding: .utf8), ClipItem.validText(text) else {
                throw OrbitFailure(message: "内容无效或包含授权信息。")
            }
            board.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
        case .image:
            try Self.checkImage(data)
            guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(image) else { throw OrbitFailure(message: "图片无效。") }
            board.setItems([[type as String: data]], options: [.localOnly: true])
        default: return
        }
        consumePasteboardChange()
    }
}

private actor ClipWriter {
    private let handle: FileHandle
    init(url: URL) throws {
        try Data().write(to: url, options: .completeFileProtection)
        handle = try FileHandle(forWritingTo: url)
    }

    func append(_ bytes: Data, final: Bool) throws {
        try handle.write(contentsOf: bytes)
        if final { try handle.close() }
    }
}
