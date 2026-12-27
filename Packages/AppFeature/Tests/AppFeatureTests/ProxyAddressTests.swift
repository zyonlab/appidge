import Testing
import Core
@testable import AppFeature

@Suite("粘贴代理地址") struct ProxyAddressTests {
    @Test("识别协议、账号、主机、端口") func full() throws {
        let address = try #require(ProxyAddress(parsing: "  socks5h://joe:p%40ss@10.0.0.8:1080/ \n"))
        #expect(address == ProxyAddress(kind: .socks5, host: "10.0.0.8", port: 1080, username: "joe", password: "p@ss"))
        #expect(ProxyAddress(parsing: "HTTP://proxy.example.com:8080")?.kind == .httpConnect)
        #expect(ProxyAddress(parsing: "socks5://[::1]:1080")?.host == "::1")
    }

    @Test("没写协议按 SOCKS5") func bare() {
        #expect(ProxyAddress(parsing: "127.0.0.1:7890") == ProxyAddress(kind: .socks5, host: "127.0.0.1", port: 7890))
    }

    @Test("缺端口、端口越界、不支持的协议都不认", arguments: [
        "", "socks5://127.0.0.1", "127.0.0.1:70000", "127.0.0.1:0", "https://a.com:443", "vmess://abc:1"
    ]) func rejects(_ text: String) {
        #expect(ProxyAddress(parsing: text) == nil)
    }
}
