import Foundation
import Network
@preconcurrency import NetworkExtension
import EngineKit
import IPCContract

/// 应用这一侧的 flow 作为转发的一端;双向转发本体在 ``EngineKit/TCPRelay``(有测试)。
struct TCPFlowEndpoint: RelayEndpoint {
    let flow: NEAppProxyTCPFlow

    func read(_ completion: @escaping @Sendable (Data?, (any Error)?) -> Void) { flow.readData(completionHandler: completion) }
    func write(_ data: Data, _ completion: @escaping @Sendable ((any Error)?) -> Void) {
        flow.write(data, withCompletionHandler: completion)
    }
    func finishWriting() { flow.closeWriteWithError(nil) }
    func close(_ error: (any Error)?) {
        flow.closeReadWithError(error)
        flow.closeWriteWithError(error)
    }
}

extension ProxyExtensionProvider {
    func startRelay(_ tcpFlow: NEAppProxyTCPFlow, _ remote: NWConnection, context: ConnectionContext) {
        let relay = TCPRelay(
            app: TCPFlowEndpoint(flow: tcpFlow), remote: NWConnectionEndpoint(remote),
            onData: { [weak self] side, data in
                let count = Int64(data.count)
                if side == .app { context.sent(data) } else { context.received(data) }
                context.capture?.write(outbound: side == .app, data)
                self?.meterTraffic(context.processID, up: side == .app ? count : 0, down: side == .app ? 0 : count)
            },
            onEnd: { [weak self] end in
                // 应用自己断开不算失败。
                let failure = end.side == .remote ? end.error.map { FailureClassifier.classify($0, step: .transfer) } : nil
                self?.emitClose(context, failure: failure, endedBy: end.side == .app ? .app : .remote)
            }
        )
        context.relay = relay
        // 核对实际走向,不耽误转发;结果随下一次事件上报。
        remote.reportDetour { context.detoured(via: $0) }
        relay.start()
    }

    /// 应用级计量:锁内累加,每 0.25 秒才交一批给 router;尾巴由 2 秒节拍带走。
    func meterTraffic(_ processID: ProcessIdentifierDTO, up: Int64, down: Int64) {
        guard let batch = meter.add(processID, up: up, down: down, now: ProcessInfo.processInfo.systemUptime),
              let router else { return }
        Task { await router.record(batch, now: Date()) }
    }
}
