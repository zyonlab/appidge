import Foundation
import IPCContract
import Testing
@testable import EngineKit

@Suite("TrafficMeter / EventBacklog — 合并计数与断线暂存")
struct TrafficMeterTests {
    private let one = ProcessIdentifierDTO("a"), two = ProcessIdentifierDTO("b")

    @Test("间隔内只累加,到点一次交出全部;字节不丢")
    func batches() {
        let meter = TrafficMeter(interval: 0.25)
        #expect(meter.add(one, up: 1, down: 0, now: 10)?.count == 1, "空闲后的第一块立刻上报")
        #expect(meter.add(one, up: 2, down: 3, now: 10.1) == nil)
        #expect(meter.add(two, up: 5, down: 0, now: 10.2) == nil)
        let batch = meter.add(one, up: 4, down: 0, now: 10.3)
        #expect(batch?.first { $0.processID == one }?.bytesUpDelta == 6)
        #expect(batch?.first { $0.processID == one }?.bytesDownDelta == 3)
        #expect(batch?.first { $0.processID == two }?.bytesUpDelta == 5)
    }

    @Test("传完的尾巴由 drain 带走,空了就没有")
    func drains() {
        let meter = TrafficMeter(interval: 0.25)
        _ = meter.add(one, up: 1, down: 0, now: 10)
        _ = meter.add(one, up: 9, down: 0, now: 10.1)
        #expect(meter.drain(now: 12)?.first?.bytesUpDelta == 9)
        #expect(meter.drain(now: 14) == nil)
    }

    @Test("FlowRouter 收一批:计量合并成一次上报")
    func routerBatch() async {
        let transport = MockTransport()
        let router = FlowRouter(transport: transport, now: Date(timeIntervalSince1970: 0))
        await router.record([FlowStatsEntryDTO(processID: one, bytesUpDelta: 3, bytesDownDelta: 4)], now: Date(timeIntervalSince1970: 1))
        #expect(await router.isHealthy)
        #expect(await transport.deliveredMessages.count == 1)
    }

    private func event(_ id: Int, _ phase: ConnectionPhaseDTO) -> ExtensionToAppMessage {
        .connectionEvent(ConnectionEventDTO(id: "\(id)", processID: one, targetHost: "h", targetPort: 1, rule: .direct,
                                            proxyKind: nil, phase: phase, bytesUp: 0, bytesDown: 0))
    }

    @Test("应用不在时只留结束事件,满了丢最旧,取走即清空")
    func backlog() {
        var backlog = EventBacklog(capacity: 2)
        backlog.store(event(0, .opened))
        for id in 1...3 { backlog.store(event(id, id == 2 ? .failed : .closed)) }
        backlog.store(.engineFailure(reason: "x"))
        #expect(backlog.takeAll() == [event(2, .failed), event(3, .closed)])
        #expect(backlog.takeAll().isEmpty)
    }
}
