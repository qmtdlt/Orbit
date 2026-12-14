import CoreTransferable
import CryptoKit
import Foundation
import UniformTypeIdentifiers

// Keep a protected file for the lifetime of a draft. A pending send takes a
// second hard link so removing a queue entry never invalidates a live draft.
final class VideoSource: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: url) }

    func create() throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete]) else {
            throw OrbitFailure(message: "无法保存视频，请检查 iPhone 可用空间。")
        }
        return try FileHandle(forWritingTo: url)
    }

    func read(offset: Int, count: Int) async throws -> Data {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw OrbitFailure(message: "视频文件不完整，请重新选择。")
        }
        return data
    }
}

struct DraftVideo: Codable, Sendable {
    static let maxSize = 512_000_000
    static let chunkSize = 1 << 20
    let id: String
    let size: Int
    var source: VideoSource?
    enum CodingKeys: String, CodingKey { case id, size }

    static func digest(_ hash: SHA256) -> String {
        hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func importMovie(_ url: URL) throws -> DraftFile {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0 else {
            throw OrbitFailure(message: "无法读取所选视频。")
        }
        guard size <= maxSize else {
            throw OrbitFailure(message: "单个原视频最多 512 MB，请选择较短的片段。")
        }
        guard ["mov", "mp4", "m4v", "webm"].contains(url.pathExtension.lowercased()) else {
            throw OrbitFailure(message: "请选择 MOV、MP4、M4V 或 WebM 视频。")
        }
        let source = VideoSource()
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let output = try source.create()
        defer { try? output.close() }
        var hash = SHA256()
        var copied = 0
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            copied += chunk.count
            guard copied <= size else { throw OrbitFailure(message: "视频已变化，请重新选择。") }
            hash.update(data: chunk)
            try output.write(contentsOf: chunk)
        }
        guard copied == size else { throw OrbitFailure(message: "视频读取不完整，请重新选择。") }
        try output.synchronize()
        let video = DraftVideo(id: digest(hash), size: size, source: source)
        return DraftFile(name: url.lastPathComponent, data: Data(), video: video)
    }

    static func download(core: Connection, base: String, lease: String, message: String, index: Int,
                         id: String?, size: Int) async throws -> DraftVideo {
        guard let id, size > 0, size <= maxSize else { throw OrbitFailure(message: "排队视频信息无效。") }
        let source = VideoSource()
        let handle = try source.create()
        defer { try? handle.close() }
        var offset = 0
        var hash = SHA256()
        while offset < size {
            try Task.checkCancellation()
            let chunk = try await core.fetch(base + "outbox/file",
                ["lease": lease, "id": message, "index": index, "offset": offset]).0
            guard chunk.count == min(chunkSize, size - offset) else {
                throw OrbitFailure(message: "视频分块不完整，请重试。")
            }
            hash.update(data: chunk)
            try handle.write(contentsOf: chunk)
            offset += chunk.count
        }
        guard digest(hash) == id else { throw OrbitFailure(message: "视频校验失败，已保留排队消息。") }
        try handle.synchronize()
        return DraftVideo(id: id, size: size, source: source)
    }
}

// Read the picker-owned URL while the transfer is active. Never ask Photos
// for a Data representation or run an export session over the original.
struct PickedMovie: Transferable {
    let file: DraftFile
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            PickedMovie(file: try DraftVideo.importMovie(received.file))
        }
    }
}

extension PendingPrompt.Encoded {
    // Publish the manifest and all video links together. Existing pending,
    // first-message, edit and unpair cleanup can remove the entire package.
    func saveVideoPackage(_ manifest: Data, to target: URL) throws {
        let manager = FileManager.default
        let folder = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        for (index, file) in files.enumerated() {
            guard let video = file.video else { continue }
            guard let source = video.source else { throw OrbitFailure(message: "找不到原视频。") }
            try manager.linkItem(at: source.url, to: folder.appendingPathComponent("video-\(index)"))
        }
        try manifest.write(to: folder.appendingPathComponent("prompt.json"), options: [.atomic, .completeFileProtection])
        if manager.fileExists(atPath: target.path) {
            _ = try manager.replaceItemAt(target, withItemAt: folder)
        } else {
            try manager.moveItem(at: folder, to: target)
        }
    }
}

struct VideoChunk: Sendable {
    let lease: String
    let index: Int
    let video: DraftVideo
    let offset: Int
    let bytes: Data

    func apply(to request: inout URLRequest) {
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(lease, forHTTPHeaderField: "X-Orbit-Lease")
        request.setValue(String(index), forHTTPHeaderField: "X-Orbit-Index")
        request.setValue(String(video.size), forHTTPHeaderField: "X-Orbit-Size")
        request.setValue(video.id, forHTTPHeaderField: "X-Orbit-SHA256")
        request.setValue(String(offset), forHTTPHeaderField: "X-Orbit-Offset")
        request.httpBody = bytes
    }
}

extension Chat {
    @MainActor
    func uploadVideos(_ files: [DraftFile], lease: String) async throws {
        let videos = files.compactMap(\.video)
        guard !videos.isEmpty else { return }
        guard !isAntigravity, core.hostInfo["chatVideoChunks"] == "1" else {
            throw OrbitFailure(message: "请更新电脑端 Orbit Core 后再发送原视频。")
        }
        let limit = min(DraftVideo.maxSize, Int(core.hostInfo["chatVideoBytes"] ?? "") ?? DraftVideo.maxSize)
        guard videos.allSatisfy({ $0.size > 0 && $0.size <= limit }) else {
            throw OrbitFailure(message: "视频大小超出这台电脑的限制，请重新选择。")
        }
        let total = videos.reduce(0) { $0 + $1.size }
        struct Ack: Decodable { let offset: Int }
        var uploaded = 0
        videoProgress = 0
        defer { videoProgress = nil }
        for (index, file) in files.enumerated() {
            guard let video = file.video else { continue }
            guard let source = video.source else {
                throw OrbitFailure(message: "原视频不可用，请重新选择。")
            }
            var offset = 0
            var probe = true
            var retries = 0
            while offset < video.size {
                try Task.checkCancellation()
                guard writer.lease == lease else { throw OrbitFailure(message: "连接已更新，请重试上传。") }
                let count = min(DraftVideo.chunkSize, video.size - offset)
                let bytes = probe ? Data() : try await source.read(offset: offset, count: count)
                let part = VideoChunk(lease: lease, index: index, video: video, offset: offset, bytes: bytes)
                do {
                    let data = try await core.fetch(base + "video", video: part).0
                    let ack = try JSONDecoder().decode(Ack.self, from: data)
                    guard (0...video.size).contains(ack.offset), probe || ack.offset == offset + count else {
                        throw OrbitFailure(message: "视频上传进度不一致，请重试。")
                    }
                    offset = ack.offset
                    if !probe { retries = 0 }
                    probe = false
                    videoProgress = Double(uploaded + offset) / Double(total)
                } catch let error as URLError {
                    guard retries < 2, error.code != .cancelled else { throw error }
                    retries += 1
                    try await Task.sleep(for: .milliseconds(500 * retries))
                    // A lost response might already have committed this chunk.
                    probe = true
                }
            }
            uploaded += video.size
        }
        try Task.checkCancellation()
    }
}
