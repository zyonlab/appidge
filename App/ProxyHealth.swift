import SwiftUI
import Core
import AppFeature

/// 代理的延迟与出口 IP,状态栏和代理页共用。只在打开代理页或用户点「重新检测」时测,没有定时探测。
@MainActor
@Observable
final class ProxyHealth {
    enum Latency: Equatable {
        case checking
        case reachable(milliseconds: Int)
        case unreachable
    }

    private(set) var latency: [ProxyServerID: Latency] = [:]
    /// 出口 IP 要经代理访问第三方(ipify),只在用户主动点时查。
    private(set) var exitIP: [ProxyServerID: String] = [:]

    func check(_ servers: [ProxyServer]) {
        for server in servers where latency[server.id] != .checking {
            latency[server.id] = .checking
            Task {
                let start = ContinuousClock.now
                let status = await ProxyChecker.check(host: server.host, port: server.port, using: NWConnectionProxyProbe())
                let milliseconds = Int((ContinuousClock.now - start) / .milliseconds(1))
                latency[server.id] = status == .reachable ? .reachable(milliseconds: max(1, milliseconds)) : .unreachable
            }
        }
    }

    func checkExitIP(_ servers: [ProxyServer]) {
        for server in servers {
            exitIP[server.id] = String(localized: "检测中…")
            Task {
                exitIP[server.id] = switch await ExitIPChecker.exitIP(via: server) {
                case .ip(let address): address
                case .failed(let reason): String(localized: "失败：\(reason)")
                }
            }
        }
    }

    /// 「42 ms」/「连不上」;没测过为 nil。
    func latencyText(_ id: ProxyServerID) -> String? {
        switch latency[id] {
        case .checking: String(localized: "检测中…")
        case .reachable(let milliseconds): "\(milliseconds) ms"
        case .unreachable: String(localized: "连不上")
        case nil: nil
        }
    }
}

extension AppState {
    /// 路由模式里的上游在前(按顺序),其余按 id。
    var orderedProxyServers: [ProxyServer] { proxyServers(leading: proxyRoutingMode.orderedServerIDs) }

    func proxyServers(leading first: [ProxyServerID]) -> [ProxyServer] {
        let members = first.compactMap { proxyServers[$0] }
        let ids = Set(members.map(\.id))
        return members + proxyServers.values.filter { !ids.contains($0.id) }.sorted { $0.id.value < $1.id.value }
    }

    /// 不指定上游的「走代理」规则会不会用到这台。
    func isDefaultUpstream(_ id: ProxyServerID) -> Bool {
        proxyRoutingMode == .single ? activeProxyServerID == id : proxyRoutingMode.orderedServerIDs.contains(id)
    }
}
