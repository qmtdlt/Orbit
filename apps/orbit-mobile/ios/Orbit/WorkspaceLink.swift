import CryptoKit
import Foundation
import Network
import Observation

// One wire format for camera, paste and URL dispatch. The request carries
// public keys only. The reply is sealed to this particular join attempt.
struct JoinLink: Codable, Identifiable {
    let key: Data
    let transport: Data
    let name: String
    let expires: Int64
    var deviceKind: String?
    var id: String { key.base64EncodedString() }
    var code: String { SHA256.hash(data: key + transport).prefix(4).map { String(format: "%02X", $0) }.joined() }
    var service: String { "Orbit-" + transport.prefix(10).map { String(format: "%02x", $0) }.joined() }
    static let type = "_orbit-join._tcp"
    static let request = "orbit://workspace/join#"
    static let response = "orbit://workspace/accept#"
    static let invalid = OrbitFailure(message: "链接无效或已过期。请在新设备上重新生成。")
    var valid: Bool {
        let now = Int64(Date().timeIntervalSince1970)
        return expires > now && expires <= now + 150 && key.count == 32 && transport.count == 32 &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.unicodeScalars.count <= 48
    }

    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ input: String, prefix: String) throws -> Data {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix(prefix), value.utf8.count < (prefix == request ? 2048 : 256 * 1024) else { throw invalid }
        var base = value.dropFirst(prefix.count).replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "-", with: "+")
        base += String(repeating: "=", count: (4 - base.count % 4) % 4)
        guard let data = Data(base64Encoded: base) else { throw invalid }
        return data
    }

    static func parse(_ string: String) throws -> Self {
        let link = try JSONDecoder().decode(Self.self, from: decode(string, prefix: request))
        guard link.valid else { throw invalid }
        return link
    }

    func secret(_ local: Curve25519.KeyAgreement.PrivateKey, remote: Data) throws -> SymmetricKey {
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remote)
        return try local.sharedSecretFromKeyAgreement(with: publicKey)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: key,
                                    sharedInfo: Data("orbit-join-v1".utf8), outputByteCount: 32)
    }

    func seal(_ envelope: SignedRoster, using secret: SymmetricKey,
              sender: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        let box = try ChaChaPoly.seal(JSONEncoder().encode(envelope), using: secret)
        return sender.rawRepresentation + box.combined
    }
}

@MainActor @Observable final class WorkspaceTransfer {
    private(set) var request: JoinLink?
    private(set) var link = ""
    private(set) var reply = ""
    private(set) var incoming: SignedRoster?
    private(set) var incomingRoster: SpaceRoster?
    var message: String?
    @ObservationIgnored private var signing: Curve25519.Signing.PrivateKey?
    @ObservationIgnored private var transport: Curve25519.KeyAgreement.PrivateKey?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var outgoing: NWConnection?
    @ObservationIgnored private var peers: [NWConnection] = []
    @ObservationIgnored private var expiry: Task<Void, Never>?

    func start(name: String) throws {
        stop()
        let signer = Curve25519.Signing.PrivateKey()
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let join = JoinLink(key: signer.publicKey.rawRepresentation, transport: ephemeral.publicKey.rawRepresentation,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            expires: Int64(Date().timeIntervalSince1970) + 120, deviceKind: WorkspaceDeviceKind.current.rawValue)
        guard join.valid else { throw OrbitFailure(message: "请填写 1 到 48 个字符的设备名称。") }
        signing = signer
        transport = ephemeral
        request = join
        link = JoinLink.request + JoinLink.encode(try JSONEncoder().encode(join))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.stop()
            self?.message = "加入链接已过期，请重新生成。"
        }
        do {
            let server = try NWListener(using: .tcp)
            listener = server
            server.service = NWListener.Service(name: join.service, type: JoinLink.type)
            server.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.request?.id == join.id, self.peers.count < 4 else {
                        connection.cancel()
                        return
                    }
                    self.peers.append(connection)
                    connection.start(queue: .main)
                    self.read(connection, packet: Data())
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(8))
                        connection.cancel()
                    }
                }
            }
            server.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor in
                        if self?.request?.id == join.id { self?.message = "局域网不可用，请粘贴管理端返回的确认链接。" }
                    }
                }
            }
            server.start(queue: .main)
        } catch { message = "局域网不可用，请粘贴管理端返回的确认链接。" }
    }

    private func read(_ peer: NWConnection, packet: Data) {
        peer.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, done, failure in
            Task { @MainActor in
                guard let self, self.peers.contains(where: { $0 === peer }) else { return }
                let data = packet + (bytes ?? Data())
                if failure == nil && data.count <= 180 * 1024 {
                    if !done { self.read(peer, packet: data); return }
                    try? self.open(data)
                }
                peer.cancel()
                self.peers.removeAll { $0 === peer }
            }
        }
    }

    func open(_ data: Data) throws {
        guard let request, request.valid, let transport, data.count > 60, incoming == nil else { throw JoinLink.invalid }
        let secret = try request.secret(transport, remote: Data(data.prefix(32)))
        let box = try ChaChaPoly.SealedBox(combined: Data(data.dropFirst(32)))
        let envelope = try JSONDecoder().decode(SignedRoster.self, from: ChaChaPoly.open(box, using: secret))
        let roster = try envelope.verified()
        guard roster.clients.contains(where: { $0.key == request.id }) else { throw JoinLink.invalid }
        incoming = envelope
        incomingRoster = roster
        message = nil
        listener?.cancel()
    }

    func accept(store: DeviceStore) throws {
        guard let incoming, let signing, request?.valid == true else { throw JoinLink.invalid }
        try store.workspace.join(incoming, secret: signing.rawRepresentation, store: store)
        stop()
    }

    func approve(_ join: JoinLink, prompt: Bool, store: DeviceStore) throws {
        guard join.valid else { throw JoinLink.invalid }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let secret = try join.secret(ephemeral, remote: join.transport)
        let envelope = try store.workspace.authorize(join, prompt: prompt, store: store)
        let packet = try join.seal(envelope, using: secret, sender: ephemeral.publicKey)
        reply = JoinLink.response + JoinLink.encode(packet)
        message = nil
        let peer = NWConnection(to: .service(name: join.service, type: JoinLink.type, domain: "local.", interface: nil), using: .tcp)
        outgoing?.cancel()
        outgoing = peer
        peer.start(queue: .main)
        peer.send(content: packet, contentContext: .finalMessage, isComplete: true,
                  completion: .contentProcessed { _ in })
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            peer.cancel()
        }
    }

    func clearReply() {
        // Let a queued Bonjour send finish even when the owner taps Done.
        reply = ""
        outgoing = nil
    }

    func stop() {
        expiry?.cancel()
        listener?.cancel()
        listener = nil
        outgoing?.cancel()
        outgoing = nil
        peers.forEach { $0.cancel() }
        peers = []
        request = nil
        signing = nil
        transport = nil
        link = ""
        reply = ""
        incoming = nil
        incomingRoster = nil
        message = nil
    }
}

// An invitation is a short-lived capability. Only the two clients see its
// secret. The relay sees the hash of the URL and two encrypted packets.
struct SpaceInvite: Codable {
    static let prefix = "orbit://workspace/invite#"
    let root: String
    let host: String
    let origin: URL
    let policy: ConnectionPolicy
    let lan: LANIdentity?
    let prompt: Bool
    let expires: Int64
    private let seed: Data

    init(root: String, relay: SpaceHost, prompt: Bool) {
        self.root = root
        host = relay.id
        origin = relay.origin
        policy = relay.policy
        lan = relay.policy == .tailscaleOnly ? nil : relay.lan
        self.prompt = prompt
        expires = Int64(Date().timeIntervalSince1970) + 120
        seed = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    var valid: Bool {
        let now = Int64(Date().timeIntervalSince1970)
        return expires > now && expires <= now + 150 && seed.count == 32 &&
            Data(base64Encoded: root)?.count == 32 && !host.isEmpty &&
            origin.scheme == "https" && origin.host?.isEmpty == false &&
            origin.user == nil && origin.password == nil && origin.query == nil &&
            origin.fragment == nil && origin.path.isEmpty &&
            (policy != .lanOnly || lan != nil) &&
            (lan.map { (1...65535).contains($0.port) && $0.key.utf8.count == 64 } ?? true)
    }

    var fingerprint: String {
        SpaceRoster(root: root, revision: 1, hosts: [], clients: []).fingerprint
    }

    func url() throws -> String {
        let link = Self.prefix + JoinLink.encode(try JSONEncoder().encode(self))
        guard valid, link.utf8.count <= 1800 else { throw Self.invalid }
        return link
    }

    static let invalid = OrbitFailure(message: "邀请无效或已过期，请让管理端重新邀请。")

    static func parse(_ link: String) throws -> Self {
        guard link.utf8.count <= 1800,
              let data = try? JoinLink.decode(link, prefix: prefix),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.valid else { throw invalid }
        return value
    }

    static func id(_ link: String) -> String {
        Data(SHA256.hash(data: Data(link.utf8))).base64EncodedString()
    }

    func seal(_ join: JoinLink, id: String) throws -> Data {
        try ChaChaPoly.seal(JSONEncoder().encode(join), using: SymmetricKey(data: seed),
                            authenticating: Data(id.utf8)).combined
    }

    func open(_ packet: Data, id: String) throws -> JoinLink {
        let clear = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: packet), using: SymmetricKey(data: seed),
                                       authenticating: Data(id.utf8))
        let join = try JSONDecoder().decode(JoinLink.self, from: clear)
        guard valid, join.valid, join.expires == expires else { throw Self.invalid }
        return join
    }
}

@MainActor @Observable final class WorkspaceInvitation {
    private struct Packet: Decodable {
        let request: Data?
        let reply: Data?
    }
    struct Approval: Identifiable {
        enum Decision: Sendable, Equatable { case allow, reject }

        let id = UUID()
        let name: String
        let prompt: Bool
        fileprivate let response: AsyncStream<Decision>.Continuation

        func decide(_ decision: Decision) {
            response.yield(decision)
            response.finish()
        }
    }
    private(set) var approval: Approval?
    private(set) var link = ""
    private(set) var offered: SpaceInvite?
    private(set) var busy = false
    private(set) var notice: String?
    private(set) var failure: String?
    @ObservationIgnored private var exchange: Task<Void, Never>?
    @ObservationIgnored private var offerID = ""

    func cancel() {
        exchange?.cancel()
        exchange = nil
        approval?.response.finish()
        approval = nil
        link = ""
        offered = nil
        offerID = ""
        busy = false
        notice = nil
        failure = nil
    }

    func prepare(_ url: String) throws {
        let parsed = try SpaceInvite.parse(url)
        cancel()
        offered = parsed
        offerID = SpaceInvite.id(url)
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        failure = nil
        notice = nil
        exchange = Task { @MainActor in
            do {
                let result = try await work()
                guard !Task.isCancelled else { return }
                notice = result
                offered = nil
            } catch {
                guard !Task.isCancelled else { return }
                notice = nil
                failure = (error as? URLError).map(OrbitHTTP.connectionMessage) ?? error.localizedDescription
            }
            link = ""
            busy = false
            exchange = nil
        }
    }

    // Each alert owns a one-shot response. A late tap cannot answer a later invitation.
    func review(_ join: JoinLink, prompt: Bool) async throws -> Approval.Decision {
        try Task.checkCancellation()
        guard join.valid, approval == nil else { throw SpaceInvite.invalid }
        let name = join.name.components(separatedBy: CharacterSet.controlCharacters.union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw SpaceInvite.invalid }
        let (choices, response) = AsyncStream<Approval.Decision>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = Approval(name: name, prompt: prompt, response: response)
        link = ""
        approval = request
        let timeout = Task {
            let remaining = Double(join.expires) - Date().timeIntervalSince1970
            try await Task.sleep(for: .seconds(max(0, remaining)))
            response.finish()
        }
        defer {
            timeout.cancel()
            if approval?.id == request.id { approval = nil }
        }
        var iterator = choices.makeAsyncIterator()
        let decision = await iterator.next()
        try Task.checkCancellation()
        guard approval?.id == request.id else { throw CancellationError() }
        guard let decision, join.valid else { throw OrbitFailure(message: "邀请已过期，请重新生成。") }
        return decision
    }

    private func poll(_ invitation: SpaceInvite, id: String, device: Connection, store: DeviceStore) async throws -> Data {
        let space = store.workspace
        while invitation.valid {
            try Task.checkCancellation()
            // The owner may temporarily switch apps to send the URL.
            if !store.backgrounded {
                do {
                    let packet: Packet = try await device.request("v1/workspace/invite", ["action": "poll", "id": id])
                    try Task.checkCancellation()
                    if !store.backgrounded, let request = packet.request {
                        guard invitation.valid, space.visible, space.owner, space.roster?.root == invitation.root,
                              device.isPaired, space.roster?.hosts.contains(where: {
                                  $0.id == invitation.host && $0.origin == invitation.origin && !$0.removed
                              }) == true else { throw SpaceInvite.invalid }
                        return request
                    }
                } catch is URLError {
                    // Retry the read after a transient connection failure.
                } catch is CancellationError where !Task.isCancelled && device.isPaired {
                    // Switching networks can retire the current connection.
                }
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw OrbitFailure(message: "邀请已过期，请重新生成。")
    }

    func invite(store: DeviceStore, prompt: Bool) {
        guard !busy else { return }
        run {
            let space = store.workspace
            guard space.owner, let roster = space.roster, roster.clients.count < 64 else {
                throw OrbitFailure(message: "无法邀请，请检查管理端和客户端数量。")
            }
            let relays = roster.hosts.filter { !$0.removed && space.confirmed[$0.id] != nil }
            var lastError: Error?
            for relay in relays {
                guard let device = store.devices.first(where: {
                    $0.record.credentials.origin == relay.origin && $0.hostInfo["workspaceHost"] == relay.id &&
                    $0.hostInfo["workspaceInvite"] == "1" && $0.record.workspaceHost == nil
                }) else { continue }
                let invitation = SpaceInvite(root: roster.root, relay: relay, prompt: prompt)
                let url = try invitation.url()
                let id = SpaceInvite.id(url)
                do {
                    let _: Packet = try await device.request("v1/workspace/invite", ["action": "open", "id": id])
                } catch {
                    try Task.checkCancellation()
                    lastError = error
                    continue
                }
                try Task.checkCancellation()
                self.link = url
                let packet = try await self.poll(invitation, id: id, device: device, store: store)
                let join = try invitation.open(packet, id: id)
                guard try await self.review(join, prompt: invitation.prompt) == .allow else {
                    do {
                        let _: Packet = try await device.request("v1/workspace/invite", ["action": "reject", "id": id])
                        return "已拒绝加入申请。"
                    } catch {
                        try Task.checkCancellation()
                        return "已拒绝加入申请。未能通知对方，对方可能需要等到邀请过期。"
                    }
                }
                // Check that the relay still holds the exact request the owner approved.
                let current = try await self.poll(invitation, id: id, device: device, store: store)
                try Task.checkCancellation()
                guard current == packet, join.valid else { throw SpaceInvite.invalid }
                let ephemeral = Curve25519.KeyAgreement.PrivateKey()
                let key = try join.secret(ephemeral, remote: join.transport)
                let signed = try space.authorize(join, prompt: invitation.prompt, store: store)
                let reply = try join.seal(signed, using: key, sender: ephemeral.publicKey)
                // Retry delivery of this exact reply, never sign twice.
                while invitation.valid {
                    if store.backgrounded {
                        try await Task.sleep(for: .seconds(1))
                        continue
                    }
                    do {
                        let _: Packet = try await device.request("v1/workspace/invite",
                            ["action": "reply", "id": id, "reply": reply.base64EncodedString()])
                        return "已授权「\(join.name)」"
                    } catch is URLError {
                        try await Task.sleep(for: .seconds(1))
                    } catch is CancellationError where !Task.isCancelled && device.isPaired {
                        try await Task.sleep(for: .seconds(1))
                    } catch { break }
                }
                throw OrbitFailure(message: "已授权「\(join.name)」，但未确认送达。若加入失败，请移除该客户端后再邀请。")
            }
            if let lastError { throw lastError }
            throw OrbitFailure(message: "请至少连接一台支持邀请的新版 Orbit Core，或使用旧版加入方式。")
        }
    }

    func accept(store: DeviceStore, name: String) {
        guard !busy, let invitation = offered, !store.workspace.hasIdentity else { return }
        let id = offerID
        run {
            let signing = Curve25519.Signing.PrivateKey()
            let ephemeral = Curve25519.KeyAgreement.PrivateKey()
            let join = JoinLink(key: signing.publicKey.rawRepresentation, transport: ephemeral.publicKey.rawRepresentation,
                                name: name.trimmingCharacters(in: .whitespacesAndNewlines), expires: invitation.expires,
                                deviceKind: WorkspaceDeviceKind.current.rawValue)
            guard invitation.valid else { throw SpaceInvite.invalid }
            guard join.valid else { throw OrbitFailure(message: "请填写 1 到 48 个字符的设备名称。") }
            let sealed = try invitation.seal(join, id: id)
            let fields = ["id": id, "request": sealed.base64EncodedString()]
            let record = PairedHost(credentials: Credentials(origin: invitation.origin, ticket: ""),
                                    policy: invitation.policy, lan: invitation.lan)
            let router = HostRouter()
            defer { router.reset() }
            while invitation.valid {
                try Task.checkCancellation()
                let packet: Packet
                do {
                    let sessions = try await router.sessions(for: record)
                    let (data, _) = try await OrbitHTTP.fetch("workspace/invite", fields, at: sessions.endpoint.url,
                        ticket: nil, session: sessions.transfers, timeout: 8, pairedOrigin: invitation.origin)
                    packet = try JSONDecoder().decode(Packet.self, from: data)
                } catch is URLError {
                    router.reset()
                    self.notice = "正在重新连接邀请电脑，请检查局域网或 Tailscale。"
                    try await Task.sleep(for: .seconds(2))
                    continue
                }
                try Task.checkCancellation()
                self.notice = nil
                guard let reply = packet.reply else {
                    try await Task.sleep(for: .seconds(1))
                    continue
                }
                guard invitation.valid, reply.count > 60, reply.count <= 180 * 1024 else { throw SpaceInvite.invalid }
                let secret = try join.secret(ephemeral, remote: Data(reply.prefix(32)))
                let box = try ChaChaPoly.SealedBox(combined: Data(reply.dropFirst(32)))
                let envelope = try JSONDecoder().decode(SignedRoster.self, from: ChaChaPoly.open(box, using: secret))
                let roster = try envelope.verified(root: invitation.root)
                guard let member = roster.clients.first(where: { $0.key == join.id }),
                      member.name == join.name, member.prompt == invitation.prompt, member.access == nil,
                      roster.hosts.contains(where: { $0.id == invitation.host && !$0.removed && $0.origin == invitation.origin })
                else { throw SpaceInvite.invalid }
                try store.workspace.join(envelope, secret: signing.rawRepresentation, store: store)
                return "已加入工作空间"
            }
            throw SpaceInvite.invalid
        }
    }
}
