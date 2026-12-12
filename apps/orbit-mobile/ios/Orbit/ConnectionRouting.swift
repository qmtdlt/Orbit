import CryptoKit
import Foundation
import Observation
import OSLog
import Security

enum ConnectionPolicy: String, Codable, CaseIterable, Identifiable {
    case automatic, lanOnly, tailscaleOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: "智能选择"
        case .lanOnly: "仅局域网"
        case .tailscaleOnly: "仅 Tailscale"
        }
    }

    enum Plan: Equatable {
        case direct(OrbitEndpoint)
        case discover(LANIdentity, parallel: OrbitEndpoint?)
        case unavailable
    }

    func plan(origin: URL, lan: LANIdentity?, localInterface: @autoclosure () -> Bool) -> Plan {
        let remote = OrbitEndpoint.tailscale(origin)
        switch self {
        case .tailscaleOnly:
            return .direct(remote)
        case .lanOnly:
            guard let lan, localInterface() else { return .unavailable }
            return .discover(lan, parallel: nil)
        case .automatic:
            guard let lan, localInterface() else { return .direct(remote) }
            return .discover(lan, parallel: remote)
        }
    }
}

// This identity is learned over the already trusted pairing connection, never
// from a Bonjour announcement. Addresses are only hints, including the last hit.
struct LANIdentity: Codable, Equatable {
    let key: String
    let port: Int
    let addresses: [String]
    var lastAddress: String?

    init?(info: [String: String], previous: LANIdentity? = nil) {
        guard let key = info["lanKey"], key.utf8.count == 64,
              key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let port = info["lanPort"].flatMap(Int.init), (1...65535).contains(port) else { return nil }
        self.key = key
        self.port = port
        addresses = (info["lanAddresses"] ?? "").split(separator: ",").prefix(8).map(String.init)
        if previous?.key == key { lastAddress = previous?.lastAddress }
    }

    var candidates: [String] {
        var seen = Set<String>()
        return ([lastAddress].compactMap { $0 } + addresses).filter { seen.insert($0).inserted }
    }
}

enum OrbitEndpoint: Equatable {
    case tailscale(URL)
    case lan(URL, key: String)

    var url: URL {
        switch self {
        case .tailscale(let url), .lan(let url, _): url
        }
    }

    var isLAN: Bool {
        if case .lan = self { return true }
        return false
    }
}

// Each LAN origin has its own session and pin. Check the leaf, not an
// intermediate supplied by the peer. Never allow redirects carrying a ticket.
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    let endpoint: OrbitEndpoint?
    init(endpoint: OrbitEndpoint? = nil) { self.endpoint = endpoint }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard case let .lan(url, key)? = endpoint else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == url.host, space.port == url.port, space.proxyType == nil,
              let trust = space.serverTrust,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, let publicKey = SecCertificateCopyKey(leaf),
              let bytes = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              bytes.count == 65, bytes.first == 4,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == key,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

// One selection per computer, shared by history, live polling and commands.
// Only unauthenticated readiness requests race. The winner receives the work.
@MainActor @Observable final class HostRouter {
    private(set) var label: String?
    @ObservationIgnored private(set) var active: HostSessions?
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var selection: Selection?
    @ObservationIgnored private var nextDiscovery = ContinuousClock.now
    @ObservationIgnored private var healthCheck: Task<Void, Never>?

    @MainActor private final class Selection {
        let started = ProcessInfo.processInfo.systemUptime
        let discovery = LANDiscovery()
        var probes: [URL: Task<Void, Never>] = [:]
        var deadline: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<HostSessions, Error>] = [:]
        var tried = Set<URL>()
        var acceptingLAN = true
        var failure: Error = URLError(.cannotConnectToHost)
    }

    func reset() {
        generation += 1
        healthCheck?.cancel()
        healthCheck = nil
        if let selection { finish(selection, result: .failure(URLError(.networkConnectionLost))) }
        active?.cancelReads()
        active = nil
        label = nil
        nextDiscovery = .now
    }

    func connected(_ sessions: HostSessions) {
        guard active === sessions else { return }
        healthCheck?.cancel()
        healthCheck = nil
        let value = sessions.endpoint.isLAN ? "局域网" : "Tailscale"
        if label != value { label = value }
    }

    func failed(_ sessions: HostSessions, invalidate: Bool) {
        guard active === sessions else { return }
        label = nil
        if invalidate { reset() }
    }

    // A silently dropped TCP connection may not change NWPath. Only probe
    // when a normal read stalls, never during an idle live poll or an upload.
    func checkAfterStall(_ sessions: HostSessions, onLoss: @escaping () -> Void) {
        guard active === sessions, healthCheck == nil else { return }
        healthCheck = Task { [weak self] in
            do {
                try await sessions.checkReady(timeout: sessions.endpoint.isLAN ? 1.2 : 2)
            } catch {
                guard !Task.isCancelled, self?.active === sessions else { return }
                onLoss()
            }
            if !Task.isCancelled { self?.healthCheck = nil }
        }
    }

    func sessions(for host: PairedHost) async throws -> HostSessions {
        try Task.checkCancellation()
        if let active {
            if !active.endpoint.isLAN { considerLAN(for: host) }
            return active
        }

        let policy = host.policy ?? .automatic
        if selection == nil {
            switch policy.plan(origin: host.credentials.origin, lan: host.lan,
                               localInterface: LANDiscovery.hasLocalInterface) {
            case .direct(let endpoint):
                let sessions = HostSessions(endpoint)
                active = sessions
                return sessions
            case .discover(let lan, let parallel):
                let attempt = discover(lan)
                if let parallel { probe(parallel, in: attempt) }
            case .unavailable:
                throw URLError(.notConnectedToInternet)
            }
        }
        guard let attempt = selection else { throw CancellationError() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                attempt.waiters[id] = continuation
            }
        } onCancel: {
            Task { @MainActor in
                attempt.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    // A successful remote connection is immediately usable. Discovery can
    // upgrade the next request without interrupting a transfer already in flight.
    func considerLAN(for host: PairedHost, force: Bool = false) {
        guard active?.endpoint.isLAN == false, (host.policy ?? .automatic) == .automatic,
              let lan = host.lan, force || ContinuousClock.now >= nextDiscovery else { return }
        if force, let selection {
            finish(selection, result: .failure(URLError(.networkConnectionLost)))
        }
        guard selection == nil else { return }
        nextDiscovery = .now.advanced(by: .seconds(60))
        if LANDiscovery.hasLocalInterface { _ = discover(lan) }
    }

    private func discover(_ lan: LANIdentity) -> Selection {
        let attempt = Selection()
        selection = attempt
        nextDiscovery = .now.advanced(by: .seconds(60))
        for address in lan.candidates {
            if let url = LANDiscovery.localURL(address: address, port: lan.port) {
                probe(.lan(url, key: lan.key), in: attempt)
            }
        }
        attempt.discovery.start(key: lan.key, port: lan.port) { [weak self, weak attempt] url in
            guard let self, let attempt, self.selection === attempt, attempt.acceptingLAN else { return }
            self.probe(.lan(url, key: lan.key), in: attempt)
        }
        attempt.deadline = Task { [weak self, weak attempt] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            guard let self, let attempt, selection === attempt else { return }
            attempt.acceptingLAN = false
            attempt.discovery.stop()
            self.finishIfIdle(attempt)
            // URLRequest.timeoutInterval is an idle timeout. Bound the whole
            // race too, including address resolution and the TLS handshake.
            guard self.selection === attempt else { return }
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            if self.selection === attempt { self.finish(attempt, result: .failure(URLError(.timedOut))) }
        }
        return attempt
    }

    private func probe(_ endpoint: OrbitEndpoint, in attempt: Selection) {
        guard attempt.tried.insert(endpoint.url).inserted else { return }
        let sessions = HostSessions(endpoint)
        attempt.probes[endpoint.url] = Task { [weak self, weak attempt] in
            let outcome: Result<Void, Error>
            do {
                try await sessions.checkReady(timeout: endpoint.isLAN ? 1.2 : 4)
                outcome = .success(())
            } catch { outcome = .failure(error) }
            guard let self, let attempt, self.selection === attempt, !Task.isCancelled else { return }
            attempt.probes[endpoint.url] = nil
            switch outcome {
            case .success:
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - attempt.started) * 1000)
                let route = endpoint.isLAN ? "lan" : "tailscale"
                OrbitHTTP.log.info("Selected transport=\(route, privacy: .public) duration_ms=\(elapsed)")
                let previous = self.active
                self.active = sessions
                self.connected(sessions)
                if endpoint.isLAN {
                    self.finish(attempt, result: .success(sessions))
                    // Polling may otherwise stay on the remote route for 20s.
                    // Do not restart expensive catalog reads or any commands.
                    previous?.cancelReads(only: .live)
                } else {
                    self.resume(attempt, result: .success(sessions))
                    self.finishIfIdle(attempt)
                }
            case .failure(let error):
                if !endpoint.isLAN { attempt.failure = error }
                self.finishIfIdle(attempt)
            }
        }
    }

    private func finishIfIdle(_ attempt: Selection) {
        if !attempt.acceptingLAN && attempt.probes.isEmpty {
            finish(attempt, result: .failure(attempt.failure))
        }
    }

    private func finish(_ attempt: Selection, result: Result<HostSessions, Error>) {
        selection = nil
        attempt.deadline?.cancel()
        attempt.discovery.stop()
        for task in attempt.probes.values { task.cancel() }
        resume(attempt, result: result)
    }

    private func resume(_ attempt: Selection, result: Result<HostSessions, Error>) {
        let waiters = attempt.waiters
        attempt.waiters.removeAll()
        for waiter in waiters.values { waiter.resume(with: result) }
    }
}
