/// 代理流量如何使用配置的上游:
/// - `.single`:用当前 active 那一台(现有行为,见 `AppState.activeProxyServerID`)。
/// - `.chain`:依次串起 client → ids[0] → ids[1] → ... → 目的地(每一跳 CONNECT 到下一跳)。
/// - `.failover`:按顺序试 ids,首个连上的用它;都连不上就失败。
/// - `.loadBalance`:每条连接从 ids 里轮询挑一台。
public enum ProxyRoutingMode: Sendable, Equatable, Codable {
    case single
    case chain([ProxyServerID])
    case failover([ProxyServerID])
    case loadBalance([ProxyServerID])
}

public extension AppState {
    /// 有启用的规则要走代理,却没有一台能用的代理:这些连接会全部连不上(不会改成直连)。
    /// 判定与扩展侧 `ProxyRouteResolver` 一致:模式里的代理都不存在时,才看当前选中的那台。
    var isProxyMissing: Bool {
        let chosen: [ProxyServerID] = switch proxyRoutingMode {
        case .single: []
        case .chain(let ids), .failover(let ids), .loadBalance(let ids): ids
        }
        guard !(chosen + [activeProxyServerID].compactMap(\.self)).contains(where: { proxyServers[$0] != nil }) else { return false }
        return rules.contains { rule in
            rule.isEnabled && rule.action == .proxied && rule.proxyServerID.flatMap { proxyServers[$0] } == nil
        }
    }
}
