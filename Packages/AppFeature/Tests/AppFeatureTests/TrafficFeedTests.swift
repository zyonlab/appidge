import Foundation
import Observation
import Testing
import Core
@testable import AppFeature

/// 高频流量与配置状态的失效隔离:流量事件每秒好几条,若都让 `store.state` 的观察者失效,
/// 整棵界面会随每个包重算(真机 30% CPU + 每次重算泄漏 KVO 对象,19 小时涨到 296 MB)。
@MainActor
@Suite("Store / TrafficFeed — 流量不惊动配置界面")
struct TrafficFeedTests {
    @MainActor private final class Flag { var hits = 0 }

    private func entry(_ id: String, phase: ConnectionPhase = .opened, bytes: Int64 = 0) -> ConnectionLogEntry {
        ConnectionLogEntry(
            id: id, processID: ProcessID("com.example.a"), host: "example.com", port: 443,
            rule: .direct, proxyKind: nil, phase: phase, bytesUp: bytes, bytesDown: bytes
        )
    }

    /// 挂一次 `store.state` 观察,执行 body,返回期间是否触发了失效。
    private func invalidatesState(_ store: Store, _ body: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking { _ = store.state.rules } onChange: { MainActor.assumeIsolated { flag.hits += 1 } }
        body()
        return flag.hits != 0
    }

    @Test("流量类 action 更新 state 但不触发 state 观察者")
    func trafficDoesNotInvalidateState() {
        let store = Store()
        let fired = invalidatesState(store) {
            store.dispatch(.connectionEventsReceived([entry("1")]))
            store.dispatch(.flowStatsDeltaReceived(
                [ProcessID("com.example.a"): FlowStatsDelta(bytesUpDelta: 10, bytesDownDelta: 20)], intervalSeconds: 1
            ))
        }
        #expect(!fired)
        #expect(store.state.connectionLog.count == 1)
        #expect(store.state.processes[ProcessID("com.example.a")]?.stats.bytesDown == 20)
    }

    @Test("结果没有变化的配置 action 不触发失效")
    func unchangedConfigDoesNotInvalidate() {
        let store = Store()
        #expect(!invalidatesState(store) { store.dispatch(.setPacketCaptureEnabled(false)) })
    }

    @Test("真正改变配置的 action 照常触发失效")
    func changedConfigInvalidates() {
        let store = Store()
        #expect(invalidatesState(store) { store.dispatch(.setPacketCaptureEnabled(true)) })
    }

    @Test("窗口期内许多事件合并成一次通知")
    func feedCoalesces() async throws {
        let store = Store(trafficInterval: .milliseconds(60))
        let flag = Flag()
        let token = store.traffic.subscribe { flag.hits += 1 }
        for index in 0..<50 { store.dispatch(.connectionEventReceived(entry("\(index)"))) }
        #expect(flag.hits < 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(flag.hits == 1)
        store.traffic.unsubscribe(token)
    }

    @Test("没有订阅者(窗口不可见)时不排任何定时任务")
    func idleWithoutSubscribers() {
        let store = Store()
        store.dispatch(.connectionEventReceived(entry("1")))
        #expect(!store.traffic.isFlushScheduled)
        let token = store.traffic.subscribe {}
        store.dispatch(.connectionEventReceived(entry("2")))
        #expect(store.traffic.isFlushScheduled)
        store.traffic.unsubscribe(token)
        #expect(!store.traffic.isFlushScheduled)
    }

    @Test("清空日志、扫描到新目录也会通知流量界面")
    func configChangesReachTrafficViews() async throws {
        let store = Store(trafficInterval: .milliseconds(20))
        store.dispatch(.connectionEventReceived(entry("1")))
        let flag = Flag()
        let token = store.traffic.subscribe { flag.hits += 1 }
        store.dispatch(.clearConnectionLog)
        try await Task.sleep(for: .milliseconds(200))
        #expect(flag.hits == 1)
        store.traffic.unsubscribe(token)
    }

    @Test("退到后台放慢节奏,回到前台立即补上积压的变化")
    func backgroundPace() async throws {
        let store = Store(trafficInterval: .milliseconds(20), backgroundTrafficInterval: .seconds(60))
        let flag = Flag()
        let token = store.traffic.subscribe { flag.hits += 1 }
        store.traffic.isForeground = false
        store.dispatch(.connectionEventReceived(entry("1")))
        try await Task.sleep(for: .milliseconds(150))
        #expect(flag.hits < 1)
        store.traffic.isForeground = true
        #expect(flag.hits == 1)
        store.traffic.unsubscribe(token)
    }
}
