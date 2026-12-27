/// 诊断页的检查项,按「前一项不过、后面也过不了」的顺序。
public enum HealthCheck: String, Sendable, CaseIterable {
    case extensionEnabled, takingOver, channel, rulesDelivered, extensionCurrent, noOtherTunnel
}

public struct HealthCheckResult: Sendable, Equatable {
    public let check: HealthCheck
    public let isPassing: Bool
}

public extension AppState {
    /// 全部来自已有状态,不额外探测。扩展没跑起来时后面几项必然不过,只报根因。
    func healthChecks(isStopped: Bool) -> [HealthCheckResult] {
        guard extensionActivation.isRunning else { return [.init(check: .extensionEnabled, isPassing: false)] }
        return HealthCheck.allCases.map { check in
            let isPassing = switch check {
            case .extensionEnabled: true
            case .takingOver: !isStopped && isEngineHealthy
            case .channel: !isXPCChannelBroken
            case .rulesDelivered: configFingerprintMismatchStreak == 0
            case .extensionCurrent: !extensionNeedsRebind
            case .noOtherTunnel: tunnelConflictInterfaces.isEmpty
            }
            return .init(check: check, isPassing: isPassing)
        }
    }
}
