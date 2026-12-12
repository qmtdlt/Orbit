import XCTest
@testable import Orbit

final class ConnectionTests: XCTestCase {
    func testTransportPoliciesAndCellularFallback() throws {
        let origin = try XCTUnwrap(URL(string: "https://orbit.example:8443"))
        let lan = try XCTUnwrap(LANIdentity(info: ["lanKey": String(repeating: "a", count: 64),
                                                   "lanPort": "47823", "lanAddresses": "192.168.1.30"]))
        let remote = OrbitEndpoint.tailscale(origin)
        XCTAssertEqual(ConnectionPolicy.automatic.plan(origin: origin, lan: lan, localInterface: true),
                       .discover(lan, parallel: remote))
        XCTAssertEqual(ConnectionPolicy.automatic.plan(origin: origin, lan: lan, localInterface: false), .direct(remote))
        XCTAssertEqual(ConnectionPolicy.automatic.plan(origin: origin, lan: nil, localInterface: true), .direct(remote))
        XCTAssertEqual(ConnectionPolicy.lanOnly.plan(origin: origin, lan: lan, localInterface: true),
                       .discover(lan, parallel: nil))
        XCTAssertEqual(ConnectionPolicy.lanOnly.plan(origin: origin, lan: lan, localInterface: false), .unavailable)
        XCTAssertEqual(ConnectionPolicy.lanOnly.plan(origin: origin, lan: nil, localInterface: true), .unavailable)
        XCTAssertEqual(ConnectionPolicy.tailscaleOnly.plan(origin: origin, lan: lan, localInterface: true), .direct(remote))
    }

    func testLegacyPairAndAddressHints() throws {
        let old = Data(#"{"credentials":{"origin":"https://orbit.example:8443","ticket":"test"}}"#.utf8)
        var host = try JSONDecoder().decode(PairedHost.self, from: old)
        let original = host.originKey
        XCTAssertNil(host.lan)
        XCTAssertNil(host.policy)
        var info = ["lanKey": String(repeating: "0", count: 64), "lanPort": "47823",
                    "lanAddresses": "192.168.1.30,192.168.1.31"]
        var identity = try XCTUnwrap(LANIdentity(info: info))
        identity.lastAddress = "192.168.1.31"
        host.lan = LANIdentity(info: info, previous: identity)
        host.policy = .lanOnly
        let saved = try JSONDecoder().decode(PairedHost.self, from: JSONEncoder().encode(host))
        XCTAssertEqual(saved.lan?.candidates, ["192.168.1.31", "192.168.1.30"])
        XCTAssertEqual(saved.policy, .lanOnly)
        XCTAssertEqual(saved.originKey, original)
        info["lanKey"] = String(repeating: "1", count: 64)
        XCTAssertNil(LANIdentity(info: info, previous: identity)?.lastAddress)
        info["lanPort"] = "65536"
        XCTAssertNil(LANIdentity(info: info))
        info["lanPort"] = "47823"
        info["lanKey"] = "untrusted"
        XCTAssertNil(LANIdentity(info: info))
    }

    @MainActor func testLANRejectsNonLocalAddressHints() {
        for address in ["127.0.0.1", "100.64.1.1", "198.51.100.1", "169.254.1.2", "orbit.example",
                        "10.0.0.1@example.org", "192.168.1.1/../../", "::1"] {
            XCTAssertNil(LANDiscovery.localURL(address: address, port: 47823))
        }
    }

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

    func testRetryReconfirmsLiveWithoutReplayingHistory() throws {
        let fields: [String: Any] = ["after": 23, "lease": "current", "offset": 42, "epoch": 12, "activityVersion": 9]
        let retry = try XCTUnwrap(OrbitHTTP.retryBody("v1/sessions/thread/live", fields))
        XCTAssertEqual(retry["after"] as? Int, 0)
        XCTAssertEqual(retry["lease"] as? String, "current")
        for key in ["epoch", "offset", "activityVersion"] {
            XCTAssertEqual(retry[key] as? Int, fields[key] as? Int)
        }
        let updates = OrbitHTTP.retryBody("v1/sessions/thread/updates", ["cursor": "resume"])
        XCTAssertEqual(updates?["cursor"] as? String, "resume")
        XCTAssertNil(updates?["after"])
    }

    func testCommandScheduling() {
        XCTAssertTrue(ChatSendMode.requiresIdle(" /status"))
        XCTAssertTrue(ChatSendMode.requiresIdle("/future-command argument"))
        XCTAssertFalse(ChatSendMode.requiresIdle("/$skill argument"))
        XCTAssertFalse(ChatSendMode.requiresIdle("/Users/example/notes"))
    }
}
