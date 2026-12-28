import Core
import Foundation
import Testing
@testable import AppFeature

@Suite("固定的排查流程") struct AgentDiagnosisTests {
    private func entry(_ rule: ProxyRule, host: String = "a.com", failed: Bool = true, status: Int? = nil, isUDP: Bool = false) -> ConnectionLogEntry {
        var insight = ConnectionInsight(isUDP: isUDP)
        insight.httpStatus = status
        if failed { insight.failure = ConnectionFailure(step: .transfer, cause: .reset) }
        return ConnectionLogEntry(id: "1", processID: ProcessID("a"), host: host, port: 443, rule: rule, proxyKind: nil, phase: failed ? .failed : .closed,
                                  bytesUp: 1, bytesDown: failed ? 0 : 1, openedAt: Date(), insight: insight)
    }

    private func trial(_ step: ConnectionFailure.Step, _ cause: ConnectionFailure.Cause = .timeout) -> RouteTrial {
        RouteTrial(failure: ConnectionFailure(step: step, cause: cause))
    }

    @Test("试连之前:先本机网络,再 appidge,再看规则") func before() {
        func verdict(_ entry: ConnectionLogEntry, _ network: LocalNetwork = LocalNetwork(), isReady: Bool = true) -> AgentDiagnosis.Verdict? {
            AgentDiagnosis.beforeTrial(entry, network: network, isReady: isReady)?.verdict
        }
        #expect(verdict(entry(.proxied), LocalNetwork(isOnline: false), isReady: false) == .networkDown)
        #expect(verdict(entry(.proxied), isReady: false) == .appidgeNotReady)
        #expect(verdict(entry(.direct, host: "2a00::1"), LocalNetwork(hasIPv6: false)) == .noIPv6)
        #expect(verdict(entry(.proxied, host: "2a00::1"), LocalNetwork(hasIPv6: false)) == nil)
        #expect(verdict(entry(.block)) == .blockedByRule)
        #expect(verdict(entry(.observe)) == .notHandled)
        #expect(verdict(entry(.direct, isUDP: true)) == .udpNotTestable)
    }

    @Test("走代理的:断在哪一步就停在哪一步,DNS 不在本机查") func proxied() {
        let cases: [(RouteTrial, AgentDiagnosis.Verdict, AgentDiagnosis.Step)] = [ // swiftlint:disable:this large_tuple
            (trial(.proxyConnect, .refused), .proxyUnreachable, .proxy), (trial(.proxyHandshake, .authentication), .proxyRefused, .proxy),
            (trial(.directConnect, .noProxy), .noProxy, .proxy), (trial(.proxyTarget), .proxyCannotReachTarget, .target),
            (trial(.transfer), .proxyCannotReachTarget, .target), (RouteTrial(replied: true), .worksNow, .app)
        ]
        for (trial, verdict, step) in cases {
            let result = AgentDiagnosis.afterTrial(entry(.proxied), .init(rule: .proxied, trial: trial))
            #expect(result.verdict == verdict && result.steps[step] == .failed && result.steps[.dns] == .skipped)
            #expect(!result.supportsProxyRule)
            // 失败之后的步骤都不该有结果。
            let later = AgentDiagnosis.Step.allCases.drop { $0 != step }.dropFirst()
            #expect(later.allSatisfy { result.steps[$0] == nil })
        }
    }

    @Test("直连的:只有代理真的收到回复才建议走代理") func direct() {
        func result(_ trial: RouteTrial, _ proxied: RouteTrial? = nil) -> AgentDiagnosis {
            AgentDiagnosis.afterTrial(entry(.direct), .init(rule: .direct, trial: trial, proxied: proxied))
        }
        #expect(result(trial(.directConnect, .dns)).verdict == .dnsFailed)
        #expect(result(trial(.directConnect), RouteTrial(replied: true)).supportsProxyRule)
        #expect(result(trial(.directConnect), RouteTrial(replied: false)).verdict == .targetUnreachable)
        #expect(result(trial(.directConnect), trial(.proxyTarget)).verdict == .targetUnreachable)
    }

    @Test("没问题的不硬找问题;规则变成直连时不试") func rest() {
        func verdict(_ entry: ConnectionLogEntry, _ result: TargetCheck.Result?) -> AgentDiagnosis.Verdict { AgentDiagnosis.afterTrial(entry, result).verdict }
        let good = TargetCheck.Result(rule: .proxied, trial: RouteTrial(replied: true))
        #expect(verdict(entry(.proxied, failed: false), good) == .healthy)
        #expect(verdict(entry(.proxied, failed: false, status: 400), good) == .serverRefused)
        #expect(verdict(entry(.proxied, failed: false), .init(rule: .proxied, trial: RouteTrial())) == .connectedOnly)
        #expect(verdict(entry(.proxied), .init(rule: .direct, trial: nil)) == .ruleNowDirect)
        #expect(verdict(entry(.proxied), nil) == .noAnswer)
        var silent = entry(.proxied, failed: false)
        silent.bytesDown = 0
        let accepted = AgentDiagnosis.afterTrial(silent, .init(rule: .proxied, trial: RouteTrial()))
        #expect(accepted.verdict == .proxyCannotReachTarget && accepted.steps[.target] == .failed)
        #expect(AgentDiagnosis.afterTrial(entry(.proxied, failed: false), .init(rule: .proxied, trial: RouteTrial())).steps[.target] == nil)
    }
}
