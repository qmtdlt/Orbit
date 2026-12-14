import CryptoKit
import XCTest
@testable import Orbit

final class ConnectionTests: XCTestCase {
    func testClipboardDiscoveryHandlesRenamedInstances() {
        let base = "oc-0123456789abcdef"
        XCTAssertEqual(ClipPeer.instanceBase(base.uppercased()), base)
        XCTAssertEqual(ClipPeer.instanceBase(base + " (2)"), base)
        XCTAssertEqual(ClipPeer.instanceBase(base + "-3"), base)
        XCTAssertNil(ClipPeer.instanceBase(base + "-extra"))
        XCTAssertNil(ClipPeer.instanceBase("oc-0123"))
    }

    @MainActor
    func testShareUsesTheProviderDeliveredByPasteButton() async throws {
        let delivered = NSItemProvider(object: "点按粘贴时的文字" as NSString)
        let text = try await SharedClipboard.pastedText(from: delivered)
        XCTAssertEqual(text, "点按粘贴时的文字")
        XCTAssertTrue(ClipItem.validText(text))

        let privateLink = NSItemProvider(object: "orbit://private" as NSString)
        let link = try await SharedClipboard.pastedText(from: privateLink)
        XCTAssertFalse(ClipItem.validText(link))
    }

    func testRepeatedClipboardOfferDoesNotBecomeNewer() {
        let copy = ClipItem(id: UUID().uuidString.lowercased(), at: 10_000, source: "peer",
                            kind: .text, name: "", size: 1)
        let replay = ClipItem(id: copy.id, at: 10_200, source: "peer", kind: .text, name: "", size: 1)
        XCTAssertFalse(replay.newer(than: copy))
    }

    func testClipboardMigratesLinkedPolicyOnlyOnce() throws {
        let host = try JSONDecoder().decode(SpaceHost.self, from: Data(
            #"{"id":"mac","origin":"https://mac.example","policy":"automatic","removed":false}"#.utf8
        ))
        let roster = SpaceRoster(root: "root", revision: 1, hosts: [host], clients: [])
        var record = PairedHost(credentials: Credentials(origin: host.origin, ticket: "test"),
                                policy: .tailscaleOnly, workspaceHost: host.id)
        let legacy = try JSONDecoder().decode(SavedClipPeer.self, from: Data(
            #"{"policy":"automatic","address":"100.64.0.12","hostID":"mac"}"#.utf8
        ))
        let migrated = legacy.independentPolicy(in: roster, records: [record])
        XCTAssertEqual(migrated, ClipPeer(policy: .tailscaleOnly, address: "100.64.0.12"))

        let saved = try JSONDecoder().decode(SavedClipPeer.self, from: JSONEncoder().encode(migrated))
        XCTAssertNil(saved.hostID)
        record.policy = .lanOnly
        XCTAssertEqual(saved.independentPolicy(in: roster, records: [record]), migrated)
        let paused = legacy.independentPolicy(in: roster, records: [])
        XCTAssertEqual(paused.needsConfirmation, true)
        XCTAssertEqual(paused.address, "100.64.0.12")
        XCTAssertEqual(ClipPeer().policy, .automatic)
    }

    func testDeviceCardMovesRespectInsertionAndDropPositions() {
        let mac = UUID(), linux = UUID(), win = UUID()
        let ids = [mac, linux, win]
        XCTAssertEqual(DeviceCardDestination.before(win).moving([mac], in: ids), [linux, mac, win])
        XCTAssertEqual(DeviceCardDestination.end.moving([mac], in: ids), [linux, win, mac])
        XCTAssertEqual(DeviceCardDestination.before(mac).moving([win], in: ids), [win, mac, linux])
        XCTAssertEqual(DeviceCardDestination.slot(linux).moving([mac], in: ids), [linux, mac, win])
        XCTAssertEqual(DeviceCardDestination.slot(mac).moving([win], in: ids), [win, mac, linux])
        XCTAssertEqual(DeviceCardDestination.slot(win).moving([mac], in: ids), [linux, win, mac])
    }

    func testDeviceCardMovesUseCurrentDevicesAndIgnoreInvalidDrops() {
        let mac = UUID(), linux = UUID(), win = UUID(), missing = UUID()
        let ids = [mac, linux, win]
        XCTAssertEqual(DeviceCardDestination.slot(linux).moving([linux], in: ids), ids)
        XCTAssertEqual(DeviceCardDestination.before(linux).moving([mac], in: ids), ids)
        XCTAssertEqual(DeviceCardDestination.before(missing).moving([win], in: ids), ids)
        XCTAssertEqual(DeviceCardDestination.slot(missing).moving([mac], in: ids), ids)
        XCTAssertEqual(DeviceCardDestination.end.moving([mac, missing], in: ids), ids)
        XCTAssertEqual(DeviceCardDestination.end.moving([mac, win], in: ids), [linux, mac, win])
    }

    func testWorkspaceDeviceIconsPreferPlatformOverLegacyNames() {
        XCTAssertEqual(WorkspaceDeviceKind.computer(os: "linux", name: "Win"), .linux)
        XCTAssertEqual(WorkspaceDeviceKind.computer(os: "darwin", name: "电脑"), .mac)
        XCTAssertEqual(WorkspaceDeviceKind.client("androidTablet", name: "iPad"), .androidTablet)
        XCTAssertEqual(WorkspaceDeviceKind.client(nil, name: "Orbit · Windows"), .windows)
        XCTAssertEqual(WorkspaceDeviceKind.client(nil, name: "DT1901A"), .android)
        XCTAssertEqual(WorkspaceDeviceKind.client(nil, name: "我的 iPhone"), .iphone)
        XCTAssertNil(WorkspaceDeviceKind.client("future", name: "Machine"))
        XCTAssertNil(WorkspaceDeviceKind.computer(os: nil, name: "电脑"))
    }

    func testWorkspaceNameSurvivesOfflineEditsAndDelayedReplies() throws {
        let host = try JSONDecoder().decode(SpaceHost.self, from: Data(
            #"{"id":"pc","origin":"https://orbit.example","name":"qmtdlt","nickname":"旧名称","policy":"automatic","removed":false}"#.utf8
        ))
        let local = WorkspaceName(host: "pc", version: 0, nickname: "旧名称", pending: "Linux")
        let saved = try JSONDecoder().decode(WorkspaceName.self, from: JSONEncoder().encode(local))
        let remote = WorkspaceName(host: "pc", version: 1, nickname: "Ubuntu")
        let editing = saved.receiving(remote, sent: "Ubuntu")
        XCTAssertEqual(editing.title(host), "Linux")
        XCTAssertEqual(editing.version, 1)
        XCTAssertEqual(saved.receiving(remote, sent: nil).pending, "Linux")
        XCTAssertEqual(saved.receiving(remote, sent: "Linux"), remote)
        let cleared = WorkspaceName(host: "pc", version: 2, nickname: "")
        XCTAssertEqual(cleared.title(host), "qmtdlt")
    }

    func testMemberAccessFollowsDefaultExceptForExplicitComputers() throws {
        let previous = Data(#"{"key":"client","name":"iPad","prompt":true}"#.utf8)
        var member = try JSONDecoder().decode(SpaceMember.self, from: previous)
        XCTAssertEqual(member.effective("mac"), .prompt)
        member.access = ["mac": .inherit, "win": .read, "linux": .deny]
        XCTAssertEqual(member.effective("win"), .read)
        member.prompt = false
        member.access?["win"] = .prompt
        let saved = try JSONDecoder().decode(SpaceMember.self, from: JSONEncoder().encode(member))
        XCTAssertEqual(saved.effective("mac"), .read)
        XCTAssertEqual(saved.effective("win"), .prompt)
        XCTAssertEqual(saved.effective("linux"), .deny)
        XCTAssertEqual(saved.effective("future"), .read)
    }

    func testOwnerInvitationBindsRecipientRequestToOneURL() throws {
        let origin = try XCTUnwrap(URL(string: "https://orbit.example:8443"))
        let host = SpaceHost(PairedHost(credentials: Credentials(origin: origin, ticket: "never-share-ticket"),
                                       policy: .tailscaleOnly), id: "host1")
        let root = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let offer = SpaceInvite(root: root, relay: host, prompt: true)
        let url = try offer.url()
        let decoded = try SpaceInvite.parse(url)
        let wire = try JoinLink.decode(url, prefix: SpaceInvite.prefix)
        XCTAssertFalse(String(decoding: wire, as: UTF8.self).contains("never-share-ticket"))
        XCTAssertEqual(decoded.root, root)
        XCTAssertEqual(decoded.policy, .tailscaleOnly)
        XCTAssertTrue(decoded.prompt)
        let join = JoinLink(key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
                            transport: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation,
                            name: "iPad", expires: decoded.expires)
        let id = SpaceInvite.id(url)
        let request = try decoded.seal(join, id: id)
        XCTAssertEqual(try offer.open(request, id: id).id, join.id)
        XCTAssertThrowsError(try offer.open(request, id: SpaceInvite.id(url + "a")))
        XCTAssertThrowsError(try SpaceInvite.parse(JoinLink.request + JoinLink.encode(wire)))
        XCTAssertThrowsError(try SpaceInvite.parse(SpaceInvite.prefix + "bad"))
    }

    @MainActor func testInvitationReviewsEachRequestOnceWithOfferedPermissions() async throws {
        let invitation = WorkspaceInvitation()
        let join = JoinLink(key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
                            transport: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation,
                            name: "Orbit · Windows", expires: Int64(Date().timeIntervalSince1970) + 30)
        // The main actor can handle the button only after review suspends for a decision.
        let first = Task { @MainActor in
            let request = try XCTUnwrap(invitation.approval)
            XCTAssertEqual(request.name, join.name)
            XCTAssertTrue(request.prompt)
            request.decide(.reject)
            request.decide(.allow)
            return request
        }
        let denied = try await invitation.review(join, prompt: true)
        let previous = try await first.value
        XCTAssertEqual(denied, .reject)
        XCTAssertNil(invitation.approval)

        let second = Task { @MainActor in
            let request = try XCTUnwrap(invitation.approval)
            XCTAssertNotEqual(previous.id, request.id)
            XCTAssertFalse(request.prompt)
            previous.decide(.reject)
            request.decide(.allow)
        }
        let allowed = try await invitation.review(join, prompt: false)
        try await second.value
        XCTAssertEqual(allowed, .allow)
        XCTAssertNil(invitation.approval)
    }

    @MainActor func testCancelledAndExpiredInvitationsCannotBeApproved() async throws {
        let invitation = WorkspaceInvitation()
        let join = JoinLink(key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
                            transport: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation,
                            name: "Android", expires: Int64(Date().timeIntervalSince1970) + 30)
        let dismiss = Task { @MainActor in
            let request = try XCTUnwrap(invitation.approval)
            invitation.cancel()
            request.decide(.allow)
        }
        do {
            _ = try await invitation.review(join, prompt: false)
            XCTFail("Closing the invitation must cancel the pending review")
        } catch is CancellationError {}
        try await dismiss.value
        XCTAssertNil(invitation.approval)

        let expired = JoinLink(key: join.key, transport: join.transport, name: join.name, expires: 0)
        do {
            _ = try await invitation.review(expired, prompt: true)
            XCTFail("An expired request must not be offered for approval")
        } catch is OrbitFailure {}
        XCTAssertNil(invitation.approval)
    }

    func testWorkspaceLinkAndEncryptedReply() throws {
        let signer = Curve25519.Signing.PrivateKey()
        let client = Curve25519.Signing.PrivateKey()
        let recipient = Curve25519.KeyAgreement.PrivateKey()
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let request = JoinLink(key: client.publicKey.rawRepresentation, transport: recipient.publicKey.rawRepresentation,
                               name: "客户现场 iPad", expires: Int64(Date().timeIntervalSince1970) + 120, deviceKind: "ipad")
        let link = JoinLink.request + JoinLink.encode(try JSONEncoder().encode(request))
        let parsed = try JoinLink.parse("  " + link + "\n")
        XCTAssertEqual(parsed.code, request.code)
        XCTAssertEqual(parsed.id, request.id)
        XCTAssertEqual(parsed.deviceKind, "ipad")
        let expired = JoinLink(key: request.key, transport: request.transport, name: request.name, expires: 0)
        let old = JoinLink.request + JoinLink.encode(try JSONEncoder().encode(expired))
        XCTAssertThrowsError(try JoinLink.parse(old))
        XCTAssertThrowsError(try JoinLink.parse("https://example.org/#pair=abc"))

        let root = signer.publicKey.rawRepresentation.base64EncodedString()
        let member = SpaceMember(key: parsed.id, name: parsed.name, prompt: false, deviceKind: parsed.deviceKind)
        let roster = SpaceRoster(root: root, revision: 1, hosts: [], clients: [member], ownerDeviceKind: "iphone")
        let envelope = try SignedRoster(roster, signer: signer)
        let secret = try parsed.secret(sender, remote: parsed.transport)
        let packet = try parsed.seal(envelope, using: secret, sender: sender.publicKey)
        let reply = JoinLink.response + JoinLink.encode(packet)
        let received = try JoinLink.decode(reply, prefix: JoinLink.response)
        let peer = Data(received.prefix(32))
        let box = try ChaChaPoly.SealedBox(combined: Data(received.dropFirst(32)))
        let other = try request.secret(Curve25519.KeyAgreement.PrivateKey(), remote: peer)
        XCTAssertThrowsError(try ChaChaPoly.open(box, using: other))
        let key = try request.secret(recipient, remote: peer)
        let data = try ChaChaPoly.open(box, using: key)
        let restored = try JSONDecoder().decode(SignedRoster.self, from: data)
        XCTAssertEqual(try restored.verified(root: root).clients, [member])
        XCTAssertEqual(try restored.verified(root: root).ownerDeviceKind, "iphone")
        XCTAssertThrowsError(try restored.verified(root: member.key))
    }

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
        for action in ["takeover", "prompts", "stop", "permission", "outbox", "config", "release", "goal", "side", "unknown"] {
            XCTAssertNil(OrbitHTTP.readTimeout("v1/sessions/thread/" + action, body: [:]), action)
        }
        let side = "v1/sessions/thread/side"
        XCTAssertNotNil(OrbitHTTP.readTimeout(side, body: ["action": "read"]))
        for action in ["ask", "cancel", "clear"] {
            XCTAssertNil(OrbitHTTP.readTimeout(side, body: ["action": action]), action)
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

    func testSlashMenuUsesAdvertisedCommandsAndOnlyCompletesTheFirstWord() {
        let available = ["plan", "btw", "logout", "compact", "custom"]
        XCTAssertEqual(ChatCommand.suggestions(for: " /", available: available), [.compact, .btw, .plan])
        XCTAssertEqual(ChatCommand.suggestions(for: "/PL", available: available), [.plan])
        for text in ["/", "/goal"] {
            XCTAssertTrue(ChatCommand.suggestions(for: text, available: []).isEmpty)
        }
        for text in ["/plan ", "/btw\n问题", "/Users/path", "/$skill", "解释 /compact"] {
            XCTAssertTrue(ChatCommand.suggestions(for: text, available: available).isEmpty)
        }
    }

    func testCommandsPreserveMultilineQuestionsAndIgnorePaths() throws {
        let input = try XCTUnwrap(ChatCommand.parse("  /btw\t 这是哪里？\n能举个例子吗？  "))
        XCTAssertEqual(input.command, .btw)
        XCTAssertEqual(input.argument, "这是哪里？\n能举个例子吗？")
        XCTAssertEqual(ChatCommand.parse("/ btw 顺便问")?.command, .btw)
        XCTAssertEqual(ChatCommand.parse("/plan")?.argument, "")
        for text in ["解释 /btw", "/btw/foo", "/btw2", "/$goal", " /goal.txt", "/goal\\file"] {
            XCTAssertNil(ChatCommand.parse(text))
        }
    }
}
