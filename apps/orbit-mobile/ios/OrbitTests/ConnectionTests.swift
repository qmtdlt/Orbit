import XCTest
@testable import Orbit

final class ConnectionTests: XCTestCase {
    func testRefreshCannotReplayWrites() {
        let sessions = "v1/projects/folder/sessions"
        XCTAssertNotNil(OrbitHTTP.readTimeout(sessions, body: nil))
        XCTAssertNil(OrbitHTTP.readTimeout(sessions, body: ["requestId": "create"]))
        for path in ["pair/request", "v1/push", "v1/projects", "v1/projects/folder/remove"] {
            XCTAssertNil(OrbitHTTP.readTimeout(path, body: [:]), path)
        }
        for action in ["takeover", "prompts", "stop", "permission", "outbox", "config", "release", "unknown"] {
            XCTAssertNil(OrbitHTTP.readTimeout("v1/sessions/thread/" + action, body: [:]), action)
        }
    }

    func testReadBudgetsAllowLongPollingAndReplay() throws {
        let host = try XCTUnwrap(OrbitHTTP.readTimeout("v1/host", body: nil))
        let live = try XCTUnwrap(OrbitHTTP.readTimeout("v1/sessions/thread/live", body: ["after": 12]))
        let updates = "v1/sessions/thread/updates"
        let replay = try XCTUnwrap(OrbitHTTP.readTimeout(updates, body: ["cursor": ""]))
        let delta = try XCTUnwrap(OrbitHTTP.readTimeout(updates, body: ["cursor": "abc"]))
        XCTAssertLessThan(host, delta)
        XCTAssertLessThan(delta, replay)
        XCTAssertGreaterThan(live, 20)
    }
}
