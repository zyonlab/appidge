import Core
import Testing
@testable import AppFeature

@Suite("LocalProxyScan — 首次引导里自动找出本机已在跑的代理")
struct LocalProxyScanTests {
    private struct Probe: LocalProxyProbing {
        var replies: [UInt16: [UInt8]] = [:]
        func reply(to greeting: [UInt8], port: UInt16) async -> [UInt8]? { replies[port] }
    }

    @Test("应答 SOCKS5 问候的常用端口才算代理,按常用程度排序")
    func findsSOCKS5() async {
        let found = await LocalProxyScan.find(
            systemProxy: .none, using: Probe(replies: [1080: [5, 0], 7890: [5, 0], 7891: Array("HTTP/1.1 400".utf8), 2080: []])
        )
        #expect(found.map(\.port) == [7890, 1080])
        #expect(found.allSatisfy { $0.kind == .socks5 && $0.host == "127.0.0.1" })
    }

    @Test("要求认证(05 FF / 05 02)也是 SOCKS5")
    func authenticationStillCounts() async {
        let found = await LocalProxyScan.find(systemProxy: .none, using: Probe(replies: [1080: [5, 0xFF]]))
        #expect(found.map(\.port) == [1080])
    }

    @Test("系统代理里的地址排最前;同一端口已探到 SOCKS5 就不重复列 HTTP")
    func includesSystemProxy() async {
        let found = await LocalProxyScan.find(
            systemProxy: .manual(summary: "HTTPS 10.0.0.2:8080 · HTTP 127.0.0.1:7890 · SOCKS 127.0.0.1:7890"),
            using: Probe(replies: [7890: [5, 0]])
        )
        #expect(found == [
            LocalProxyScan.Found(kind: .httpConnect, host: "10.0.0.2", port: 8080),
            LocalProxyScan.Found(kind: .socks5, host: "127.0.0.1", port: 7890)
        ])
    }

    @Test("PAC 或缺端口的系统代理忽略,什么都没有就是空")
    func ignoresUnusable() async {
        #expect(await LocalProxyScan.find(systemProxy: .pac(url: "http://x/p.pac"), using: Probe()).isEmpty)
        #expect(await LocalProxyScan.find(systemProxy: .manual(summary: "HTTP example.com"), using: Probe()).isEmpty)
    }
}
