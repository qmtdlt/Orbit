import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

extension PairedHost {
    var sshKey: String {
        let scope = Data((originKey + "/" + credentials.ticket).utf8)
        return "ssh/" + Data(SHA256.hash(data: scope)).base64EncodedString()
    }
}

struct SSHProfile: Codable, Equatable {
    var lanAddress: String
    var port: Int
    var username: String
    var password: String
    var fingerprint: String?
}

struct SSHDestination {
    enum Route: String {
        case lan = "局域网"
        case tailscale = "Tailscale"
    }

    let host: String
    let route: Route
    var label: String { route.rawValue }

    // Reuse the paired host's policy and verified LAN discovery, never its HTTPS port.
    // A separate discovery must not change the route of a running chat.
    @MainActor static func routes(for core: Connection, profile: SSHProfile) async -> [Self] {
        var routes: [Self] = []
        let policy = core.policy
        if policy != .tailscaleOnly, LANDiscovery.hasLocalInterface {
            let address: String?
            if !profile.lanAddress.isEmpty {
                address = profile.lanAddress
            } else if let current = core.connectedLANAddress {
                address = current
            } else if let lan = core.record.lan {
                var record = core.record
                record.policy = .lanOnly
                let discovery = HostRouter()
                defer { discovery.reset() }
                let sessions = try? await discovery.sessions(for: record)
                // A cached address is usable without Core only with a pinned SSH host key.
                let hint = profile.fingerprint == nil ? nil : lan.candidates.first {
                    LANDiscovery.localURL(address: $0, port: profile.port) != nil
                }
                address = sessions?.endpoint.url.host ?? hint
            } else {
                address = nil
            }
            if let address, LANDiscovery.localURL(address: address, port: profile.port) != nil {
                routes.append(Self(host: address, route: .lan))
            }
        }
        if policy != .lanOnly, let host = core.record.credentials.origin.host(percentEncoded: false) {
            routes.append(Self(host: host, route: .tailscale))
        }
        return routes
    }
}

// Each attempt owns one NIO loop. All mutable transport state, including the
// authentication callbacks and the child channel, stays on that loop.
final class SSHTransport: @unchecked Sendable {
    enum Event: Sendable {
        case verify(String)
        case unreachable
        case connected
        case closed(String)
    }

    private let loop = MultiThreadedEventLoopGroup.singleton.next()
    private let destination: SSHDestination
    private let profile: SSHProfile
    private let receive: @MainActor @Sendable (Event) -> Void
    fileprivate let output: @Sendable (ArraySlice<UInt8>) -> Void
    private var connection: Channel?
    private var shell: Channel?
    private var deadline: Scheduled<Void>?
    private var stopped = false
    private var verified = false
    private var offeredPassword = false
    private var columns = 80
    private var rows = 24

    init(profile: SSHProfile, destination: SSHDestination, output: @escaping @Sendable (ArraySlice<UInt8>) -> Void,
         notify: @escaping @MainActor @Sendable (Event) -> Void) {
        self.destination = destination
        self.profile = profile
        self.output = output
        self.receive = notify
    }

    private func notify(_ event: Event) {
        DispatchQueue.main.async { [receive] in receive(event) }
    }

    @MainActor func start() {
        guard destination.route != .lan || LANDiscovery.localURL(address: destination.host, port: profile.port) != nil else {
            notify(.unreachable)
            return
        }
        loop.execute { [self] in
            guard !stopped else { return }
            deadline = loop.scheduleTask(in: .seconds(destination.route == .lan ? 8 : 20)) {
                self.finish(self.offeredPassword ? .closed("SSH 登录超时。") : .unreachable)
            }
            // Only start SSH on the winning socket when DNS returns several addresses.
            ClientBootstrap(group: loop)
                .channelOption(ChannelOptions.autoRead, value: false)
                .connectTimeout(.seconds(destination.route == .lan ? 3 : 10))
                .connect(host: destination.host, port: profile.port)
                .whenComplete { result in
                    switch result {
                    case .success(let channel): self.open(channel)
                    case .failure: self.finish(.unreachable)
                    }
                }
        }
    }

    private func open(_ channel: Channel) {
        guard !stopped else { channel.close(promise: nil); return }
        connection = channel
        channel.closeFuture.whenComplete { _ in
            self.finish(self.verified ? .closed("SSH 连接已断开。") : .unreachable)
        }
        let handler = NIOSSHHandler(
            role: .client(.init(userAuthDelegate: self, serverAuthDelegate: self)),
            allocator: channel.allocator, inboundChildChannelInitializer: nil)
        do {
            let pipeline = channel.pipeline.syncOperations
            try pipeline.addHandler(handler)
            try pipeline.addHandler(SSHErrorHandler(transport: self))
        } catch {
            finish(.closed("无法初始化 SSH 连接。"))
            return
        }
        let promise = loop.makePromise(of: Channel.self)
        promise.futureResult.whenFailure { _ in
            self.finish(self.verified ? .closed("无法打开 SSH 会话。") : .unreachable)
        }
        handler.createChannel(promise, channelType: .session) { child, _ in
            child.eventLoop.makeCompletedFuture {
                try child.pipeline.syncOperations.addHandler(SSHShellHandler(transport: self))
            }
        }
        channel.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in
            self.finish(.closed("无法读取 SSH 连接。"))
        }
    }

    fileprivate func requestTerminal(_ channel: Channel) {
        channel.closeFuture.whenComplete { _ in self.finish(.closed("终端会话已结束。")) }
        channel.triggerUserOutboundEvent(SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true, term: "xterm-256color", terminalCharacterWidth: columns,
            terminalRowHeight: rows, terminalPixelWidth: 0, terminalPixelHeight: 0,
            terminalModes: .init([:])), promise: nil)
    }

    fileprivate func ready(_ channel: Channel) {
        guard !stopped, shell == nil else { return }
        shell = channel
        deadline?.cancel()
        deadline = nil
        sendSize()
        notify(.connected)
    }

    func send(_ data: ArraySlice<UInt8>) {
        loop.execute { [self] in
            guard let shell else { return }
            let packet = SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: data)))
            shell.writeAndFlush(packet).whenFailure { _ in self.finish(.closed("发送失败，连接已断开。")) }
        }
    }

    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        loop.execute {
            self.columns = columns
            self.rows = rows
            self.sendSize()
        }
    }

    private func sendSize() {
        shell?.triggerUserOutboundEvent(SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: columns, terminalRowHeight: rows,
            terminalPixelWidth: 0, terminalPixelHeight: 0), promise: nil)
    }

    func close() {
        loop.execute { self.finish(nil) }
    }

    fileprivate func finish(_ event: Event?) {
        guard !stopped else { return }
        stopped = true
        deadline?.cancel()
        deadline = nil
        shell = nil
        if let channel = connection {
            connection = nil
            // Leave the current SSH state-machine callback before closing the socket.
            loop.execute { channel.close(promise: nil) }
        }
        if let event { notify(event) }
    }
}

extension SSHTransport: NIOSSHClientServerAuthenticationDelegate, NIOSSHClientUserAuthenticationDelegate {
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise promise: EventLoopPromise<Void>) {
        let key = String(openSSHPublicKey: hostKey).split(separator: " ")
        guard !stopped, key.count == 2, let bytes = Data(base64Encoded: String(key[1])) else {
            finish(.closed("无法读取 SSH 主机密钥。"))
            promise.fail(CancellationError())
            return
        }
        let fingerprint = "SHA256:" + Data(SHA256.hash(data: bytes)).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        guard let trusted = profile.fingerprint else {
            // A fresh connection after confirmation must prove the same identity.
            finish(.verify(fingerprint))
            promise.fail(CancellationError())
            return
        }
        guard fingerprint == trusted else {
            finish(.closed("主机指纹已变更，已阻止连接。请向电脑端核实，确认后再忘记旧配置并重新设置。"))
            promise.fail(CancellationError())
            return
        }
        verified = true
        promise.succeed(())
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise promise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !stopped, verified, !offeredPassword, availableMethods.contains(.password) else {
            finish(.closed(offeredPassword ? "登录失败，请检查用户名、密码及电脑的登录权限。" : "此电脑不接受 SSH 密码登录。"))
            promise.fail(CancellationError())
            return
        }
        offeredPassword = true
        promise.succeed(.init(username: profile.username, serviceName: "",
                              offer: .password(.init(password: profile.password))))
    }
}

private final class SSHErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any
    let transport: SSHTransport
    init(transport: SSHTransport) { self.transport = transport }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        transport.finish(.closed("SSH 通信失败，请检查端口和服务器配置。"))
    }
}

private final class SSHShellHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    let transport: SSHTransport
    private var requestedShell = false
    init(transport: SSHTransport) { self.transport = transport }

    func channelActive(context: ChannelHandlerContext) {
        transport.requestTerminal(context.channel)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent where !requestedShell:
            requestedShell = true
            context.channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
        case is ChannelSuccessEvent:
            transport.ready(context.channel)
        case is ChannelFailureEvent:
            transport.finish(.closed("服务器拒绝打开交互式终端。"))
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .byteBuffer(let buffer) = unwrapInboundIn(data).data {
            transport.output(Array(buffer.readableBytesView)[...])
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        transport.finish(.closed("终端连接已中断。"))
    }
}
