import Foundation
import Network
import EngineKit
import IPCContract

/// 「怎么拨一条路由」——从 ``ProxyExtensionProvider`` 里拆出来的无状态拨号逻辑:给定一条
/// 已解析的 ``ResolvedRoute`` 和目标,返回**已就绪、可直接 pump 的 `NWConnection`**。
///
/// 独立成型的理由:provider 那个类专注 NE flow 生命周期(接管/计量/事件),而"单台/链/
/// 故障转移/负载均衡各自怎么建隧道"是另一件事,纯 async 函数、零 provider 状态,放这里既让
/// provider 瘦下来,也让这段逻辑读起来是一条清晰的"路由 → 连接"管线。
enum ProxyDialer {

    /// 按路由种类建立到目标的连接。`.direct` 用 `directEndpoint` 直连;其余按各自策略拨上游。
    /// 返回:已就绪连接 + **本次实际用的那台上游**(供活动栏如实显示走了哪台;负载均衡/单台会带出,
    /// 故障转移带出赢家;链是多跳,返回 nil,由调用方保留模式标签)。
    static func open(
        route: ResolvedRoute,
        to target: ProxyTarget,
        directEndpoint: Network.NWEndpoint,
        roundRobin: RoundRobinSelector
    ) async throws -> (connection: NWConnection, usedServer: ProxyServerDTO?) {
        switch route {
        case .direct:
            return (try await openDirect(to: directEndpoint), nil)
        case .single(let server):
            return (try await openSingleTunnel(to: target, via: server), server)
        case .failover(let servers):
            // 按序尝试,首个握手成功的胜出;全失败抛最后一个错。后面还有候选时用更短的限时,早点换。
            return try await FailoverConnector.connect(proxies: servers) { server in
                let limits: ProxyTunnel.Limits = server.id == servers.last?.id ? .standard : .hasFallback
                return (try await openSingleTunnel(to: target, via: server, limits: limits), server)
            }
        case .loadBalance(let servers):
            let index = await roundRobin.next(count: servers.count) ?? 0
            let picked = servers[index]
            return (try await openSingleTunnel(to: target, via: picked), picked)
        case .chain(let servers):
            let stream = try await ProxyTunnel.establishChain(servers, toHost: target.host, port: target.port) {
                NWConnectionByteStream(proxyServer: $0)
            }
            return (stream.tunnelConnection, nil)   // 链是多跳,保留 beginFlow 预算的「链 · A→B」标签
        }
    }

    /// 拨一台上游 + 按其协议做隧道握手(限时、失败必关,见 ``ProxyTunnel``)。
    private static func openSingleTunnel(
        to target: ProxyTarget, via server: ProxyServerDTO, limits: ProxyTunnel.Limits = .standard
    ) async throws -> NWConnection {
        let stream = NWConnectionByteStream(proxyServer: server)
        try await ProxyTunnel.establish(through: server, toHost: target.host, port: target.port, over: stream, limits: limits)
        return stream.tunnelConnection
    }

    /// 直连目的地并挂起到 `.ready`(或失败)。返回时连接已可读写。
    ///
    /// **必须显式清空这条连接的代理配置**——绝不能让它默认继承系统级 HTTP/SOCKS 代理(比如
    /// yunti):那正是 5a7ad53 那次 CPU 死转事故的根因(我们自建的直连 `NWConnection` 被
    /// Network.framework 自己的系统代理解析递归绕死,provider 100% CPU 被系统杀)。现在
    /// `.direct` 规则也会走这条路径(``TCPFlowDecision/handle(_:)`` 不再排除 `.direct`),
    /// 所以这里的"直连"必须是真正意义上不经过任何代理的直连,用 `NWParameters.PrivacyContext`
    /// 显式把 `proxyConfigurations` 清空(macOS 14+ API,部署目标已是 15.0)。
    static func openDirect(to endpoint: Network.NWEndpoint) async throws -> NWConnection {
        let parameters = NWParameters.tcp
        let privacyContext = NWParameters.PrivacyContext(description: "appidge.directDial")
        privacyContext.proxyConfigurations = []
        parameters.setPrivacyContext(privacyContext)
        let stream = NWConnectionByteStream(connection: NWConnection(to: endpoint, using: parameters))
        try await ProxyTunnel.connectDirect(stream)
        return stream.tunnelConnection
    }

    /// 连接日志里展示的代理协议:取解析后路由第一跳的 kind(直连记 nil)。多台模式取首台 kind
    /// 作代表(负载均衡的实际选台逐连接轮转,这里是近似的展示提示)。
    static func representativeKind(
        rule: ProxyRuleDTO, config: ProxyConfigMessage?, mode: ProxyRoutingModeDTO
    ) -> ProxyKindDTO? {
        guard rule == .proxied else { return nil }
        let route = ProxyRouteResolver.resolve(
            mode: mode, servers: config?.servers ?? [], activeServerID: config?.activeServerID
        )
        switch route {
        case .direct: return nil
        case .single(let server): return server.kind
        case .chain(let servers), .failover(let servers), .loadBalance(let servers): return servers.first?.kind
        }
    }

    static func hostPort(from endpoint: Network.NWEndpoint) -> (host: String, port: UInt16)? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let hostString: String
        switch host {
        case .name(let name, _): hostString = name
        case .ipv4(let address): hostString = "\(address)"
        case .ipv6(let address): hostString = "\(address)"
        @unknown default: return nil
        }
        return (hostString, port.rawValue)
    }
}
