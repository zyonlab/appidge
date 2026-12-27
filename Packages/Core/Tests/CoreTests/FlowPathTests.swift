import Foundation
import Testing
@testable import Core

private func entry(
    _ id: String = "1", app: String = "app", host: String = "a.com", port: UInt16 = 443, rule: ProxyRule = .direct,
    phase: ConnectionPhase = .closed, up: Int64 = 10, down: Int64 = 10, at seconds: TimeInterval = 100, upstream: String? = nil,
    _ change: (inout ConnectionInsight) -> Void = { _ in }
) -> ConnectionLogEntry {
    var insight = ConnectionInsight()
    change(&insight)
    return ConnectionLogEntry(
        id: id, processID: ProcessID(app), host: host, port: port, rule: rule, proxyKind: nil, phase: phase,
        bytesUp: up, bytesDown: down, openedAt: Date(timeIntervalSince1970: seconds), upstreamLabel: upstream, insight: insight
    )
}

private func failure(_ step: ConnectionFailure.Step, _ cause: ConnectionFailure.Cause = .timeout) -> ConnectionFailure {
    ConnectionFailure(step: step, cause: cause, at: "p:1")
}

@Suite("流量过程 — 断在哪一站")
struct FlowPathTests {
    @Test("直连被带进系统代理:那一站标断,目标到没到说不准")
    func detour() {
        let path = entry(port: 80) { $0.detour = "127.0.0.1:9098"; $0.httpStatus = 400 }.flowPath
        #expect(path.map(\.state) == [.passed, .passed, .broken, .unknown])
        #expect(path[2].kind == .detour("127.0.0.1:9098"))
        #expect(entry { $0.detour = "x" }.flowPath.last?.state == .passed)
    }

    @Test("规则要走代理却没有可用的代理:断在规则这一站,没出过门")
    func noUsableProxy() {
        let path = entry(rule: .proxied, phase: .failed, down: 0) {
            $0.failure = ConnectionFailure(step: .proxyConnect, cause: .noProxy)
        }.flowPath
        #expect(path.map(\.kind) == [.app, .decision, .target])
        #expect(path.map(\.state) == [.passed, .broken, .unreached])
    }

    @Test("有规则要走代理,却一台可用的都没有 → 要提醒;规则自己指定了代理或没有这类规则就不用")
    func missingProxy() {
        let server = ProxyServer(id: ProxyServerID("a"), host: "h", port: 1, kind: .socks5)
        func rule(_ action: ProxyRule, to id: ProxyServerID? = nil, isEnabled: Bool = true) -> ProxyMatchRule {
            ProxyMatchRule(id: RuleID("r"), appPattern: "*", hostPattern: "*", portRange: nil, action: action, proxyServerID: id, isEnabled: isEnabled)
        }
        var state = AppState()
        #expect(!state.isProxyMissing)
        state.rules = [rule(.proxied)]
        #expect(state.isProxyMissing)
        state.proxyServers[server.id] = server
        #expect(state.isProxyMissing)
        state.proxyRoutingMode = .failover([server.id])
        #expect(!state.isProxyMissing)
        state.proxyRoutingMode = .single
        state.activeProxyServerID = server.id
        #expect(!state.isProxyMissing)
        state.activeProxyServerID = nil
        for harmless in [rule(.proxied, to: server.id), rule(.direct), rule(.proxied, isEnabled: false)] {
            state.rules = [harmless]
            #expect(!state.isProxyMissing)
        }
    }

    @Test("代理没回应 → 断在代理;代理连不到目标 → 断在目标")
    func proxyFailures() {
        let dead = entry(rule: .proxied, phase: .failed, down: 0) { $0.failure = failure(.proxyConnect) }.flowPath
        #expect(dead.map(\.state) == [.passed, .passed, .broken, .unreached])
        #expect(dead[2].kind == .proxy("p:1"))
        let far = entry(rule: .proxied, phase: .failed, down: 0, upstream: "p:1") { $0.failure = failure(.proxyTarget) }.flowPath
        #expect(far.map(\.state) == [.passed, .passed, .passed, .broken])
    }

    @Test("拦截、放行、正常、连接中、无响应")
    func others() {
        #expect(entry(rule: .block).flowPath.map(\.state) == [.passed, .stopped, .unreached])
        #expect(entry(rule: .observe).flowPath.map(\.state) == [.passed, .passed, .passed])
        #expect(entry().flowPath.map(\.state) == [.passed, .passed, .passed])
        #expect(entry(rule: .proxied, phase: .connecting, upstream: "p:1").flowPath.map(\.state) == [.passed, .passed, .pending, .pending])
        #expect(entry(rule: .proxied, down: 0, upstream: "p:1").flowPath.last?.state == .unknown)
    }

    @Test("连得快、回得慢才算慢在对方")
    func slow() {
        #expect(entry { $0.connectMillis = 40; $0.firstByteMillis = 2100 }.isSlowToReply)
        #expect(!entry { $0.connectMillis = 900; $0.firstByteMillis = 2100 }.isSlowToReply)
        #expect(!entry { $0.connectMillis = 40; $0.firstByteMillis = 300 }.isSlowToReply)
    }
}

@Suite("应用的目标 — 汇总与问题归组")
struct AppDestinationTests {
    private let epoch = Date(timeIntervalSince1970: 0)

    @Test("同一目标合成一条;只看最近一次,后来连上了就不算问题")
    func latestWins() {
        let bad = entry("1", phase: .failed, down: 0, at: 1), good = entry("2", down: 5, at: 2)
        let list = AppDestination.list(for: ProcessID("app"), in: [good, bad], since: epoch)
        #expect(list.count == 1 && list[0].count == 2 && list[0].latest.id == "2" && list[0].bytesDown == 5)
        #expect(AppDestination.problemCounts(in: [bad, good], since: epoch).isEmpty)
        #expect(AppDestination.problemCounts(in: [bad], since: epoch) == [ProcessID("app"): 1])
        #expect(AppDestination.problemCounts(in: [bad], since: Date(timeIntervalSince1970: 50)).isEmpty)
    }

    @Test("按规则拦截、收到数据后才断开的不算问题")
    func notProblems() {
        #expect(entry(rule: .block, phase: .failed, down: 0).problem == nil)
        #expect(entry(phase: .failed, down: 9) { $0.failure = failure(.transfer) }.problem == nil)
        #expect(entry(phase: .failed, down: 0) { $0.failure = failure(.transfer) }.problem != nil)
        #expect(entry().problem == nil)
    }

    @Test("有问题的排前面,原因相同的归一组")
    func groups() {
        let log = [
            entry("1", host: "ok.com", at: 9),
            entry("2", host: "a.com") { $0.detour = "p" }, entry("3", host: "b.com") { $0.detour = "p" },
            entry("4", host: "c.com", phase: .failed, at: 200) { $0.failure = failure(.directConnect) }
        ]
        let list = AppDestination.list(for: ProcessID("app"), in: log, since: epoch)
        #expect(list.map(\.latest.host) == ["c.com", "a.com", "b.com", "ok.com"])
        #expect(AppDestination.problemGroups(list).map { $0.map(\.latest.host) } == [["a.com", "b.com"], ["c.com"]])
    }
}

@Suite("排查这个应用")
struct AppCheckTests {
    private let start = Date(timeIntervalSince1970: 50)
    private let good = RouteTrial(replied: true, httpStatus: 200)
    private let bad = RouteTrial(failure: failure(.directConnect))

    private func finished(_ log: [ConnectionLogEntry]) -> (AppState, [Effect]) {
        var state = AppState()
        state.connectionLog = log
        state = Reducer.reduce(state, .startAppCheck(ProcessID("app"), now: start)).0
        return Reducer.reduce(state, .finishAppCheck)
    }

    @Test("只对比记录期间没连成的;错误码也算;UDP 不比")
    func picks() {
        let (state, effects) = finished([
            entry("old", host: "old.com", phase: .failed, at: 1), entry("ok", host: "ok.com"),
            entry("bad", host: "1.2.3.4", phase: .failed) { $0.serverName = "bad.com" },
            entry("http", host: "http.com", port: 80) { $0.httpStatus = 403 },
            entry("udp", host: "udp.com", phase: .failed) { $0.isUDP = true },
            entry("no", host: "ads.com", rule: .block), entry("x", app: "other", host: "x.com", phase: .failed)
        ])
        let checks = state.appCheck?.checks ?? []
        #expect(Set(checks.map(\.displayHost)) == ["bad.com", "http.com"])
        #expect(effects == [.checkRoutes(checks)])
        #expect(state.appCheck?.phase == .comparing && state.appCheck?.blockedHosts == ["ads.com"] && state.appCheck?.destinationCount == 5)
    }

    @Test("没有失败的就直接结束;没录到和都正常要分得开")
    func nothingWrong() {
        #expect(finished([]).0.appCheck?.phase == .done && finished([]).0.appCheck?.destinationCount == 0)
        let (state, effects) = finished([entry()])
        #expect(state.appCheck?.phase == .done && state.appCheck?.destinationCount == 1 && effects.isEmpty)
    }

    @Test("结果到齐才结束;超时只认这一次排查")
    func completes() {
        var state = finished([entry("1", host: "a.com", phase: .failed), entry("2", host: "b.com", phase: .failed)]).0
        state = Reducer.reduce(state, .routeCheckReceived(id: "1", direct: bad, proxied: good)).0
        #expect(state.appCheck?.phase == .comparing)
        #expect(Reducer.reduce(state, .appCheckTimedOut(startedAt: Date())).0.appCheck?.phase == .comparing)
        #expect(Reducer.reduce(state, .appCheckTimedOut(startedAt: start)).0.appCheck?.phase == .done)
        state = Reducer.reduce(state, .routeCheckReceived(id: "2", direct: bad, proxied: good)).0
        #expect(state.appCheck?.phase == .done && state.appCheck?.conclusion == .proxyIsBetter)
    }

    @Test("结论")
    func conclusions() {
        func conclude(_ results: (RouteTrial?, RouteTrial?)...) -> RouteConclusion {
            var check = AppCheck(processID: ProcessID("app"), startedAt: start)
            check.checks = results.map { result in
                var one = RouteCheck(id: "1", host: "a", port: 1)
                (one.direct, one.proxied) = result
                return one
            }
            return check.conclusion
        }
        #expect(conclude((good, bad)) == .directIsBetter)
        #expect(conclude((RouteTrial(httpStatus: 403), good)) == .proxyIsBetter)
        #expect(conclude((good, good)) == .bothWork)
        #expect(conclude((bad, bad)) == .neitherWorks)
        #expect(conclude((good, bad), (bad, good)) == .mixed)
        #expect(conclude((good, nil)) == .bothWork)
        #expect(conclude((bad, nil)) == .neitherWorks)
        #expect(conclude((nil, nil)) == .noAnswer)
    }
}
