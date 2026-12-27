import Testing
@testable import Core

@Suite("诊断页的检查项") struct HealthCheckTests {
    private func state(_ change: (inout AppState) -> Void = { _ in }) -> AppState {
        var state = AppState(hasCompletedOnboarding: true, extensionActivation: .active, licensePhase: .licensed)
        change(&state)
        return state
    }

    private func failing(_ state: AppState, isStopped: Bool = false) -> [HealthCheck] {
        state.healthChecks(isStopped: isStopped).filter { !$0.isPassing }.map(\.check)
    }

    @Test("都正常时全部通过") func healthy() {
        #expect(failing(state()).isEmpty)
        #expect(state().healthChecks(isStopped: false).map(\.check) == HealthCheck.allCases)
    }

    @Test("扩展没跑时只报根因") func extensionDown() {
        for activation in [ExtensionActivation.inactive, .disabled, .needsApproval, .failed(reason: "x")] {
            let checks = state { $0.extensionActivation = activation; $0.isXPCChannelReachable = false }.healthChecks(isStopped: false)
            #expect(checks.map(\.check) == [.extensionEnabled])
            #expect(checks.allSatisfy { !$0.isPassing })
        }
    }

    @Test("每种故障只点亮对应那一项") func eachFailure() {
        #expect(failing(state(), isStopped: true) == [.takingOver])
        #expect(failing(state { $0.isEngineHealthy = false }) == [.takingOver])
        #expect(failing(state { $0.isXPCChannelReachable = false }) == [.channel])
        #expect(failing(state { $0.configFingerprintMismatchStreak = 1 }) == [.rulesDelivered])
        #expect(failing(state { ($0.runningExtensionVersion, $0.bundledExtensionVersion) = ("88", "89") }) == [.extensionCurrent])
        #expect(failing(state { $0.proxyEnvironment = ProxyEnvironment(routedTunnelInterfaces: ["utun6"]) }) == [.noOtherTunnel])
    }
}
