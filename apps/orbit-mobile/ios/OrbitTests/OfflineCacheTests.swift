import XCTest
@testable import Orbit

final class OfflineCacheTests: XCTestCase {
    func testRenewalRequiresSameMemberHostAndServerBinding() throws {
        let host = try JSONDecoder().decode(SpaceHost.self, from: Data(
            #"{"id":"pc","origin":"https://orbit.example","policy":"automatic","removed":false}"#.utf8))
        var previous = host.record(ticket: "old")
        previous.policy = .lanOnly
        previous.renewal = .init(root: "owner", member: "member")
        XCTAssertFalse(previous.updateWriteScope("grant-A"))
        XCTAssertTrue(previous.matches(host, identity: .init(root: "owner", member: "member")))
        XCTAssertFalse(previous.matches(host, identity: .init(root: "other", member: "member")))
        XCTAssertFalse(previous.matches(host, identity: .init(root: "owner", member: "other")))

        var next = host.record(ticket: "new")
        XCTAssertFalse(next.inheritData(from: previous, renewedFrom: nil))
        XCTAssertFalse(next.inheritData(from: previous, renewedFrom: next.ticketBinding))
        XCTAssertNotEqual(previous.promptKey, next.promptKey)
        XCTAssertTrue(next.inheritData(from: previous, renewedFrom: previous.ticketBinding))
        XCTAssertEqual(next.credentials.ticket, "new")
        XCTAssertEqual(next.policy, .lanOnly)
        XCTAssertEqual(previous.sshKey, next.sshKey)
        XCTAssertEqual(previous.promptKey, next.promptKey)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        XCTAssertEqual(UnconfirmedFiles(previous.credentials, scope: previous.promptKey, root: root).file(for: "session"),
                       UnconfirmedFiles(next.credentials, scope: next.promptKey, root: root).file(for: "session"))
        XCTAssertFalse(next.updateWriteScope("grant-A"))
        XCTAssertTrue(next.updateWriteScope("read"))
        XCTAssertTrue(next.updateWriteScope("grant-B"))
        XCTAssertNotEqual(previous.promptKey, next.promptKey)
        XCTAssertEqual(previous.sshKey, next.sshKey)
        var other = host.record(ticket: "different")
        other.workspaceHost = "other"
        XCTAssertFalse(other.inheritData(from: previous, renewedFrom: previous.ticketBinding))
    }

    func testRecoveredQueueReusesOnlyAvailableVersionAndKeepsHeldSteerVisible() throws {
        let body = Data(#"{"reset":true,"truncated":true,"changes":[],"cursor":"tail","writer":{"state":"available","outboxVersion":"saved.a","outbox":[{"id":"q","text":"queued","mode":"steer","failed":true}],"receipts":{"earlier":"row"}}}"#.utf8)
        let batch = try JSONDecoder().decode(Batch.self, from: body)
        XCTAssertEqual(batch.truncated, true)
        var available = Writer(state: "available", outboxVersion: "saved.a")
        available.reuseOutbox(from: batch.writer)
        XCTAssertEqual(available.waitingItems.first?.id, "q")
        XCTAssertEqual(available.receipts?["earlier"], "row")
        XCTAssertTrue(available.hasAccepted("earlier"))
        XCTAssertTrue(available.hasAccepted("q"))
        XCTAssertFalse(available.hasAccepted("fresh"))
        for var fresh in [Writer(state: "available", outboxVersion: "saved.b"),
                          Writer(state: "occupied", outboxVersion: "saved.a"),
                          Writer(state: "busy", lease: "active", outboxVersion: "saved.a")] {
            fresh.reuseOutbox(from: batch.writer)
            XCTAssertNil(fresh.outbox)
            XCTAssertNil(fresh.receipts)
        }
        XCTAssertNotNil(OrbitHTTP.readTimeout("v1/sessions/chat/writer", body: nil))
        XCTAssertNil(OrbitHTTP.readTimeout("v1/sessions/chat/writer", body: [:]))
    }

    func testEditBackupKeepsOriginalChoicesWithoutChangingFollowingMessage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "pending.edit")
        let original = ["model": "X", "mode": "read-only", "reasoning_effort": "high"]
        let edit = PendingPrompt(requestId: "B", text: "message", mode: "queue", settings: original)
        _ = try await edit.prepare(savingTo: target, forUpload: false)
        let saved = await PendingPrompt.read(target)
        var intent = PromptIntent(try XCTUnwrap(saved))
        XCTAssertEqual(intent.mode, .queued)
        XCTAssertEqual(intent.settings, original)
        let options = [
            Option(configId: "model", currentValue: "Y", options: [.init(value: "X", name: "X", description: nil)]),
            Option(configId: "mode", currentValue: "agent", options: [.init(value: "read-only", name: "只读", description: nil)]),
            Option(configId: "reasoning_effort", currentValue: "low", options: []),
            Option(configId: "collaboration_mode", currentValue: "plan", options: [])
        ]
        XCTAssertNoThrow(try intent.validate(options: options))
        intent.settings["mode"] = "no-longer-supported"
        XCTAssertThrowsError(try intent.validate(options: options))
        let message = QueuedMessage(id: "B", mode: "queue", text: "message", image: nil, settings: original)
        let writer = Writer(state: "busy", outbox: [message])
        XCTAssertEqual(writer.settingsForNextPrompt([:], options: options),
                       ["model": "Y", "mode": "agent", "reasoning_effort": "low"])
        XCTAssertEqual(writer.outbox?.first?.settings, original)
    }

    func testQueueSnapshotReuseRequiresSameLeaseAndVersion() {
        let previous = Writer(state: "busy", lease: "a",
                              outbox: [QueuedMessage(id: "id", mode: "queue", text: "hello", image: nil)],
                              receipts: ["done": "message"], outboxVersion: "a.1")
        var next = Writer(state: "busy", lease: "a", delivering: "id", outboxVersion: "a.1")
        next.reuseOutbox(from: previous)
        XCTAssertEqual(next.outbox?.first?.text, "hello")
        XCTAssertEqual(next.receipts?["done"], "message")
        XCTAssertEqual(next.delivering, "id")
        for var fresh in [Writer(state: "ready", lease: "b", outboxVersion: "a.1"),
                          Writer(state: "ready", lease: "a", outboxVersion: "a.2"),
                          Writer(state: "ready", lease: "a")] {
            fresh.reuseOutbox(from: previous)
            XCTAssertNil(fresh.outbox)
            XCTAssertNil(fresh.receipts)
        }
    }

    func testPartialLibraryDoesNotEraseOfflineProviderOrReviveHiddenProject() {
        let project = Project(id: "agy-p", name: "p", path: "/p", count: 1)
        let session = Conversation(id: "agy-s", title: "s", updatedAt: "", projectId: project.id)
        let old = LibraryIndex(projects: [project], sessions: [session])
        var partial = LibraryIndex(projects: [], sessions: [], removedProjects: [project],
                                   unavailableAgents: ["Antigravity"])
        partial.retainUnavailable(from: old)
        XCTAssertTrue(partial.projects.isEmpty)
        XCTAssertEqual(partial.sessions, [session])
        var refreshed = LibraryIndex(projects: [], sessions: [])
        refreshed.retainUnavailable(from: partial)
        XCTAssertTrue(refreshed.sessions.isEmpty)
    }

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

    func testVideoDraftRetainsOriginalOutsideJSON() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("pending")
        let original = root.appendingPathComponent("录屏.MOV")
        let bytes = Data(repeating: 127, count: DraftVideo.chunkSize + 17)
        try bytes.write(to: original)
        let file = try DraftVideo.importMovie(original)
        let prompt = PendingPrompt(requestId: "video-1", text: "查看录屏", mode: "queue", files: [file])
        let upload = try await prompt.prepare(savingTo: target)
        let files = try XCTUnwrap(upload.body.fields(lease: "lease", mode: "queue")["files"] as? [[String: Any]])
        XCTAssertNil(files.first?["data"])
        let metadata = try XCTUnwrap(files.first?["video"] as? [String: Any])
        XCTAssertEqual(metadata["size"] as? Int, bytes.count)
        XCTAssertEqual(metadata["id"] as? String, file.video?.id)
        XCTAssertLessThan(try Data(contentsOf: target.appendingPathComponent("prompt.json")).count, 1024)
        let recovered = await PendingPrompt.read(target)
        try FileManager.default.removeItem(at: target)
        let source = try XCTUnwrap(recovered?.files?.first?.video?.source)
        let tail = try await source.read(offset: DraftVideo.chunkSize, count: 17)
        XCTAssertEqual(tail, Data(bytes.suffix(17)))
        XCTAssertEqual(try Data(contentsOf: source.url), bytes)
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
