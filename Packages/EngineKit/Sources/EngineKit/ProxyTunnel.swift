import Foundation
import IPCContract
import Network

/// 能自己拨号、自己关闭的字节流。`close()` 必须让挂起的 open/read/write 立刻报错返回。
public protocol DialableStream: AnyObject, ByteStream {
    func open() async throws
    func close()
}

/// 拨号失败,带着「断在哪一步、为什么」。
public struct DialError: Error, Sendable {
    public let failure: ConnectionFailureDTO
}

public struct DialTimeout: Error, Equatable, Sendable {}

/// 给一次操作限时:到点就 `cancel`(由它让操作报错返回),并把错误统一成 ``DialTimeout``。
/// 成功与到点谁先谁算,不会把刚连上的连接误关。
public func withDeadline<T: Sendable>(
    _ limit: Duration, cancel: @escaping @Sendable () -> Void, _ operation: () async throws -> T
) async throws -> T {
    let gate = DeadlineGate()
    let timer = Task {
        try await Task.sleep(for: limit)
        if gate.claim(.expired) { cancel() }
    }
    defer { timer.cancel() }
    do {
        let value = try await operation()
        guard gate.claim(.finished) else { throw DialTimeout() }
        return value
    } catch {
        if case NWConnectionByteStreamError.stillWaiting(let reason) = error { throw reason }
        throw gate.claim(.finished) ? error : DialTimeout()
    }
}

private final class DeadlineGate: @unchecked Sendable {
    enum Outcome { case finished, expired }
    private let lock = NSLock()
    private var outcome: Outcome?

    /// 第一个来的说了算;返回最终结果是不是自己这一方。
    func claim(_ candidate: Outcome) -> Bool {
        lock.withLock {
            outcome = outcome ?? candidate
            return outcome == candidate
        }
    }
}

/// 通过上游建隧道:连代理 → 握手。每一步限时,任何失败都关掉连接(以前会挂住不放)。
public enum ProxyTunnel {
    public struct Limits: Sendable {
        public let connect: Duration
        /// 含代理自己去连目标的时间。
        public let handshake: Duration

        public init(connect: Duration, handshake: Duration) {
            self.connect = connect
            self.handshake = handshake
        }

        public static let standard = Limits(connect: .seconds(10), handshake: .seconds(30))
        /// 后面还有候选时早点换下一台。
        public static let hasFallback = Limits(connect: .seconds(4), handshake: .seconds(10))
    }

    public static func establish(
        through server: ProxyServerDTO, toHost host: String, port: UInt16, over stream: some DialableStream, limits: Limits = .standard
    ) async throws {
        try await prepare(server, over: stream, limits: limits)
        try await request(server, toHost: host, port: port, over: stream, limits: limits)
    }

    /// 与目标无关的前半段:连上代理,SOCKS5 再问好、认证。做完可以先放着(见 ``WarmPool``)。
    static func prepare(_ server: ProxyServerDTO, over stream: some DialableStream, limits: Limits) async throws {
        try await open(server, over: stream, limits: limits) {
            if server.kind == .socks5 { try await SOCKS5Connector(proxyServer: server).greet(over: $0) }
        }
    }

    /// 后半段:让代理去连目标。
    static func request(
        _ server: ProxyServerDTO, toHost host: String, port: UInt16, over stream: some DialableStream, limits: Limits
    ) async throws {
        do {
            // SOCKS5 走到这里代理已经回过话,再没动静就是它在等目标。
            try await handshake(server, over: stream, limits, hasReplied: server.kind == .socks5) {
                switch server.kind {
                case .socks5: try await SOCKS5Connector(proxyServer: server).request(toHost: host, port: port, over: $0)
                case .httpConnect: try await tunnel(server, toHost: host, port: port, over: $0)
                }
            }
        } catch {
            stream.close()
            throw error
        }
    }

    /// 连上代理再做一次自定义握手(UDP ASSOCIATE 用)。
    public static func open<Stream: DialableStream, T: Sendable>(
        _ server: ProxyServerDTO, over stream: Stream, limits: Limits = .standard, handshake body: (any ByteStream) async throws -> T
    ) async throws -> T {
        do {
            try await connect(server, stream, limits)
            return try await handshake(server, over: stream, limits, body)
        } catch {
            stream.close()
            throw error
        }
    }

    /// 直连目标。默认限时与系统自己的 TCP 连接超时一致。
    public static func connectDirect(_ stream: some DialableStream, limit: Duration = .seconds(75)) async throws {
        do {
            try await withDeadline(limit, cancel: { stream.close() }, stream.open)
        } catch {
            stream.close()
            throw DialError(failure: FailureClassifier.classify(error, step: .directConnect))
        }
    }

    /// 代理链:只拨第一台,之后逐跳在同一条连接上握手。
    public static func establishChain<Stream: DialableStream>(
        _ servers: [ProxyServerDTO], toHost host: String, port: UInt16, limits: Limits = .standard,
        makeStream: (ProxyServerDTO) -> Stream
    ) async throws -> Stream {
        guard let first = servers.first else { throw ProxyStrategyError.noProxies }
        let stream = makeStream(first)
        do {
            try await connect(first, stream, limits)
            try await ChainConnector.connect(
                proxies: servers, destinationHost: host, destinationPort: port
            ) { proxy, targetHost, targetPort, _ in
                try await handshake(proxy, over: stream, limits) {
                    try await tunnel(proxy, toHost: targetHost, port: targetPort, over: $0)
                }
                return stream
            }
            return stream
        } catch {
            stream.close()
            throw error
        }
    }

    private static func connect(_ server: ProxyServerDTO, _ stream: some DialableStream, _ limits: Limits) async throws {
        do {
            try await withDeadline(limits.connect, cancel: { stream.close() }, stream.open)
        } catch {
            throw DialError(failure: FailureClassifier.classify(error, step: .proxyConnect, at: server))
        }
    }

    private static func tunnel(_ server: ProxyServerDTO, toHost host: String, port: UInt16, over stream: any ByteStream) async throws {
        switch server.kind {
        case .socks5: _ = try await SOCKS5Connector(proxyServer: server).establish(toHost: host, port: port, over: stream)
        case .httpConnect: try await HTTPConnectClient(proxyServer: server).establish(toHost: host, port: port, over: stream)
        }
    }

    private static func handshake<Stream: DialableStream, T: Sendable>(
        _ server: ProxyServerDTO, over stream: Stream, _ limits: Limits, hasReplied: Bool = false, _ body: (any ByteStream) async throws -> T
    ) async throws -> T {
        let watched = ReplyWatcher(stream)
        do {
            return try await withDeadline(limits.handshake, cancel: { stream.close() }, { try await body(watched) })
        } catch {
            // 代理回过话之后才超时,说明它在等目标。
            let step: FailureStepDTO = error is DialTimeout && (hasReplied || watched.hasReplied) ? .proxyTarget : .proxyHandshake
            throw DialError(failure: FailureClassifier.classify(error, step: step, at: server))
        }
    }
}

/// 透传读写,只记「对方有没有回过话」。
private final class ReplyWatcher: ByteStream, @unchecked Sendable {
    private let base: any ByteStream
    private let lock = NSLock()
    private var replied = false
    var hasReplied: Bool { lock.withLock { replied } }

    init(_ base: any ByteStream) { self.base = base }
    func write(_ bytes: [UInt8]) async throws { try await base.write(bytes) }
    func read(exactly count: Int) async throws -> [UInt8] {
        let bytes = try await base.read(exactly: count)
        lock.withLock { replied = true }
        return bytes
    }
}

/// 把各层错误归成用户能看懂的几类。
public enum FailureClassifier {
    public static func classify(_ error: any Error, step: FailureStepDTO, at server: ProxyServerDTO? = nil) -> ConnectionFailureDTO {
        let address = server.map { "\($0.host):\($0.port)" }
        func made(_ cause: FailureCauseDTO, _ step: FailureStepDTO = step, detail: String? = nil) -> ConnectionFailureDTO {
            ConnectionFailureDTO(step: step, cause: cause, at: address, detail: detail)
        }
        switch error {
        case let known as DialError: return known.failure
        case is DialTimeout: return made(.timeout)
        case is ProxyStrategyError: return made(.noProxy)
        case let error as SOCKS5Error: return socks(error) { made($0, $1, detail: $2) }
        case HTTPConnectError.proxyAuthenticationRequired: return made(.authentication)
        case HTTPConnectError.unexpectedStatus(let code): return made(.rejected, .proxyTarget, detail: "HTTP \(code)")
        case is HTTPConnectError, is SOCKS5UDPError: return made(.protocolMismatch)
        case NWError.dns: return made(.dns)
        default:
            guard let code = posixCode(error) else { return made(.other, detail: String(describing: error)) }
            return posix(code).map { made($0) } ?? made(.other, detail: "\(code)")
        }
    }

    private static func socks(
        _ error: SOCKS5Error, _ made: (FailureCauseDTO, FailureStepDTO, String?) -> ConnectionFailureDTO
    ) -> ConnectionFailureDTO {
        switch error {
        case .authenticationRequired, .authenticationFailed, .noAcceptableMethods, .credentialTooLong, .invalidAuthReply:
            made(.authentication, .proxyHandshake, nil)
        case .replyFailed(.connectionRefused): made(.refused, .proxyTarget, nil)
        case .replyFailed(.hostUnreachable), .replyFailed(.networkUnreachable): made(.unreachable, .proxyTarget, nil)
        case .replyFailed(.ttlExpired): made(.timeout, .proxyTarget, nil)
        case .replyFailed(.commandNotSupported): made(.rejected, .proxyHandshake, SOCKS5ReplyCode.commandNotSupported.description)
        case .replyFailed(let code): made(.rejected, .proxyTarget, code.description)
        case .unknownReplyCode(let code): made(.rejected, .proxyTarget, "SOCKS5 \(code)")
        default: made(.protocolMismatch, .proxyHandshake, nil)
        }
    }

    private static func posixCode(_ error: any Error) -> POSIXErrorCode? {
        if case NWError.posix(let code) = error { return code }
        if case NWConnectionByteStreamError.connectionClosed = error { return .ENOTCONN }
        // 系统只在直接连不通时才退回代理,所以真正的原因是目标不通。
        if case NWConnectionByteStreamError.detoured = error { return .EHOSTUNREACH }
        return (error as? POSIXError)?.code
    }

    private static func posix(_ code: POSIXErrorCode) -> FailureCauseDTO? {
        switch code {
        case .ECONNREFUSED: .refused
        case .ETIMEDOUT: .timeout
        case .ENETUNREACH, .EHOSTUNREACH, .ENETDOWN, .EHOSTDOWN, .EADDRNOTAVAIL: .unreachable
        case .ECONNRESET, .EPIPE, .ECONNABORTED: .reset
        case .ENOTCONN, .ENODATA: .closedEarly
        default: nil
        }
    }
}
