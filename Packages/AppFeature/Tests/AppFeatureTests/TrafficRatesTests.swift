import Testing
import Foundation
import Core
@testable import AppFeature

@Suite("TrafficRates — 最近 2 秒的真实平均速率")
struct TrafficRatesTests {
    private let chrome = ProcessID("chrome"), mail = ProcessID("mail")

    private func delta(_ up: Int64, _ down: Int64) -> FlowStatsDelta { FlowStatsDelta(bytesUpDelta: up, bytesDownDelta: down) }

    private func connection(_ id: String, down: Int64, phase: ConnectionPhase = .opened) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: chrome, host: "h", port: 443, rule: .direct, proxyKind: nil, phase: phase, bytesUp: 0, bytesDown: down)
    }

    private func isClose(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) <= max(1, expected * 0.001) }

    @Test("匀速时等于真实速率")
    func steady() {
        var rates = TrafficRates()
        for step in 1...10 { rates.record([chrome: delta(500, 5000)], interval: 0.5, now: Double(step) / 2) }
        #expect(isClose(rates.rate(of: chrome, now: 5).down, 10_000))
        #expect(isClose(rates.rate(of: chrome, now: 5.4).up, 1000)) // 两批之间不衰减
    }

    @Test("一阵一阵的流量取平均,不是只看最后一批")
    func bursty() {
        var rates = TrafficRates()
        for step in 1...8 {
            rates.record([step.isMultiple(of: 4) ? chrome : mail: delta(0, 4000)], interval: 0.5, now: Double(step) / 2)
        }
        #expect(isClose(rates.rate(of: chrome, now: 4).down, 2000))
        rates.record([mail: delta(0, 4000)], interval: 0.5, now: 4.5)
        #expect(isClose(rates.rate(of: chrome, now: 4.5).down, 2000)) // 这一批没有它,也不闪成 0
    }

    @Test("全部停止、不再有任何消息时自动归零")
    func silence() {
        var rates = TrafficRates()
        rates.record([chrome: delta(0, 100_000)], interval: 0.5, now: 10)
        #expect(rates.isActive(now: 10.5))
        #expect(rates.rate(of: chrome, now: 13).total == 0)
        #expect(rates.total(now: 13).total == 0)
        #expect(!rates.isActive(now: 13))
    }

    @Test("总速率等于各应用之和")
    func total() {
        var rates = TrafficRates()
        for step in 1...6 { rates.record([chrome: delta(100, 900), mail: delta(700, 50)], interval: 0.5, now: Double(step) / 2) }
        let sum = rates.rate(of: chrome, now: 3).total + rates.rate(of: mail, now: 3).total
        #expect(isClose(rates.total(now: 3).total, sum))
    }

    @Test("时间窗为 0 也不会算出无穷大")
    func zeroInterval() {
        var rates = TrafficRates()
        rates.record([chrome: delta(0, 1000)], interval: 0, now: 1)
        #expect(isClose(rates.rate(of: chrome, now: 1).down, 500))
    }

    @Test("同一应用的连接各算各的;关闭后没有速率")
    func connections() {
        var rates = TrafficRates()
        rates.record([connection("a", down: 0), connection("b", down: 0)], now: 0)
        rates.record([connection("a", down: 20_000), connection("b", down: 2000)], now: 2)
        #expect(isClose(rates.rate(ofConnection: "a", now: 2).down, 10_000))
        #expect(isClose(rates.rate(ofConnection: "b", now: 2).down, 1000))
        rates.record([connection("a", down: 30_000, phase: .closed)], now: 2.5)
        #expect(rates.rate(ofConnection: "a", now: 2.5).total == 0)
    }

    @Test("连接安静很久后突然传输:按一个回填周期算,不被空闲时间摊薄;再停就归零")
    func connectionAfterIdle() {
        var rates = TrafficRates()
        rates.record([connection("a", down: 0)], now: 0)
        rates.record([connection("a", down: 8000)], now: 60)
        #expect(isClose(rates.rate(ofConnection: "a", now: 60).down, 4000))
        #expect(rates.rate(ofConnection: "a", now: 64).total == 0)
    }

    @Test("上一条消息晚到、间隔看着变短时,速率不会虚高")
    func connectionJitter() {
        var rates = TrafficRates()
        rates.record([connection("a", down: 0)], now: 0)
        rates.record([connection("a", down: 2000)], now: 2.8) // 本该 2.0 到
        rates.record([connection("a", down: 4000)], now: 4)
        #expect(isClose(rates.rate(ofConnection: "a", now: 4).down, 1000))
    }

    @Test("第一次见到的连接只记起点,不把累计当速率")
    func connectionBaseline() {
        var rates = TrafficRates()
        rates.record([connection("a", down: 9_000_000)], now: 5)
        #expect(rates.rate(ofConnection: "a", now: 5).total == 0)
    }

    @Test("流量停了界面还会收到通知,直到归零为止,然后不再唤醒")
    @MainActor func feedSettles() async {
        let clock = Clock()
        let store = Store(
            initialState: AppState(), trafficInterval: .milliseconds(10), backgroundTrafficInterval: .milliseconds(10), clock: { clock.now }
        )
        var seen: [Double] = []
        let token = store.traffic.subscribe { seen.append(store.totalRate.total) }
        store.dispatch(.flowStatsDeltaReceived([chrome: delta(0, 1000)], intervalSeconds: 0.5))
        for _ in 0..<200 where seen.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect((seen.first ?? 0) > 0)
        clock.now = 100
        for _ in 0..<200 where store.traffic.isFlushScheduled { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(seen.last == 0)
        #expect(!store.traffic.isFlushScheduled)
        store.traffic.unsubscribe(token)
    }

    private final class Clock: @unchecked Sendable { var now: TimeInterval = 0 }
}
