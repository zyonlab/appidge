import Foundation
import Network

/// 转发的一端。`read` 回调里数据为 nil 或空表示对方不再发送。
public protocol RelayEndpoint: Sendable {
    func read(_ completion: @escaping @Sendable (Data?, (any Error)?) -> Void)
    func write(_ data: Data, _ completion: @escaping @Sendable ((any Error)?) -> Void)
    /// 只关「写」这一半,仍可继续读。
    func finishWriting()
    func close(_ error: (any Error)?)
}

public enum RelaySide: Sendable {
    case app, remote
}

/// 一条转发怎么结束的:先结束的一边,以及出错时的错误。
public struct RelayEnd: Sendable {
    public let side: RelaySide
    public let error: (any Error)?
}

/// 双向转发一条 TCP 连接:读一端、写另一端,写完才读下一块(天然背压)。
/// 一边说完了只关对应的那半边,另一边照常收发;两边都说完或任一方向出错才整条结束。
public final class TCPRelay: @unchecked Sendable {
    /// 应用已说完、远端一直没动静时的等待(秒):请求可能还在处理,放宽。
    public static let appClosedLinger: TimeInterval = 120
    /// 远端已说完、应用迟迟不关。
    public static let remoteClosedLinger: TimeInterval = 10

    private let app: any RelayEndpoint
    private let remote: any RelayEndpoint
    private let onData: @Sendable (RelaySide, Data) -> Void
    private let onEnd: @Sendable (RelayEnd) -> Void

    private let lock = NSLock()
    private var firstDone: RelaySide?
    private var ended = false
    /// 半关闭后的空闲计时;期间有数据就清零重来。
    private var idleSince: TimeInterval?

    public init(
        app: any RelayEndpoint, remote: any RelayEndpoint,
        onData: @escaping @Sendable (RelaySide, Data) -> Void, onEnd: @escaping @Sendable (RelayEnd) -> Void
    ) {
        self.app = app
        self.remote = remote
        self.onData = onData
        self.onEnd = onEnd
    }

    /// 之后由挂起的读回调持有自己,直到结束。
    public func start() {
        pump(from: .app)
        pump(from: .remote)
    }

    /// 由外部的低频节拍调用;双向都开着的连接永不超时。
    public func closeIfLingering(now: TimeInterval) {
        let expired: RelaySide? = lock.withLock {
            guard !ended, let firstDone else { return nil }
            guard let since = idleSince else {
                idleSince = now
                return nil
            }
            return now - since > (firstDone == .app ? Self.appClosedLinger : Self.remoteClosedLinger) ? firstDone : nil
        }
        if let expired { finish(expired, nil) }
    }

    private func pump(from side: RelaySide) {
        let (source, sink) = side == .app ? (app, remote) : (remote, app)
        source.read { [self] data, error in
            guard error == nil else { return finish(side, error) }
            guard let data, !data.isEmpty else { return sourceDone(side, sink) }
            sink.write(data) { [self] error in
                guard error == nil else { return finish(side == .app ? .remote : .app, error) }
                lock.withLock { idleSince = nil }
                onData(side, data)
                pump(from: side)
            }
        }
    }

    private func sourceDone(_ side: RelaySide, _ sink: any RelayEndpoint) {
        let first: RelaySide? = lock.withLock {
            defer { firstDone = firstDone ?? side }
            return firstDone
        }
        if let first { finish(first, nil) } else { sink.finishWriting() }
    }

    private func finish(_ side: RelaySide, _ error: (any Error)?) {
        let end: RelayEnd? = lock.withLock {
            guard !ended else { return nil }
            ended = true
            // 一边已经说完,之后另一边直接断开(常见于整个关掉)只是收尾,不算失败。
            return firstDone.map { RelayEnd(side: $0, error: nil) } ?? RelayEnd(side: side, error: error)
        }
        guard let end else { return }
        app.close(error)
        remote.close(error)
        onEnd(end)
    }
}

/// `NWConnection` 作为转发的一端。
public final class NWConnectionEndpoint: RelayEndpoint, @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var reachedEnd = false

    public init(_ connection: NWConnection) { self.connection = connection }

    public func read(_ completion: @escaping @Sendable (Data?, (any Error)?) -> Void) {
        // 最后一块数据常和结束标记一起到。之后再读会得到 ENODATA 错误,那是正常结束,不是故障。
        guard !lock.withLock({ reachedEnd }) else { return completion(nil, nil) }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            if isComplete { lock.withLock { reachedEnd = true } }
            // 数据也可能和错误一起到:先交数据,错误留给下一次读。
            if let data, !data.isEmpty { completion(data, nil) } else { completion(nil, error) }
        }
    }

    public func write(_ data: Data, _ completion: @escaping @Sendable ((any Error)?) -> Void) {
        connection.send(content: data, completion: .contentProcessed { completion($0) })
    }

    public func finishWriting() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
    }

    public func close(_ error: (any Error)?) { connection.cancel() }
}
