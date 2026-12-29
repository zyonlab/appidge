import IPCContract
import Testing
@testable import EngineKit

@Suite("只有第一跳是本机代理才可能绕圈")
struct LoopRouteTests {
    private let local = ProxyServerDTO(id: "l", host: "127.0.0.1", port: 9099, kind: .socks5)
    private let remote = ProxyServerDTO(id: "r", host: "203.0.113.5", port: 1080, kind: .socks5)

    @Test("本机代理算:单台、代理链的第一跳、故障转移和负载均衡里的任意一台")
    func localRoutes() {
        for route in [ResolvedRoute.single(local), .chain([local, remote]), .failover([remote, local]), .loadBalance([remote, local])] {
            #expect(LoopDetector.canLoop(rule: .proxied, route: route))
        }
    }

    @Test("拦截、直连、远程代理、本机代理在链的后面、没有代理都不算")
    func otherRoutes() {
        #expect(!LoopDetector.canLoop(rule: .block, route: .single(local)))
        #expect(!LoopDetector.canLoop(rule: .direct, route: .direct))
        for route in [ResolvedRoute.single(remote), .chain([remote, local]), .unavailable] {
            #expect(!LoopDetector.canLoop(rule: .proxied, route: route))
        }
    }
}
