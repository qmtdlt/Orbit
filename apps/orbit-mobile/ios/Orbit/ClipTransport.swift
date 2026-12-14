import CryptoKit
import Darwin
import Foundation
import Network

// Discovery only supplies candidate addresses. The selected workspace public keys
// authenticate both ends, including the client reached through a manual address.
struct ClipPeer: Codable, Equatable {
    var policy: ConnectionPolicy = .automatic
    var address = ""
    var needsConfirmation: Bool?

    static func instance(_ key: String) -> String {
        "OC-" + SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func instanceBase(_ name: String) -> String? {
        // DNS-SD may add a conflict suffix during a quick restart.
        let lower = name.lowercased()
        guard lower.range(of: #"^oc-[0-9a-f]{16}(?: \([0-9]+\)|-[0-9]+)?$"#, options: .regularExpression) != nil
        else { return nil }
        return String(lower.prefix(19))
    }

    static func isTailnet(_ address: String) -> Bool {
        var ip = in_addr()
        guard !address.utf8.contains(0), inet_pton(AF_INET, address, &ip) == 1 else { return false }
        return UInt32(bigEndian: ip.s_addr) & 0xffc00000 == 0x64400000
    }

    @MainActor func accepts(_ ip: String) -> Bool {
        if Self.isTailnet(ip) { return policy != .lanOnly }
        return policy != .tailscaleOnly && LANDiscovery.localURL(address: ip, port: ClipTransport.port) != nil
    }
}

private struct ClipHello: Codable {
    let key: String
    let ephemeral: Data
}

private struct ClipProof: Codable {
    let signature: Data
}

private struct ClipCipher {
    let key: SymmetricKey
    var counter: UInt64 = 0

    mutating func nonce() throws -> ChaChaPoly.Nonce {
        guard counter < UInt64.max else { throw CancellationError() }
        var bytes = Data(repeating: 0, count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        counter += 1
        return try ChaChaPoly.Nonce(data: bytes)
    }

    mutating func encrypt(_ plain: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plain, using: key, nonce: nonce())
        return box.ciphertext + box.tag
    }

    mutating func decrypt(_ bytes: Data) throws -> Data {
        guard bytes.count >= 16 else { throw CancellationError() }
        let box = try ChaChaPoly.SealedBox(nonce: nonce(), ciphertext: bytes.dropLast(16), tag: bytes.suffix(16))
        return try ChaChaPoly.open(box, using: key)
    }
}

@MainActor final class ClipChannel {
    let address: String
    let expectedKey: String?
    private(set) var peer = ""
    private let connection: NWConnection
    private var outgoing: ClipCipher?
    private var incoming: ClipCipher?
    private(set) var closed = false
    private var timeout: Task<Void, Never>?
    private(set) var lastRead = ContinuousClock.now

    init(_ connection: NWConnection, address: String, expectedKey: String?) {
        self.connection = connection
        self.address = address
        self.expectedKey = expectedKey
    }

    func close() {
        timeout?.cancel()
        closed = true
        connection.cancel()
    }

    private func read(_ length: Int) async throws -> Data {
        var packet = Data()
        while packet.count < length {
            guard !closed else { throw CancellationError() }
            let remaining = length - packet.count
            let part: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, _, error in
                    if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET)) }
                }
            }
            packet.append(part)
        }
        return packet
    }

    private func readFrame(limit: Int) async throws -> Data {
        let prefix = try await read(4)
        let size = Int(prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
        guard size > 0, size <= limit else { throw CancellationError() }
        return try await read(size)
    }

    // All sequence allocation and send submissions are on the main actor. There
    // must be no suspension between sealing a packet and enqueuing its bytes.
    private func write(_ data: Data) async throws {
        guard !closed, data.count <= 524_288 else { throw CancellationError() }
        var packet = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        packet.append(data)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: packet, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    func authenticate(root: String, signing: Curve25519.Signing.PrivateKey, allowed: [String: ClipPeer]) async throws {
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.close()
        }
        connection.start(queue: .global(qos: .userInitiated))
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let me = ClipHello(key: signing.publicKey.rawRepresentation.base64EncodedString(),
                           ephemeral: ephemeral.publicKey.rawRepresentation)
        try await write(JSONEncoder().encode(me))
        let other = try JSONDecoder().decode(ClipHello.self, from: await readFrame(limit: 4096))
        guard other.key != me.key, expectedKey == nil || expectedKey == other.key,
              allowed[other.key]?.accepts(address) == true,
              let pub = Data(base64Encoded: other.key), other.ephemeral.count == 32 else { throw CancellationError() }
        let initiating = expectedKey != nil
        let ordered = initiating ? [me, other] : [other, me]
        let transcript = Data(("orbit-clip-v1:" + root + ":" +
            ordered.map { $0.key + ":" + $0.ephemeral.base64EncodedString() }.joined(separator: ":")).utf8)
        let proof = ClipProof(signature: try signing.signature(for: transcript))
        try await write(JSONEncoder().encode(proof))
        let remote = try JSONDecoder().decode(ClipProof.self, from: await readFrame(limit: 4096))
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: pub)
        guard verifier.isValidSignature(remote.signature, for: transcript), !closed else { throw CancellationError() }

        let key = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: other.ephemeral)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: key)
        let material = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(SHA256.hash(data: transcript)),
                                                       sharedInfo: Data("orbit-clip-v1".utf8), outputByteCount: 64)
        let bytes = material.withUnsafeBytes { Data($0) }
        let forward = ClipCipher(key: SymmetricKey(data: bytes.prefix(32)))
        let reverse = ClipCipher(key: SymmetricKey(data: bytes.suffix(32)))
        outgoing = initiating ? forward : reverse
        incoming = initiating ? reverse : forward
        peer = other.key
        lastRead = .now
        timeout?.cancel()
    }

    func send(_ frame: ClipFrame) async throws {
        do {
            // Base64 for a block of 0xff contains almost only slashes. Escaping
            // those would double the payload beyond the encrypted frame limit.
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let data = try encoder.encode(frame)
            guard let encrypted = try outgoing?.encrypt(data) else { throw CancellationError() }
            try await write(encrypted)
        } catch {
            close()
            throw error
        }
    }

    func receive() async throws -> ClipFrame {
        let data = try await readFrame(limit: 524_288)
        guard !closed, let plain = try incoming?.decrypt(data) else { throw CancellationError() }
        lastRead = .now
        return try JSONDecoder().decode(ClipFrame.self, from: plain)
    }
}

@MainActor final class ClipTransport: NSObject {
    static let port = 47824
    static let serviceType = "_orbit-clip._tcp"
    private let root: String
    private let signing: Curve25519.Signing.PrivateKey
    private let localKey: String
    private let peers: [String: ClipPeer]
    private var listener: NWListener?
    private var browser: NetServiceBrowser?
    private var services = [String: NetService]()
    private var discovered = [String: String]()
    private var attempts = [ObjectIdentifier: ClipChannel]()
    private var connections = [String: ClipChannel]()
    private var maintenance: Task<Void, Never>?
    weak var owner: SharedClipboard?

    init(root: String, signing: Curve25519.Signing.PrivateKey, peers: [String: ClipPeer], owner: SharedClipboard) {
        self.root = root
        self.signing = signing
        self.localKey = signing.publicKey.rawRepresentation.base64EncodedString()
        self.peers = peers
        self.owner = owner
    }

    private static func tcp() -> NWParameters {
        let config = NWParameters.tcp
        (config.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        config.allowLocalEndpointReuse = true
        return config
    }

    func start() {
        let discover = peers.values.contains { $0.policy != .tailscaleOnly }
        do {
            let server = try NWListener(using: Self.tcp(), on: 47824)
            listener = server
            if discover {
                server.service = NWListener.Service(name: ClipPeer.instance(localKey), type: Self.serviceType)
            }
            server.newConnectionHandler = { [weak self] incoming in
                Task { @MainActor in
                    guard let self, self.maintenance != nil,
                          case let .hostPort(.ipv4(ip), _) = incoming.endpoint else {
                        incoming.cancel()
                        return
                    }
                    let address = ip.rawValue.map { String($0) }.joined(separator: ".")
                    guard self.peers.values.contains(where: { $0.accepts(address) }) else {
                        incoming.cancel()
                        return
                    }
                    self.connect(incoming, address: address, expectedKey: nil)
                }
            }
            server.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    Task { @MainActor in self?.owner?.notice = "无法监听剪贴板连接，请检查网络和本地网络权限。" }
                }
            }
            server.start(queue: .main)
        } catch { owner?.notice = "无法监听剪贴板连接。" }
        if discover {
            let lookup = NetServiceBrowser()
            browser = lookup
            lookup.delegate = self
            lookup.schedule(in: .main, forMode: .common)
            lookup.searchForServices(ofType: Self.serviceType + ".", inDomain: "local.")
        }

        maintenance = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                self?.maintain(ping: round % 3 == 2)
                round += 1
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    func stop() {
        maintenance?.cancel()
        maintenance = nil
        owner = nil
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        for service in services.values { service.delegate = nil; service.stop() }
        services.removeAll()
        discovered.removeAll()
        listener?.cancel()
        listener = nil
        for channel in attempts.values { channel.close() }
        attempts.removeAll()
        connections.removeAll()
    }

    func channel(_ key: String) -> ClipChannel? {
        guard let channel = connections[key], !channel.closed else { return nil }
        return channel
    }

    func broadcast(_ offer: ClipFrame) {
        for channel in connections.values {
            Task { try? await channel.send(offer) }
        }
    }

    private func maintain(ping: Bool) {
        for (key, peer) in peers {
            if ping, channel(key) == nil, discovered[key] == nil {
                services[key]?.resolve(withTimeout: 5)
            }
            if let channel = channel(key) {
                if channel.lastRead.duration(to: .now) >= .seconds(60) || !peer.accepts(channel.address) {
                    channel.close()
                } else if ping {
                    Task { try? await channel.send(ClipFrame(op: "ping")) }
                }
            }
            dial(key)
        }
    }

    private func dial(_ key: String) {
        guard let config = peers[key], maintenance != nil else { return }
        let active = channel(key)
        let onTailnet = active.map { ClipPeer.isTailnet($0.address) } ?? false
        if active != nil && !onTailnet { return }
        let candidates = [discovered[key], config.address].compactMap { $0 }
        for address in candidates {
            guard config.accepts(address), active == nil || !ClipPeer.isTailnet(address),
                  !attempts.values.contains(where: { $0.expectedKey == key && $0.address == address }),
                  let ip = IPv4Address(address) else { continue }
            let socket = NWConnection(host: .ipv4(ip), port: 47824, using: Self.tcp())
            connect(socket, address: address, expectedKey: key)
        }
    }

    private func connect(_ connection: NWConnection, address: String, expectedKey: String?) {
        guard attempts.count < 2 * peers.count + 8 else { connection.cancel(); return }
        let channel = ClipChannel(connection, address: address, expectedKey: expectedKey)
        let id = ObjectIdentifier(channel)
        attempts[id] = channel
        Task {
            defer {
                channel.close()
                attempts[id] = nil
                if connections[channel.peer] === channel {
                    connections[channel.peer] = nil
                    owner?.disconnected(channel)
                }
            }
            do {
                try await channel.authenticate(root: root, signing: signing, allowed: peers)
                let key = channel.peer
                guard maintenance != nil, attempts[id] === channel else { return }
                if let previous = self.channel(key) {
                    // Prefer a direct LAN link. Simultaneous opens on the same
                    // network both retain the smaller key's outgoing socket.
                    let oldTail = ClipPeer.isTailnet(previous.address)
                    let newTail = ClipPeer.isTailnet(address)
                    let outgoingWins = localKey < key
                    if oldTail == newTail {
                        guard (expectedKey != nil) == outgoingWins,
                              (previous.expectedKey != nil) != outgoingWins else { return }
                    } else if newTail { return }
                    previous.close()
                    owner?.disconnected(previous)
                }
                connections[key] = channel
                owner?.connected(channel)
                while !channel.closed {
                    let frame = try await channel.receive()
                    guard connections[key] === channel else { return }
                    try await owner?.received(frame, on: channel)
                }
            } catch {
                // An unauthenticated LAN peer must not trigger user-facing messages.
                return
            }
        }
    }
}

extension ClipTransport: @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard browser === self.browser, let base = ClipPeer.instanceBase(service.name), let key = peers.first(where: {
            $0.value.policy != .tailscaleOnly && ClipPeer.instance($0.key).lowercased() == base
        })?.key else { return }
        services[key]?.stop()
        services[key] = service
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        guard browser === self.browser,
              let key = services.first(where: { $0.value.name.caseInsensitiveCompare(service.name) == .orderedSame })?.key else { return }
        services.removeValue(forKey: key)?.stop()
        discovered[key] = nil
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port == Self.port, let key = services.first(where: { $0.value === sender })?.key else { return }
        for data in sender.addresses ?? [] where data.count >= MemoryLayout<sockaddr_in>.size {
            var socket = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard socket.sin_family == AF_INET else { continue }
            var bytes = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &socket.sin_addr, &bytes, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let address = String(cString: bytes)
            guard LANDiscovery.localURL(address: address, port: Self.port) != nil else { continue }
            discovered[key] = address
            dial(key)
            return
        }
    }
}
