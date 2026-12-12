import XCTest
@testable import Orbit

final class OfflineCacheTests: XCTestCase {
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
}
