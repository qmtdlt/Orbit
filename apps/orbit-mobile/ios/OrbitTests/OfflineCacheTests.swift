import XCTest
@testable import Orbit

final class OfflineCacheTests: XCTestCase {
    func testPromptPreparationPreservesLegacyImageAndAttachmentBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "pending")
        let legacy = Data(#"{"requestId":"same","text":"hello","mode":"queue","settings":{"model":"A"},"image":{"jpeg":"AAH/"}}"#.utf8)
        var prompt = try JSONDecoder().decode(PendingPrompt.self, from: legacy)
        prompt.files = [DraftFile(name: "附件.bin", data: Data([255, 0, 1]))]
        let upload = try await prompt.prepare(savingTo: target)
        let fields = upload.body.fields(lease: "lease", mode: prompt.mode)
        let image = try XCTUnwrap(fields["image"] as? [String: String])
        XCTAssertEqual(image, ["type": "image", "mimeType": "image/jpeg", "data": "AAH/"])
        XCTAssertNil(fields["images"])
        XCTAssertEqual(fields["files"] as? [[String: String]], [["name": "附件.bin", "data": "/wAB"]])
        XCTAssertEqual(upload.imageIDs.count, 1)
        let saved = await PendingPrompt.read(target)
        let restored = try XCTUnwrap(saved)
        XCTAssertEqual(restored.requestId, prompt.requestId)
        XCTAssertEqual(restored.text, prompt.text)
        XCTAssertEqual(restored.settings, prompt.settings)
        XCTAssertEqual(restored.mode, prompt.mode)
        XCTAssertEqual(restored.pictures.first?.data, Data([0, 1, 255]))
        XCTAssertEqual(restored.files?.first?.data, prompt.files?.first?.data)

        prompt.images = restored.pictures + restored.pictures
        let retry = try await prompt.prepare(savingTo: nil)
        let blocks = retry.body.fields(lease: "next", mode: nil)
        XCTAssertNil(blocks["image"])
        XCTAssertNil(blocks["mode"])
        XCTAssertEqual(blocks["images"] as? [[String: String]], [image, image])
        let unchanged = await PendingPrompt.read(target)
        XCTAssertEqual(unchanged?.pictures.count, 1)
    }

    func testPartialHistoryNeedsReplayAndNewPairingCannotReadOldMessages() async {
        let origin = URL(string: "https://orbit.example")!
        let old = OfflineCache(PairedHost(credentials: Credentials(origin: origin, ticket: UUID().uuidString)))
        let new = OfflineCache(PairedHost(credentials: Credentials(origin: origin, ticket: UUID().uuidString)))
        let messages = (0...100).map { Message(id: String($0), role: "assistant", text: "reply") }

        await old.save([messages[0]], cursor: "first", for: "chat")
        let whole = await old.transcript("chat")
        XCTAssertEqual(whole?.cursor, "first")
        XCTAssertEqual(whole?.messages, [messages[0]])

        await old.save(messages, cursor: "latest", for: "chat")
        let partial = await old.transcript("chat")
        XCTAssertEqual(partial?.messages, Array(messages.suffix(100)))
        XCTAssertEqual(partial?.cursor, "")
        let other = await new.transcript("chat")
        XCTAssertNil(other)

        await old.invalidate()
        await old.save(messages, cursor: "late", for: "chat")
        let revoked = await old.transcript("chat")
        XCTAssertNil(revoked)
        await new.invalidate()
    }

    func testDiscardUnconfirmedFilesIsScopedToPairing() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let origin = try XCTUnwrap(URL(string: "https://orbit.example"))
        let old = UnconfirmedFiles(Credentials(origin: origin, ticket: "old"), root: root)
        let other = UnconfirmedFiles(Credentials(origin: origin, ticket: "new"), root: root)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let target = old.file(for: "chat")
        let legacy = root.appending(path: target.lastPathComponent)
        for file in [legacy, legacy.appendingPathExtension("first"), legacy.appendingPathExtension("edit")] {
            try Data([1]).write(to: file)
        }
        XCTAssertEqual(old.file(for: "chat"), target)
        XCTAssertFalse(manager.fileExists(atPath: legacy.path))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathExtension("edit")), Data([1]))
        let retained = other.file(for: "chat")
        try manager.createDirectory(at: retained.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([2]).write(to: retained)
        old.discard(legacySessions: [])
        XCTAssertFalse(manager.fileExists(atPath: target.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: retained), Data([2]))
    }
}
