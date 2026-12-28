import Foundation
import IPCContract
import Network

/// Production ``ByteStream`` backed by a real `NWConnection` to the upstream proxy. This is the
/// live-network half of the SOCKS5 client, kept in its own file so the pure logic + connector
/// stay socket-free. Like ``NEFlowTransport``, it is never instantiated by EngineKitTests (see
/// the B4 architecture invariant): unit tests drive ``SOCKS5Connector`` through a scripted mock.
///
/// `NWConnection` is documented thread-safe, so we take the `@unchecked Sendable` conformance
/// deliberately — same justification as ``NEFlowTransport``.
public final class NWConnectionByteStream: DialableStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue

    /// 包装一条配置好、还没启动的连接(直连、UDP 中继用)。同时挂多个收的请求时,`queue` 必须是串行的。
    public init(connection: NWConnection, queue: DispatchQueue = .global(qos: .utility)) {
        self.connection = connection
        self.queue = queue
    }

    public convenience init(host: String, port: UInt16) {
        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 1080
        )
        self.init(connection: NWConnection(to: endpoint, using: .forwarding), queue: .global(qos: .userInitiated))
    }

    /// Dial the proxy the connector will speak to. Pulls host/port off the config DTO whose
    /// credentials also seed ``SOCKS5Connector/init(proxyServer:)``.
    public convenience init(proxyServer: ProxyServerDTO) {
        self.init(host: proxyServer.host, port: proxyServer.port)
    }

    /// Start the connection and suspend until it reaches `.ready` (or fails). Call once before
    /// handing this stream to the connector.
    public func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = ByteStreamContinuationBox(continuation)
            // 连接持有 handler,这里不能反过来强引用它。
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .ready:
                    guard let connection else { return box.cancelled() }
                    // `preferNoProxies` 只是「优先」:目标不通时系统仍会退回系统代理,再报 ready。
                    // 核对完才算连上,这样一个字节都不会送进那个代理。
                    connection.askForDetour { proxy in
                        box.resume(proxy.map { .failure(NWConnectionByteStreamError.detoured(via: $0)) } ?? .success(()))
                    }
                case .failed(let error):
                    box.resume(.failure(error))
                case .waiting(let error) where error.isRefused:
                    // 对方明确拒绝(代理没开)时 NWConnection 不报失败,只会一直等;原生 connect 会立刻报错。
                    box.resume(.failure(error))
                case .waiting(let error):
                    // 断网、解析失败等可能恢复,继续等到限时;到时报这个原因,比「超时」有用。
                    box.note(error)
                case .cancelled:
                    box.cancelled()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    /// 闲置之后还能不能用:没断开,网络也没变得走不通。
    public var isUsable: Bool { connection.state == .ready && connection.currentPath?.status == .satisfied }

    /// Tear the connection down. Safe to call more than once.
    public func close() {
        connection.cancel()
    }

    /// The live `NWConnection` underneath. After a successful `SOCKS5Connector.establish(...)` the
    /// handshake has consumed *exactly* its reply bytes (each phase reads an exact count), so the
    /// connection is left clean and now tunnels straight to the destination — hand it to the flow
    /// relay to pump raw bytes. Only meaningful post-handshake; touching it before/during the
    /// handshake races the connector's own reads.
    public var tunnelConnection: NWConnection { connection }

    public func write(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            })
        }
    }

    /// Read *exactly* `count` bytes. `minimumIncompleteLength == maximumLength == count` makes
    /// `NWConnection` wait until the full count arrives; a short/`isComplete` delivery means the
    /// peer closed early, which we surface as `connectionClosed`.
    public func read(exactly count: Int) async throws -> [UInt8] {
        guard count > 0 else { return [] }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let data, data.count == count else {
                    continuation.resume(throwing: NWConnectionByteStreamError.connectionClosed)
                    return
                }
                continuation.resume(returning: Array(data))
            }
        }
    }
}

public extension NWParameters {
    /// 转发用的 TCP:不经系统代理,小数据立刻发出。
    ///
    /// 应用自己关掉的 Nagle 到了我们新拨的这条连接上不起作用;不在这里关掉,连着写的几小段会等对方确认才发。
    static var forwarding: NWParameters {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        return ignoringSystemProxy(NWParameters(tls: nil, tcp: options))
    }

    /// 扩展自己拨出去的每条连接都要用它:目的地就是目的地,不许系统设置里的 HTTP/SOCKS 代理插进来。
    ///
    /// 只是「优先」,目标不通时系统仍会退回代理,由 ``NWConnectionByteStream/open()`` 拦下。
    ///
    /// 必须是 `preferNoProxies`。清空 `PrivacyContext.proxyConfigurations` **不管用**:空列表的意思是
    /// 「没有额外指定」,系统代理照样生效——标着直连的连接全被送进系统代理(80 端口会收到它回的 400)。
    static func ignoringSystemProxy(_ parameters: NWParameters) -> NWParameters {
        parameters.preferNoProxies = true
        return parameters
    }
}

public extension NWConnection {
    /// 连上之后问系统:这条连接是不是实际经过了某个代理。经过了就给出它的地址。
    func reportDetour(_ found: @escaping @Sendable (String) -> Void) {
        askForDetour { if let proxy = $0 { found(proxy) } }
    }

    /// 同上,没经过代理时回 nil。
    fileprivate func askForDetour(_ answer: @escaping @Sendable (String?) -> Void) {
        requestEstablishmentReport(queue: .global(qos: .userInitiated)) { report in
            guard let report, report.usedProxy else { return answer(nil) }
            answer(report.proxyEndpoint.map { "\($0)" } ?? "?")
        }
    }
}

public extension NWError {
    var isRefused: Bool { if case .posix(.ECONNREFUSED) = self { true } else { false } }
}

public enum NWConnectionByteStreamError: Error, Sendable {
    case cancelled
    case connectionClosed
    /// 系统把连接送进了某个代理,而不是目的地。
    case detoured(via: String)
    /// 一直没连上,被取消时最后已知的原因。
    case stillWaiting(NWError)
}

/// A `CheckedContinuation` can only be resumed once; `NWConnection`'s `stateUpdateHandler` can
/// fire `.cancelled` after `.ready`/`.failed`, so guard resumption with a lock — the same
/// pattern as ``NEFlowTransport``'s `ContinuationBox`.
private final class ByteStreamContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var lastProblem: NWError?

    func note(_ error: NWError) { lock.withLock { lastProblem = error } }

    func cancelled() {
        let problem = lock.withLock { lastProblem }
        resume(.failure(problem.map(NWConnectionByteStreamError.stillWaiting) ?? .cancelled))
    }

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume(_ result: Result<Void, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
