import Core
import IPCContract

/// 纯函数翻译层：把扩展推来的 wire-format `IPCContract.ExtensionToAppMessage`
/// 翻成 store 能吃的 `[Core.Action]`。Core 零依赖（不能直接认识 IPCContract 的类型），
/// 所以这层住在 AppFeature——既能 import Core 也能 import IPCContract，是两者之间唯一的桥。
/// 不碰 IPCReceiver/Store/Transport：纯映射，无副作用，方便单测穷举每个分支。
public enum ExtensionMessageHandling {
    public static func actions(for message: IPCContract.ExtensionToAppMessage) -> [Core.Action] {
        switch message {
        case .flowStatsBatch(let batch):
            let deltas = Dictionary(
                uniqueKeysWithValues: batch.entries.map { entry in
                    (
                        Core.ProcessID(entry.processID.value),
                        Core.FlowStatsDelta(bytesUpDelta: entry.bytesUpDelta, bytesDownDelta: entry.bytesDownDelta)
                    )
                }
            )
            // 用批次自带的真实时间窗算速率;扩展按固定节奏(~500ms)聚合,但用真实窗更准、不假设固定值。
            let intervalSeconds = max(0, batch.windowEnd.timeIntervalSince(batch.windowStart))
            return [.flowStatsDeltaReceived(deltas, intervalSeconds: intervalSeconds)]

        case .diagnosticResult(let result):
            return [
                .diagnosticResultReceived(
                    processID: Core.ProcessID(result.processID.value),
                    kind: coreDiagnosticKind(from: result.kind),
                    passed: result.passed,
                    detail: result.detail
                )
            ]

        case .engineFailure(let reason):
            return [.engineFailure(reason: reason)]

        case .connectionEvent(let event):
            return [.connectionEventReceived(entry(from: event))]

        case .loopDetected(let signature, let processID, let executablePath):
            return [.loopWarningRaised(
                signature: signature,
                processID: processID.map { Core.ProcessID($0.value) },
                executablePath: executablePath
            )]

        case .configFingerprintReported:
            // 对账需要「期望指纹」——由 IPCReceiver 拿当前 state 经 ExpectedConfigFingerprint
            // 算好后注入 action(本层是无状态纯映射,拿不到 state),这里不产 action。
            return []

        case .extensionReady(let version):
            return [.extensionVersionReported(version)]

        case .targetChecked(let result):
            return [.targetCheckReceived(id: result.id, .init(
                rule: coreRule(from: result.rule), trial: result.trial.map(Core.RouteTrial.init), proxied: result.proxied.map(Core.RouteTrial.init)
            ))]

        case .routeChecked(let result):
            return [.routeCheckReceived(id: result.id, direct: .init(result.direct), proxied: result.proxied.map(Core.RouteTrial.init))]
        }
    }

    private static func entry(from event: IPCContract.ConnectionEventDTO) -> Core.ConnectionLogEntry {
        Core.ConnectionLogEntry(
        id: event.id,
        processID: Core.ProcessID(event.processID.value),
        host: event.targetHost,
        port: event.targetPort,
        rule: coreRule(from: event.rule),
        proxyKind: event.proxyKind.map(coreKind(from:)),
        phase: corePhase(from: event.phase),
        bytesUp: event.bytesUp,
        bytesDown: event.bytesDown,
        openedAt: event.openedAt,
        processDisplayName: event.processDisplayName,
        upstreamLabel: event.upstreamLabel,
        upstreamKind: event.upstreamKind.map(coreUpstreamKind(from:)),
        insight: event.insight.map(Core.ConnectionInsight.init)
    )
    }

    /// 以下都是穷举 switch（不带 default）：对应 DTO 以后新增 case 时这里编译报错，不会悄悄漏映射。
    private static func coreRule(from dto: IPCContract.ProxyRuleDTO) -> Core.ProxyRule {
        switch dto {
        case .direct: .direct
        case .proxied: .proxied
        case .block: .block
        case .observe: .observe
        }
    }

    private static func coreKind(from dto: IPCContract.ProxyKindDTO) -> Core.ProxyKind {
        switch dto {
        case .socks5: .socks5
        case .httpConnect: .httpConnect
        }
    }

    private static func corePhase(from dto: IPCContract.ConnectionPhaseDTO) -> Core.ConnectionPhase {
        switch dto {
        case .connecting: .connecting
        case .opened: .opened
        case .closed: .closed
        case .failed: .failed
        }
    }

    private static func coreUpstreamKind(from dto: IPCContract.UpstreamKindDTO) -> Core.UpstreamKind {
        switch dto {
        case .single: .single
        case .chain: .chain
        case .failover: .failover
        case .loadBalance: .loadBalance
        }
    }

    /// 穷举 switch（不带 default）：DiagnosticKindDTO 以后新增 case 时这里编译报错，
    /// 而不是悄悄漏映射一个诊断类型。
    private static func coreDiagnosticKind(from dto: IPCContract.DiagnosticKindDTO) -> Core.DiagnosticKind {
        switch dto {
        case .ruleHit: .ruleHit
        case .actuallyProxied: .actuallyProxied
        case .upstreamReachable: .upstreamReachable
        case .dnsResolution: .dnsResolution
        case .udpIPv6QuicLeak: .udpIPv6QuicLeak
        case .envConflict: .envConflict
        }
    }

    /// 反方向：UI dispatch `.requestDiagnostic` 之后，effectHandler 要把 Core.DiagnosticKind
    /// 翻回 wire-format 才能通过 AppSideTransport 发给扩展。同样是穷举 switch，不带 default。
    public static func dtoDiagnosticKind(from coreKind: Core.DiagnosticKind) -> IPCContract.DiagnosticKindDTO {
        switch coreKind {
        case .ruleHit: .ruleHit
        case .actuallyProxied: .actuallyProxied
        case .upstreamReachable: .upstreamReachable
        case .dnsResolution: .dnsResolution
        case .udpIPv6QuicLeak: .udpIPv6QuicLeak
        case .envConflict: .envConflict
        }
    }

    public static func diagnosticRequestMessage(
        processID: Core.ProcessID, kinds: [Core.DiagnosticKind]
    ) -> IPCContract.AppToExtensionMessage {
        .requestDiagnostic(
            IPCContract.DiagnosticRequestDTO(
                processID: IPCContract.ProcessIdentifierDTO(processID.value),
                kinds: kinds.map(dtoDiagnosticKind(from:))
            )
        )
    }
}
