import Foundation
import IPCContract
import Testing
@testable import EngineKit

@Suite("WarmPool — 给远程代理预备连接")
struct WarmPoolTests {
    /// 问好的回复 + 连目标的回复。
    private static let healthy: [UInt8] = [5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0]
    private static let server = ProxyServerDTO(id: "p", host: "proxy", port: 1, kind: .socks5)

    private final class Factory: @unchecked Sendable {
        private let lock = NSLock()
        private var streams: [ScriptedUpstream] = []
        var unusable = false
        private let replies: @Sendable (Int) -> [UInt8]
        init(_ replies: @escaping @Sendable (Int) -> [UInt8] = { _ in healthy }) { self.replies = replies }
        func make() -> ScriptedUpstream {
            lock.withLock {
                streams.append(ScriptedUpstream(replies: replies(streams.count)))
                return streams[streams.count - 1]
            }
        }
        var made: [ScriptedUpstream] { lock.withLock { streams } }
    }

    private func pool(_ factory: Factory, worthwhile: Duration = .zero, lifetime: Duration = .seconds(10)) -> WarmPool<ScriptedUpstream> {
        WarmPool(lifetime: lifetime, worthwhile: worthwhile, isUsable: { _ in !factory.unusable }, makeStream: { _ in factory.make() })
    }

    private func dial(_ pool: WarmPool<ScriptedUpstream>) async throws -> ScriptedUpstream {
        try await pool.dial(Self.server, toHost: "example.com", port: 443,
                            limits: .init(connect: .milliseconds(200), handshake: .milliseconds(200)))
    }

    private func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    @Test("只连一次不预备;接着用才预备,下一次直接拿来用")
    func warmsUp() async throws {
        let factory = Factory(), pool = pool(factory)
        _ = try await dial(pool)
        try await Task.sleep(for: .milliseconds(30))
        #expect(factory.made.count == 1)
        _ = try await dial(pool)
        #expect(await wait { pool.spareCount == 1 })
        let used = try await dial(pool)
        #expect(used === factory.made[2])
    }

    @Test("代理就在本机(连得很快)时从不预备")
    func skipsNearby() async throws {
        let factory = Factory(), pool = pool(factory, worthwhile: .seconds(1))
        for _ in 0..<5 { _ = try await dial(pool) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(factory.made.count == 5)
    }

    @Test("最多预备 4 条")
    func caps() async throws {
        let factory = Factory(), pool = pool(factory)
        for _ in 0..<12 { _ = try await dial(pool) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(pool.spareCount == 4)
    }

    @Test("没用上的到期就关,不再补")
    func expires() async throws {
        let factory = Factory(), pool = pool(factory, lifetime: .milliseconds(150))
        _ = try await dial(pool)
        _ = try await dial(pool)
        #expect(await wait { pool.spareCount == 1 })
        #expect(await wait { pool.spareCount == 0 })
        #expect(await wait { factory.made[2].isClosed })
        try await Task.sleep(for: .milliseconds(50))
        #expect(factory.made.count == 3)
    }

    @Test("网络变了,预备的不能用:关掉,换新的")
    func unusable() async throws {
        let factory = Factory(), pool = pool(factory)
        _ = try await dial(pool)
        _ = try await dial(pool)
        #expect(await wait { pool.spareCount == 1 })
        factory.unusable = true
        let used = try await dial(pool)
        #expect(factory.made[2].isClosed)
        #expect(used === factory.made[3])
    }

    @Test("清空后全部关闭,正在预备的也不再放进来")
    func clears() async throws {
        let factory = Factory(), pool = pool(factory)
        for _ in 0..<3 { _ = try await dial(pool) }
        pool.removeAll()
        #expect(await wait { factory.made.count(where: \.isClosed) == factory.made.count - 3 })
        #expect(pool.spareCount == 0)
    }

    @Test("拒绝连接这类真正的失败原样报出,不重试")
    func refusedByTarget() async throws {
        let refused: [UInt8] = [5, 0, 5, 5, 0, 1, 0, 0, 0, 0, 0, 0]
        let factory = Factory { _ in refused }, pool = pool(factory)
        let error = await #expect(throws: DialError.self) { _ = try await dial(pool) }
        #expect(error?.failure.step == .proxyTarget)
        #expect(factory.made.count == 1)
        #expect(factory.made[0].isClosed)
    }
}

@Suite("SOCKS5 UDP 头:重用与切分")
struct SOCKS5UDPHeaderTests {
    @Test("头长度和完整解码一致", arguments: ["1.2.3.4", "2001:db8::1", "example.com"])
    func length(host: String) throws {
        let packet = Data(try SOCKS5UDPDatagram.encode(host: host, port: 53, payload: [7, 8, 9]))
        let length = try SOCKS5UDPDatagram.headerLength(packet)
        #expect(Array(packet.dropFirst(length)) == [7, 8, 9])
        #expect(Array(packet.prefix(length)) == (try SOCKS5UDPDatagram.header(host: host, port: 53)))
        // 切片的起点不是 0 时也要对。
        #expect(try SOCKS5UDPDatagram.headerLength((Data([1, 1]) + packet).dropFirst(2)) == length)
    }

    @Test("分片、截断、不认识的地址类型都拒绝")
    func malformed() {
        #expect(throws: SOCKS5UDPError.fragmentedUnsupported) { try SOCKS5UDPDatagram.headerLength(Data([0, 0, 1, 1, 0, 0, 0, 0, 0, 0])) }
        #expect(throws: SOCKS5UDPError.malformed) { try SOCKS5UDPDatagram.headerLength(Data([0, 0, 0, 3, 200, 1])) }
        #expect(throws: SOCKS5UDPError.unsupportedAddressType(9)) { try SOCKS5UDPDatagram.headerLength(Data([0, 0, 0, 9, 0, 0])) }
    }
}
