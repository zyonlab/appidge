import Foundation
import Testing
@testable import Core

@Suite("代理通不通")
struct ProxyWatchTests {
    private let now = Date(timeIntervalSince1970: 10_000)
    private let a = ProxyServerID("a"), b = ProxyServerID("b")

    private func state(_ mode: ProxyRoutingMode = .single, ruleServer: ProxyServerID? = nil, action: ProxyRule = .proxied) -> AppState {
        var state = AppState()
        for id in [a, b] { state.proxyServers[id] = ProxyServer(id: id, host: id.value, port: 1, kind: .socks5) }
        state.activeProxyServerID = a
        state.proxyRoutingMode = mode
        state.rules = [ProxyMatchRule(id: RuleID("r"), appPattern: "*", hostPattern: "*", portRange: nil, action: action, proxyServerID: ruleServer)]
        return state
    }

    private func entry(
        _ id: Int, host: String? = nil, down: Int64 = 0, ago: TimeInterval = 10, failure: ConnectionFailure? = nil, isUDP: Bool = false
    ) -> ConnectionLogEntry {
        var insight = ConnectionInsight(isUDP: isUDP)
        insight.failure = failure
        return ConnectionLogEntry(
            id: "\(id)", processID: ProcessID("p"), host: host ?? "h\(id)", port: 443, rule: .proxied, proxyKind: .socks5,
            phase: failure == nil ? .closed : .failed, bytesUp: 100, bytesDown: down, openedAt: now.addingTimeInterval(-ago), insight: insight
        )
    }

    private func isDown(_ verdict: ProxyWatch.Verdict) -> Bool { if case .down = verdict { true } else { false } }

    @Test("正在用的那台连不上 → 断了;没在用的、没有规则走代理的不管")
    func down() {
        var watch = ProxyWatch()
        watch.setReachable(false, b)
        #expect(watch.verdict(state(), now: now) == .working)
        #expect(isDown(watch.verdict(state(ruleServer: b), now: now)))
        watch.setReachable(false, a)
        #expect(isDown(watch.verdict(state(), now: now)))
        #expect(watch.verdict(state(action: .direct), now: now) == .working)
        watch.setReachable(true, a)
        #expect(watch.verdict(state(), now: now) == .working)
    }

    @Test("故障转移与负载均衡全断才算;代理链只看第一台")
    func groups() {
        var watch = ProxyWatch()
        watch.setReachable(false, b)
        for mode in [ProxyRoutingMode.failover([a, b]), .loadBalance([a, b]), .chain([a, b])] {
            #expect(watch.verdict(state(mode), now: now) == .working)
        }
        #expect(isDown(watch.verdict(state(.chain([b, a])), now: now)))
        watch.setReachable(false, a)
        #expect(isDown(watch.verdict(state(.failover([a, b])), now: now)))
    }

    @Test("在代理这一步断的要马上核实")
    func needsProbe() {
        var watch = ProxyWatch()
        let atProxy = watch.record([entry(1, failure: ConnectionFailure(step: .proxyConnect, cause: .refused))])
        let beyondProxy = watch.record([entry(2, failure: ConnectionFailure(step: .proxyTarget, cause: .timeout))])
        let fine = watch.record([entry(3, down: 5)])
        #expect(atProxy && !beyondProxy && !fine)
    }

    @Test("许多不同目标都没回应 → 出不去;断了之后新建的连接有回应就清掉,过一阵也清掉")
    func noWayOut() {
        var watch = ProxyWatch()
        _ = watch.record((0..<5).map { entry($0) })
        #expect(watch.verdict(state(), now: now) == .working)
        _ = watch.record([entry(5)])
        #expect(watch.verdict(state(), now: now) == .noWayOut)
        _ = watch.record([entry(90, down: 9, ago: 500)]) // 早先的长连接结束,不说明现在通
        #expect(watch.verdict(state(), now: now) == .noWayOut)
        #expect(watch.verdict(state(), now: now.addingTimeInterval(300)) == .working)
        _ = watch.record([entry(91, down: 9, ago: 1)])
        #expect(watch.verdict(state(), now: now) == .working)
    }

    @Test("同一个网站反复失败、同一条连接重复上报、被代理拒绝、UDP 都不算出不去")
    func noFalseAlarm() {
        var watch = ProxyWatch()
        _ = watch.record((0..<20).map { entry($0, host: "same") })
        _ = watch.record((0..<20).map { _ in entry(50) })
        _ = watch.record((100..<120).map { entry($0, failure: ConnectionFailure(step: .proxyTarget, cause: .rejected)) })
        _ = watch.record((200..<220).map { entry($0, isUDP: true) })
        #expect(watch.verdict(state(), now: now) == .working)
    }
}
