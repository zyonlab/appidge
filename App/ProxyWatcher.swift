import Foundation
import Network
import Observation
import Core
import AppFeature

/// 盯着正在用的代理通不通,菜单栏图标、面板、状态栏据此变色(见 ``TakeoverSummary``)。
///
/// 主要靠事件,不靠勤快地轮询:有连接在代理这一步断了、换了网络或代理、打开面板时马上核实;
/// 平时只搭 ``EnvironmentSignals`` 那趟 30 秒对账,连一下端口就断开。断开期间每 10 秒看一次,好了立刻恢复。
/// 结论不变就不写,不会引起界面重画。
@MainActor
@Observable
final class ProxyWatcher {
    static let shared = ProxyWatcher()

    private(set) var verdict = ProxyWatch.Verdict.working
    @ObservationIgnored private var watch = ProxyWatch()
    @ObservationIgnored private weak var store: Store?
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    /// The outage that was logged, so its end can be logged too.
    @ObservationIgnored private var loggedOutage: String?
    @ObservationIgnored private let network = NWPathMonitor()

    /// 重复调用无副作用(主窗口每次打开都会走到)。
    func start(_ store: Store) {
        guard self.store == nil else { return }
        self.store = store
        network.pathUpdateHandler = { _ in
            Task { @MainActor in
                ProxyWatcher.shared.watch.forgetMisses()
                ProxyWatcher.shared.check()
            }
        }
        network.start(queue: .global(qos: .utility))
    }

    func note(_ action: Core.Action) {
        switch action {
        case .connectionEventsReceived(let entries):
            if watch.record(entries) { check() }
            conclude()
        case .setActiveProxyServer, .setProxyRoutingMode, .updateProxyServer, .removeProxyServer, .addProxyServer,
             .addMatchRule, .updateMatchRule, .importMatchRules, .removeMatchRule, .removeMatchRules, .setMatchRuleEnabled:
            watch.forgetMisses()
            conclude()
            check()
        default: break
        }
    }

    /// 连一下正在用的代理。已经在查就不重复。
    func check() {
        guard probe == nil, let store, !TakeoverStatus.shared.isStopped else { return }
        let servers = Set(store.state.proxiesInUse.flatMap(\.self)).compactMap { store.state.proxyServers[$0] }
        guard !servers.isEmpty else { return conclude() }
        probe = Task {
            await withTaskGroup(of: (ProxyServerID, Bool).self) { group in
                for server in servers { group.addTask { (server.id, await Self.isReachable(server)) } }
                for await (id, isReachable) in group { watch.setReachable(isReachable, id) }
            }
            probe = nil
            conclude()
        }
    }

    /// 一次没连上可能只是抖动,隔一秒再试一次才算数。
    private nonisolated static func isReachable(_ server: ProxyServer) async -> Bool {
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            if await ProxyChecker.check(host: server.host, port: server.port, using: NWConnectionProxyProbe()) == .reachable { return true }
        }
        return false
    }

    private func remind(_ verdict: ProxyWatch.Verdict, _ store: Store) {
        if store.state.isIncognito { Task { await Reminders.shared.deliverUnnamedProxyDown() } }
        let down = if case .down(let servers) = verdict { servers } else { [ProxyServer]() }
        let address = down.map { "\($0.host):\($0.port)" }.joined(separator: ", ")
        loggedOutage = address
        store.noteProxyDown(address)
    }

    private func conclude() {
        guard let store else { return }
        let latest = watch.verdict(store.state, now: Date())
        if verdict == .working, latest != .working, !TakeoverStatus.shared.isStopped { remind(latest, store) }
        if latest != verdict { verdict = latest }
        if latest == .working {
            if let address = loggedOutage { store.note(.proxyBack, address) }
            loggedOutage = nil
            recovery?.cancel()
            recovery = nil
        } else if recovery == nil {
            recovery = Task {
                while (try? await Task.sleep(for: .seconds(10))) != nil {
                    check()
                    conclude()
                }
            }
        }
    }
}
