import Foundation
import IPCContract
import Testing
@testable import EngineKit

/// 按脚本应答的上游。`close()` 会让挂起的 open/read 立刻报错,和 `NWConnection.cancel()` 一致。
final class ScriptedUpstream: DialableStream, @unchecked Sendable {
    enum Opening { case ready, refused, hangs }
    private let lock = NSLock()
    private let opening: Opening
    private var inbound: [UInt8]
    private var waiting: CheckedContinuation<Void, any Error>?
    private(set) var closeCount = 0

    init(_ opening: Opening = .ready, replies: [UInt8] = []) {
        self.opening = opening
        inbound = replies
    }

    var isClosed: Bool { lock.withLock { closeCount > 0 } }

    func open() async throws {
        switch opening {
        case .ready: return
        case .refused: throw POSIXError(.ECONNREFUSED)
        case .hangs: try await hang()
        }
    }

    func write(_ bytes: [UInt8]) async throws {}

    func read(exactly count: Int) async throws -> [UInt8] {
        let chunk: [UInt8]? = lock.withLock {
            guard inbound.count >= count else { return nil }
            defer { inbound.removeFirst(count) }
            return Array(inbound.prefix(count))
        }
        if let chunk { return chunk }
        try await hang()
        return []
    }

    func close() {
        let pending = lock.withLock {
            closeCount += 1
            defer { waiting = nil }
            return waiting
        }
        pending?.resume(throwing: CancellationError())
    }

    private func hang() async throws {
        try await withCheckedThrowingContinuation { continuation in
            let closed = lock.withLock {
                if closeCount == 0 { waiting = continuation }
                return closeCount > 0
            }
            if closed { continuation.resume(throwing: CancellationError()) }
        }
    }
}

@Suite("ProxyTunnel — 拨上游:限时、失败必关、说清坏在哪一步")
struct ProxyTunnelTests {
    private static let limits = ProxyTunnel.Limits(connect: .milliseconds(60), handshake: .milliseconds(60))
    private static let accepted: [UInt8] = [5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0]
    private static func server(_ port: UInt16, _ kind: ProxyKindDTO = .socks5) -> ProxyServerDTO {
        ProxyServerDTO(id: "p\(port)", host: "127.0.0.1", port: port, kind: kind)
    }

    private func failure(_ stream: ScriptedUpstream, _ kind: ProxyKindDTO = .socks5) async -> ConnectionFailureDTO? {
        do {
            try await ProxyTunnel.establish(
                through: Self.server(1, kind), toHost: "example.com", port: 443, over: stream, limits: Self.limits
            )
            return nil
        } catch {
            return (error as? DialError)?.failure
        }
    }

    @Test("握手成功不关连接")
    func success() async {
        let stream = ScriptedUpstream(replies: Self.accepted)
        #expect(await failure(stream) == nil)
        #expect(!stream.isClosed)
    }

    @Test("代理没开:报「连代理 · 被拒绝」并关闭")
    func refused() async {
        let stream = ScriptedUpstream(.refused)
        #expect(await failure(stream) == ConnectionFailureDTO(step: .proxyConnect, cause: .refused, at: "127.0.0.1:1"))
        #expect(stream.isClosed)
    }

    @Test("连代理一直没结果:到时报超时并关闭")
    func connectTimesOut() async {
        let stream = ScriptedUpstream(.hangs)
        #expect(await failure(stream) == ConnectionFailureDTO(step: .proxyConnect, cause: .timeout, at: "127.0.0.1:1"))
        #expect(stream.isClosed)
    }

    @Test("代理接了连接却不应答:握手超时;应答过问候再没下文:是它连目标超时")
    func handshakeTimesOut() async {
        #expect(await failure(ScriptedUpstream())?.step == .proxyHandshake)
        let later = ScriptedUpstream(replies: [5, 0])
        let result = await failure(later)
        #expect(result?.step == .proxyTarget)
        #expect(result?.cause == .timeout)
        #expect(later.isClosed)
    }

    @Test("代理说连不到目标 / 要认证,分别归到目标和握手,并关闭连接")
    func rejections() async {
        let target = ScriptedUpstream(replies: [5, 0, 5, 5, 0, 1, 0, 0, 0, 0, 0, 0])
        let refusal = await failure(target)
        #expect(refusal?.step == .proxyTarget)
        #expect(refusal?.cause == .refused)
        #expect(target.isClosed)
        let auth = await failure(ScriptedUpstream(replies: [5, 2]))
        #expect(auth?.step == .proxyHandshake)
        #expect(auth?.cause == .authentication)
        let http = await failure(ScriptedUpstream(replies: Array("HTTP/1.1 502 Bad Gateway\r\n\r\n".utf8)), .httpConnect)
        #expect(http?.step == .proxyTarget)
        #expect(http?.cause == .rejected)
    }

    @Test("第一台没开或不应答时,故障转移真的换到下一台")
    func failoverMovesOn() async throws {
        for broken in [ScriptedUpstream.Opening.refused, .hangs] {
            let used = try await FailoverConnector.connect(proxies: [Self.server(1), Self.server(2)]) { server in
                let stream = server.port == 1 ? ScriptedUpstream(broken) : ScriptedUpstream(replies: Self.accepted)
                try await ProxyTunnel.establish(through: server, toHost: "example.com", port: 443, over: stream, limits: Self.limits)
                return server.port
            }
            #expect(used == 2)
        }
    }

    @Test("代理链:第二跳失败时指明是第二台,并关掉整条链")
    func chain() async {
        let stream = ScriptedUpstream(replies: Self.accepted + [5, 0xFF])
        do {
            _ = try await ProxyTunnel.establishChain(
                [Self.server(1), Self.server(2)], toHost: "example.com", port: 443, limits: Self.limits
            ) { _ in stream }
            Issue.record("should fail")
        } catch {
            let failure = (error as? DialError)?.failure
            #expect(failure?.at == "127.0.0.1:2")
            #expect(failure?.cause == .authentication)
        }
        #expect(stream.isClosed)
    }

    @Test("没有可用的代理:明确报出来")
    func noUsableProxy() {
        let failure = FailureClassifier.classify(ProxyStrategyError.noProxies, step: .proxyConnect)
        #expect(failure.step == .proxyConnect)
        #expect(failure.cause == .noProxy)
    }

    @Test("被系统送进代理的直连:算目标不通,不算连上")
    func detouredDirectConnectionIsUnreachable() {
        let failure = FailureClassifier.classify(NWConnectionByteStreamError.detoured(via: "127.0.0.1:9098"), step: .directConnect)
        #expect(failure.step == .directConnect)
        #expect(failure.cause == .unreachable)
    }

    @Test("直连也限时,失败归到「直连」这一步")
    func direct() async {
        let stream = ScriptedUpstream(.hangs)
        do {
            try await ProxyTunnel.connectDirect(stream, limit: .milliseconds(50))
            Issue.record("should fail")
        } catch {
            #expect((error as? DialError)?.failure == ConnectionFailureDTO(step: .directConnect, cause: .timeout))
        }
        #expect(stream.isClosed)
    }
}
