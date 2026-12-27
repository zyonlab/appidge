import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("流量总量:今天 / 本月 / 累计,分走代理") struct TrafficUsageTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// 2027-01-15 08:01 UTC
    private let morning = Date(timeIntervalSince1970: 1_800_000_060)
    private let app = ProcessID("com.a")

    private func journal() -> TrafficJournal { TrafficJournal(startedAt: morning.addingTimeInterval(-60), calendar: calendar) }

    private func entry(
        _ id: String, app: String = "com.a", rule: ProxyRule = .proxied, phase: ConnectionPhase = .opened,
        up: Int64, down: Int64, openedAt: Date? = nil
    ) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: ProcessID(app), host: "x.com", port: 443, rule: rule, proxyKind: nil,
                           phase: phase, bytesUp: up, bytesDown: down, openedAt: openedAt ?? morning)
    }

    @Test("同一条连接反复更新只算增量;走代理的单独累计") func routes() {
        var journal = journal()
        journal.record([entry("1", up: 10, down: 100), entry("1", up: 15, down: 300)], rules: [], now: morning)
        journal.record([entry("1", phase: .closed, up: 20, down: 400)], rules: [], now: morning)
        journal.record([entry("2", rule: .direct, phase: .closed, up: 1, down: 2), entry("3", app: "com.b", phase: .closed, up: 5, down: 6)],
                       rules: [], now: morning)
        let usage = journal.usage(of: app, in: .today, now: morning)
        #expect(usage.all == TrafficAmount(up: 21, down: 402))
        #expect(usage.proxied == TrafficAmount(up: 20, down: 400))
        let total = journal.totalUsage(in: .today, now: morning)
        #expect(total.all == TrafficAmount(up: 26, down: 408))
        #expect(total.proxied == TrafficAmount(up: 25, down: 406))
    }

    @Test("关闭之后才到的旧更新不会把整条连接再算一遍") func lateUpdate() {
        var journal = journal()
        journal.record([entry("1", phase: .closed, up: 20, down: 400), entry("1", up: 15, down: 300)], rules: [], now: morning)
        journal.record([entry("1", up: 15, down: 300)], rules: [], now: morning)
        #expect(journal.totalUsage(in: .all, now: morning).all == TrafficAmount(up: 20, down: 400))
    }

    @Test("跨天、跨月各自清零,累计不清;零点后还没有流量时今天就是 0") func periods() {
        var journal = journal()
        journal.record([entry("1", up: 10, down: 10)], rules: [], now: morning)
        let tomorrow = morning.addingTimeInterval(86_400), nextMonth = morning.addingTimeInterval(20 * 86_400)
        #expect(journal.totalUsage(in: .today, now: tomorrow).all.total == 0)
        #expect(journal.totalUsage(in: .month, now: tomorrow).all.total == 20)
        journal.record([entry("1", up: 11, down: 12)], rules: [], now: tomorrow) // 跨天的长连接只算新增
        #expect(journal.totalUsage(in: .today, now: tomorrow).all == TrafficAmount(up: 1, down: 2))
        #expect(journal.totalUsage(in: .month, now: nextMonth).all.total == 0)
        journal.record([entry("1", up: 12, down: 12)], rules: [], now: nextMonth)
        #expect(journal.totalUsage(in: .month, now: nextMonth).all.total == 1)
        #expect(journal.totalUsage(in: .all, now: nextMonth).all.total == 24)
    }

    @Test("退出再打开:总量还在,仍开着的连接接着算,不重复") func restart() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var journal = TrafficJournal(startedAt: .distantPast)
        journal.record([entry("1", up: 100, down: 1000)], rules: [], now: morning)
        journal.save(to: url)
        var loaded = try #require(TrafficJournal.load(from: url))
        loaded.record([entry("1", phase: .closed, up: 130, down: 1500)], rules: [], now: morning)
        #expect(loaded.totalUsage(in: .all, now: morning).all == TrafficAmount(up: 130, down: 1500))
    }

    @Test("旧版日记没有总量:照常读入,从现在开始记,之前就开着的连接只算新增") func legacy() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var journal = TrafficJournal(startedAt: .distantPast)
        journal.recordSent(7, now: morning)
        journal.save(to: url)
        var old = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        old["usage"] = nil
        try JSONSerialization.data(withJSONObject: old).write(to: url)
        var loaded = try #require(TrafficJournal.load(from: url))
        #expect(loaded.sentByHalfHour.reduce(0, +) == 7)
        let now = Date(), before = now.addingTimeInterval(-3600)
        loaded.record([entry("old", up: 5000, down: 5000, openedAt: before)], rules: [], now: now)
        #expect(loaded.totalUsage(in: .all, now: now).all.total == 0)
        loaded.record([entry("old", up: 5001, down: 5002, openedAt: before)], rules: [], now: now)
        #expect(loaded.totalUsage(in: .all, now: now).all == TrafficAmount(up: 1, down: 2))
    }
}
