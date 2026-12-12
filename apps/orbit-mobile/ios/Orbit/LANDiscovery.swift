import Darwin
import Foundation

@MainActor final class LANDiscovery: NSObject {
    private var browser: NetServiceBrowser?
    private var resolver: NetService?
    private var instance = ""
    private var port = 0
    private var found: ((URL) -> Void)?
    private var candidates = Set<URL>()
    private let limit = 4

    func start(key: String, port: Int, found: @escaping (URL) -> Void) {
        stop()
        guard key.utf8.count == 64, key.allSatisfy(\.isHexDigit),
              (1...65535).contains(port), Self.hasLocalInterface else { return }
        instance = "Orbit-\(key.prefix(16))"
        self.port = port
        self.found = found

        // Browse by type so we don't announce a paired computer's name on every Wi-Fi network.
        let browser = NetServiceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.schedule(in: .main, forMode: .common)
        browser.searchForServices(ofType: "_orbit-core._tcp.", inDomain: "local.")
    }

    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        resolver?.delegate = nil
        resolver?.stop()
        resolver = nil
        found = nil
        candidates.removeAll()
    }

    deinit {
        browser?.delegate = nil
        browser?.stop()
        resolver?.delegate = nil
        resolver?.stop()
    }

    static var hasLocalInterface: Bool { hasLAN(reaching: nil) }

    static func localURL(address: String, port: Int) -> URL? {
        var ip = in_addr()
        guard (1...65535).contains(port), !address.utf8.contains(0),
              inet_pton(AF_INET, address, &ip) == 1,
              hasLAN(reaching: UInt32(bigEndian: ip.s_addr)) else { return nil }
        return URL(string: "https://\(address):\(port)")
    }

    private static func isPrivate(_ ip: UInt32) -> Bool {
        switch ip {
        case 0x0A00_0000...0x0AFF_FFFF, 0xAC10_0000...0xAC1F_FFFF, 0xC0A8_0000...0xC0A8_FFFF:
            return true
        default: return false
        }
    }

    // Check the current addresses and netmasks even for cached candidates after a network change.
    private static func hasLAN(reaching peer: UInt32?) -> Bool {
        if let peer, !isPrivate(peer) { return false }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return false }
        defer { freeifaddrs(first) }

        let required = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = current?.pointee {
            current = interface.ifa_next
            guard interface.ifa_flags & required == required,
                  interface.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  let name = interface.ifa_name,
                  let address = interface.ifa_addr, address.pointee.sa_family == AF_INET,
                  let netmask = interface.ifa_netmask else { continue }
            // iOS uses enN for infrastructure Wi-Fi and Ethernet, unlike utun, pdp_ip or awdl.
            let device = String(cString: name)
            guard device.hasPrefix("en"), UInt(device.dropFirst(2)) != nil else { continue }

            let local = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let hostMask = ~mask
            guard isPrivate(local), mask != 0, hostMask != 0, hostMask & (hostMask &+ 1) == 0 else { continue }
            guard let peer else { return true }
            guard local != peer, (local & mask) == (peer & mask) else { continue }
            let host = peer & hostMask
            if hostMask == 1 || (host != 0 && host != hostMask) { return true }
        }
        return false
    }
}

// Both delegates are scheduled on the main run loop. Discovery supplies untrusted
// candidates only. The connection layer verifies the paired computer's pin.
extension LANDiscovery: @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        if browser === self.browser { stop() }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard browser === self.browser, service.name == instance, resolver == nil else { return }
        resolver = service
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.resolve(withTimeout: 0)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender === resolver, sender.port == port else { return }
        for data in sender.addresses ?? [] {
            guard sender === resolver, candidates.count < limit else { return }
            guard data.count >= MemoryLayout<sockaddr_in>.size else { continue }
            var socket = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard socket.sin_family == AF_INET else { continue }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &socket.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil,
                  let url = Self.localURL(address: String(cString: buffer), port: port),
                  candidates.insert(url).inserted else { continue }
            found?(url)
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard sender === resolver else { return }
        sender.delegate = nil
        sender.stop()
        resolver = nil
    }
}
