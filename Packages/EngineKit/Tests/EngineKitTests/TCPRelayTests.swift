import Foundation
import Testing
@testable import EngineKit

/// 手动喂数据的一端。
private final class FakeEnd: RelayEndpoint, @unchecked Sendable {
    private let lock = NSLock()
    private var reader: (@Sendable (Data?, (any Error)?) -> Void)?
    private var writeError: (any Error)?
    private(set) var written = Data()
    private(set) var finishedWriting = 0
    private(set) var closed = 0

    func read(_ completion: @escaping @Sendable (Data?, (any Error)?) -> Void) { lock.withLock { reader = completion } }
    func write(_ data: Data, _ completion: @escaping @Sendable ((any Error)?) -> Void) {
        lock.withLock { written.append(data) }
        completion(writeError)
    }
    func finishWriting() { lock.withLock { finishedWriting += 1 } }
    func close(_ error: (any Error)?) { lock.withLock { closed += 1 } }

    func send(_ text: String) { take()?(Data(text.utf8), nil) }
    func end(_ error: (any Error)? = nil) { take()?(nil, error) }
    func breakWrites() { writeError = POSIXError(.EPIPE) }
    private func take() -> (@Sendable (Data?, (any Error)?) -> Void)? {
        lock.withLock { defer { reader = nil }; return reader }
    }
}

private final class Log: @unchecked Sendable {
    var up = 0, down = 0
    var ends: [RelayEnd] = []
}

@Suite("TCPRelay — 双向转发、半关闭与结束归因")
struct TCPRelayTests {
    private let app = FakeEnd(), remote = FakeEnd(), log = Log()

    private func start() -> TCPRelay {
        let log = log
        let relay = TCPRelay(app: app, remote: remote, onData: { side, data in
            if side == .app { log.up += data.count } else { log.down += data.count }
        }, onEnd: { log.ends.append($0) })
        relay.start()
        return relay
    }

    @Test("应用发完就半关闭时,仍把回复收完(以前会直接断开远端)")
    func halfCloseKeepsReply() {
        _ = start()
        app.send("request")
        app.end()
        #expect(remote.finishedWriting == 1)
        #expect(remote.closed == 0)
        remote.send("late reply")
        #expect(app.written == Data("late reply".utf8))
        remote.end()
        #expect(log.ends.count == 1)
        #expect(log.ends.first?.side == .app)
        #expect(log.ends.first?.error == nil)
        #expect(app.closed == 1 && remote.closed == 1)
        #expect(log.up == 7 && log.down == 10)
    }

    @Test("远端先结束:通知应用,应用收尾后才算结束")
    func remoteEndsFirst() {
        _ = start()
        remote.end()
        #expect(app.finishedWriting == 1)
        #expect(log.ends.isEmpty)
        app.end()
        #expect(log.ends.map(\.side) == [.remote])
    }

    @Test("任一方向出错立即两端都关,且记下是哪一边、只上报一次")
    func errors() {
        _ = start()
        remote.end(POSIXError(.ECONNRESET))
        app.end()
        #expect(log.ends.map(\.side) == [.remote])
        #expect(log.ends.first?.error != nil)
        #expect(app.closed == 1 && remote.closed == 1)
    }

    @Test("一边已经说完,之后另一边的断开只是收尾,不算失败")
    func resetAfterDone() {
        _ = start()
        app.end()
        remote.end(POSIXError(.ECONNRESET))
        #expect(log.ends.map(\.side) == [.app])
        #expect(log.ends.first?.error == nil)
    }

    @Test("写不进应用 = 应用先走了")
    func appGone() {
        app.breakWrites()
        _ = start()
        remote.send("x")
        #expect(log.ends.map(\.side) == [.app])
    }

    @Test("半关闭后一直没动静才收尾;还在传就不打扰")
    func lingering() {
        let relay = start()
        relay.closeIfLingering(now: 0)
        relay.closeIfLingering(now: 10_000)
        #expect(log.ends.isEmpty, "双向都开着的长连接永不超时")
        app.end()
        relay.closeIfLingering(now: 100)
        remote.send("still going")
        relay.closeIfLingering(now: 100 + TCPRelay.appClosedLinger + 1)
        #expect(log.ends.isEmpty, "期间有数据,重新计时")
        relay.closeIfLingering(now: 101 + TCPRelay.appClosedLinger * 2 + 1)
        #expect(log.ends.count == 1)
    }
}
