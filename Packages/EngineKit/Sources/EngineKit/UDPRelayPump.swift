import Foundation
import Network

/// UDP 转发里应用的一端,一次收发一批。读到 nil 或空表示结束。
public protocol DatagramEndpoint: Sendable {
    func read(_ completion: @escaping @Sendable ([(Data, NWEndpoint)]?, (any Error)?) -> Void)
    func write(_ datagrams: [(Data, NWEndpoint)], _ completion: @escaping @Sendable ((any Error)?) -> Void)
}

/// 应用 ⇄ SOCKS5 UDP 中继的双向转发。
///
/// 去程整批交给系统;回程写一批的同时继续收,写完把攒下的一起写,包越密每批越大,不密时不多等。
/// `relay` 必须跑在 ``makeQueue()`` 给的串行队列上:回程同时挂着多个收的请求,并行回调会打乱顺序。
/// 同一个目标的头和地址只解析一次。
public final class UDPRelayPump: @unchecked Sendable {
    /// 应用收得慢时最多攒这么多,再多先留在系统缓冲里。
    private static let maxPending = 256
    /// 同时挂着几个收的请求。只挂一个时系统一个包一个包地交,吞吐只有一半。
    private static let receives = 32

    private let app: any DatagramEndpoint
    private let relay: NWConnection
    private let onTraffic: @Sendable (_ up: Int64, _ down: Int64) -> Void
    private let onEnd: @Sendable (RelayEnd) -> Void

    private let lock = NSLock()
    private var ended = false
    private var pending: [(Data, NWEndpoint)] = []
    private var isWriting = false
    /// 因为攒太多而停下的收的请求数。
    private var paused = 0
    // 去程、回程的回调各自依次执行,这两组缓存不用加锁。
    private var outgoing: (endpoint: NWEndpoint, header: [UInt8])?
    private var incoming: (header: Data, endpoint: NWEndpoint)?

    public init(
        app: any DatagramEndpoint, relay: NWConnection,
        onTraffic: @escaping @Sendable (_ up: Int64, _ down: Int64) -> Void, onEnd: @escaping @Sendable (RelayEnd) -> Void
    ) {
        self.app = app
        self.relay = relay
        self.onTraffic = onTraffic
        self.onEnd = onEnd
    }

    /// 之后由挂起的回调持有自己,直到结束。
    public func start() {
        pumpOut()
        receive(Self.receives)
    }

    public static func makeQueue() -> DispatchQueue { DispatchQueue(label: "com.appidge.udp-relay", qos: .utility) }

    private func receive(_ count: Int) {
        relay.batch { for _ in 0..<count { pumpIn() } }
    }

    private func pumpOut() {
        app.read { [self] datagrams, error in
            guard error == nil, let datagrams, !datagrams.isEmpty else { return finish(.app, error) }
            var sent: Int64 = 0
            relay.batch {
                for (payload, endpoint) in datagrams {
                    guard let header = header(for: endpoint) else { continue }
                    var framed = Data(capacity: header.count + payload.count)
                    framed.append(contentsOf: header)
                    framed.append(payload)
                    relay.send(content: framed, completion: .idempotent)
                    sent += Int64(payload.count)
                }
            }
            onTraffic(sent, 0)
            pumpOut()
        }
    }

    private func header(for endpoint: NWEndpoint) -> [UInt8]? {
        if let outgoing, outgoing.endpoint == endpoint { return outgoing.header }
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let name = switch host {
        case .name(let name, _): name
        case .ipv4(let address): "\(address)"
        case .ipv6(let address): "\(address)"
        @unknown default: ""
        }
        guard !name.isEmpty, let header = try? SOCKS5UDPDatagram.header(host: name, port: port.rawValue) else { return nil }
        outgoing = (endpoint, header)
        return header
    }

    private func pumpIn() {
        relay.receiveMessage { [self] data, _, _, error in
            guard error == nil, let data else { return finish(.remote, error) }
            // 坏包丢掉,不影响后面的。
            let datagram = unwrap(data)
            let (batch, goesOn) = lock.withLock {
                if let datagram { pending.append(datagram) }
                let isFull = pending.count >= Self.maxPending
                if isFull { paused += 1 }
                return (nextBatch(), !isFull)
            }
            if let batch { write(batch) }
            if goesOn { pumpIn() }
        }
    }

    private func unwrap(_ data: Data) -> (Data, NWEndpoint)? {
        guard let length = try? SOCKS5UDPDatagram.headerLength(data) else { return nil }
        let header = data.prefix(length), payload = data.dropFirst(length)
        if let incoming, incoming.header == header { return (payload, incoming.endpoint) }
        guard let source = try? SOCKS5UDPDatagram.decode(Array(header)), let port = NWEndpoint.Port(rawValue: source.port) else { return nil }
        let endpoint = NWEndpoint.hostPort(host: .init(source.host), port: port)
        incoming = (Data(header), endpoint)
        return (payload, endpoint)
    }

    /// 锁内调用。上一批还没写完时先攒着。
    private func nextBatch() -> [(Data, NWEndpoint)]? {
        guard !isWriting, !pending.isEmpty, !ended else { return nil }
        isWriting = true
        defer { pending = [] }
        return pending
    }

    private func write(_ batch: [(Data, NWEndpoint)]) {
        app.write(batch) { [self] error in
            guard error == nil else { return finish(.app, error) }
            onTraffic(0, batch.reduce(0) { $0 + Int64($1.0.count) })
            let (next, resumes) = lock.withLock {
                isWriting = false
                defer { paused = 0 }
                return (nextBatch(), paused)
            }
            if let next { write(next) }
            if resumes > 0 { receive(resumes) }
        }
    }

    private func finish(_ side: RelaySide, _ error: (any Error)?) {
        let isFirst = lock.withLock {
            defer { (ended, pending) = (true, []) }
            return !ended
        }
        if isFirst { onEnd(RelayEnd(side: side, error: error)) }
    }
}
