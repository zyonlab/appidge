import Foundation

/// 正在用的代理还通不通。两种断法:代理本身连不上(由探测告知);代理在运行、但经它出去的连接全都没回应
/// (多半是它的节点断了,光连端口查不出来,只能从真实连接看)。纯数据,探测与定时在 App 层。
public struct ProxyWatch: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case working
        /// 连不上的那几台。
        case down([ProxyServer])
        /// 代理连得上,但最近的目标全都没回应。
        case noWayOut
    }

    private struct Miss: Sendable, Equatable {
        let id: String
        let host: String
        let openedAt: Date
    }

    /// 至少这么多条、这么多个不同目标都没回应才下结论:个别网站挂了或被代理自己拦掉很常见。
    static let minimumMisses = 6, minimumHosts = 4
    static let window: TimeInterval = 120

    public private(set) var unreachable: Set<ProxyServerID> = []
    private var misses: [Miss] = []

    public init() {}

    /// 记下一批连接结果。返回 true = 有连接在代理这一步就断了,该马上核实代理还在不在。
    public mutating func record(_ entries: [ConnectionLogEntry]) -> Bool {
        var needsProbe = false
        for entry in entries where entry.rule == .proxied && entry.insight?.isUDP != true {
            if let first = misses.first, entry.bytesDown > 0, entry.openedAt > first.openedAt {
                // 断了之后新建的连接收到了数据:通的。更早的长连接留着旧字节数,不能算。
                misses = []
            } else if let step = entry.insight?.failure?.step, step == .proxyConnect || step == .proxyHandshake {
                needsProbe = true
            } else if Self.isMiss(entry), !misses.contains(where: { $0.id == entry.id }) {
                misses.append(Miss(id: entry.id, host: entry.displayHost, openedAt: entry.openedAt))
                if misses.count > 40 { misses.removeFirst() }
            }
        }
        return needsProbe
    }

    private static func isMiss(_ entry: ConnectionLogEntry) -> Bool {
        if entry.endedWithoutReply { return true }
        guard let failure = entry.insight?.failure, failure.step == .proxyTarget else { return false }
        // 代理明确拒绝多半是它自己的拦截规则,不代表出不去。
        return failure.cause != .rejected && failure.cause != .refused
    }

    public mutating func setReachable(_ isReachable: Bool, _ id: ProxyServerID) {
        if isReachable { unreachable.remove(id) } else { unreachable.insert(id) }
    }

    /// 换了代理或网络:之前的失败说明不了现在。
    public mutating func forgetMisses() { misses = [] }

    public func verdict(_ state: AppState, now: Date) -> Verdict {
        let routes = state.proxiesInUse
        guard !routes.isEmpty else { return .working }
        // 一组里全都连不上才算断:故障转移、负载均衡还有别的可走。
        let down = routes.filter { $0.allSatisfy { unreachable.contains($0) } }.flatMap(\.self)
        if !down.isEmpty {
            var seen = Set<ProxyServerID>()
            return .down(down.filter { seen.insert($0).inserted }.compactMap { state.proxyServers[$0] })
        }
        let recent = misses.filter { now.timeIntervalSince($0.openedAt) < Self.window }
        return recent.count >= Self.minimumMisses && Set(recent.map(\.host)).count >= Self.minimumHosts ? .noWayOut : .working
    }
}

public extension AppState {
    /// 启用中的规则真正会先连到的代理。每一组里有一台通就行。
    /// 代理链只看第一台:后面的要经前一台才到得了,从本机直接连不上是正常的。
    var proxiesInUse: [[ProxyServerID]] {
        let rules = rules.filter { $0.isEnabled && $0.action == .proxied }
        let named = rules.compactMap(\.proxyServerID).filter { proxyServers[$0] != nil }
        var routes = Set(named).sorted { $0.value < $1.value }.map { [$0] }
        guard rules.contains(where: { $0.proxyServerID.flatMap { proxyServers[$0] } == nil }) else { return routes }
        let chosen: [ProxyServerID] = switch proxyRoutingMode {
        case .single: []
        case .chain(let ids): Array(ids.filter { proxyServers[$0] != nil }.prefix(1))
        case .failover(let ids), .loadBalance(let ids): ids.filter { proxyServers[$0] != nil }
        }
        let fallback = chosen.isEmpty ? [activeProxyServerID].compactMap(\.self).filter { proxyServers[$0] != nil } : chosen
        if !fallback.isEmpty { routes.append(fallback) }
        return routes
    }
}
