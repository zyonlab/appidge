import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("流量日记") struct TrafficJournalTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// 2027-01-15 08:01 UTC
    private let morning = Date(timeIntervalSince1970: 1_800_000_060)

    private func journal(learned: Bool = true) -> TrafficJournal {
        TrafficJournal(startedAt: learned ? morning.addingTimeInterval(-3 * 86_400) : morning, calendar: calendar)
    }

    private func entry(
        _ id: String, app: String = "com.a", host: String = "x.com", rule: ProxyRule = .direct,
        phase: ConnectionPhase = .opened, up: Int64 = 0
    ) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: ProcessID(app), host: host, port: 443, rule: rule, proxyKind: nil,
                           phase: phase, bytesUp: up, bytesDown: 0, openedAt: morning)
    }

    @Test("发出字节落进对应的半小时格,跨天清零") func buckets() {
        var journal = journal()
        journal.recordSent(100, now: morning)
        journal.recordSent(50, now: morning.addingTimeInterval(1800))
        #expect(journal.sentByHalfHour[16] == 100)
        #expect(journal.sentByHalfHour[17] == 50)
        journal.recordSent(7, now: morning.addingTimeInterval(86_400))
        #expect(journal.sentByHalfHour[16] == 7)
        #expect(journal.sentByHalfHour[17] == 0)
    }

    @Test("同一条连接的多次更新只算一次命中") func hits() {
        var journal = journal()
        let rules = [ProxyMatchRule(id: RuleID("r"), appPattern: "com.a", hostPattern: "*", portRange: nil, action: .direct)]
        journal.record([entry("1"), entry("1"), entry("1", phase: .closed), entry("2", phase: .closed)], rules: rules, now: morning)
        #expect(journal.hits(of: RuleID("r")) == 2)
        journal.record([entry("3", app: "xray", rule: .observe)], rules: rules, now: morning)
        #expect(journal.hits(of: RuleID("r")) == 2)
    }

    @Test("新应用第一次联网记一条;头一天也记,但不提醒") func firstSeen() {
        var learned = journal()
        learned.remember(ProcessID("com.old"))
        learned.record([entry("1"), entry("2"), entry("3", app: "com.old")], rules: [], now: morning)
        #expect(learned.events.map(\.kind) == [.firstSeen])
        var fresh = journal(learned: false)
        fresh.record([entry("1")], rules: [], now: morning)
        #expect(fresh.events.map(\.kind) == [.firstSeen])
        #expect(fresh.takeReminders().isEmpty)
    }

    @Test("拦截按应用 × 目标合并计数") func blocked() {
        var journal = journal()
        journal.remember(ProcessID("com.a"))
        journal.record((0..<5).map { entry("\($0)", rule: .block, phase: .failed) }, rules: [], now: morning)
        #expect(journal.events.count == 1)
        #expect(journal.events.first?.kind == .blocked)
        #expect(journal.events.first?.count == 5)
    }

    @Test("因为 UDP 代理不了而拦的不算用户的拦截,也不算规则命中;扩展给了规则就以它为准") func udpPolicy() {
        var journal = journal()
        let rules = [ProxyMatchRule(id: RuleID("r"), appPattern: "*", hostPattern: "*", portRange: nil, action: .proxied)]
        var quic = entry("q", rule: .block, phase: .closed)
        quic.insight = ConnectionInsight(decision: .udpPolicy, isUDP: true)
        journal.record([quic, quic], rules: rules, now: morning)
        #expect(!journal.events.contains { $0.kind == .blocked })
        #expect(journal.hits(of: RuleID("r")) == 0)
        var known = entry("k")
        known.insight = ConnectionInsight(decision: .matchRule, ruleID: "other")
        journal.record([known], rules: rules, now: morning)
        #expect(journal.hits(of: RuleID("other")) == 1)
        #expect(journal.hits(of: RuleID("r")) == 0)
    }

    @Test("连接中到活动仍是同一条") func connectingCountsOnce() {
        var journal = journal()
        let rules = [ProxyMatchRule(id: RuleID("r"), appPattern: "*", hostPattern: "*", portRange: nil, action: .proxied)]
        journal.record([entry("1", phase: .connecting), entry("1"), entry("1", phase: .closed)], rules: rules, now: morning)
        #expect(journal.hits(of: RuleID("r")) == 1)
    }

    @Test("同一目标当天累计发出超过 50 MB 才值得看,且只记一条") func largeSend() {
        var journal = journal()
        journal.remember(ProcessID("com.a"))
        journal.record([entry("1", up: 30 << 20)], rules: [], now: morning)
        #expect(journal.events.isEmpty)
        journal.record([entry("1", up: 40 << 20), entry("2", up: 20 << 20)], rules: [], now: morning)
        journal.record([entry("2", up: 25 << 20)], rules: [], now: morning)
        #expect(journal.events.count == 1)
        #expect(journal.events.first?.kind == .largeSend)
        #expect(journal.events.first?.bytes == 65 << 20)
        #expect(journal.events.first?.reminder == .unusualUpload)
    }

    @Test("头一天过后,新应用才会提醒") func learning() {
        var journal = TrafficJournal(startedAt: morning)
        let end = morning.addingTimeInterval(TrafficJournal.learningPeriod)
        journal.record([entry("1", app: "com.old")], rules: [], now: morning)
        #expect(journal.takeReminders().isEmpty)
        #expect(journal.learningEnds(now: end.addingTimeInterval(-1)) == end)
        #expect(journal.learningEnds(now: end) == nil)
        journal.record([entry("2", app: "com.new")], rules: [], now: end)
        #expect(journal.takeReminders().map(\.processID) == [ProcessID("com.new")])
    }

    @Test("rule changes in quick succession are one note, and notes never remind") func notes() {
        var journal = journal()
        journal.note(.takeoverOn, now: morning)
        journal.note(.rulesAdded, "com.a", target: "x.com", now: morning)
        #expect(journal.events.first?.target == "x.com")
        journal.note(.rulesAdded, "com.b", target: "*", count: 2, now: morning.addingTimeInterval(30))
        #expect(journal.events.map(\.note) == [.rulesAdded, .takeoverOn])
        #expect(journal.events.first?.count == 3)
        journal.note(.rulesAdded, "com.c", target: "*", now: morning.addingTimeInterval(90))
        #expect(journal.events.count == 3)
        journal.note(.proxyChanged, "a:1", now: morning.addingTimeInterval(91))
        journal.note(.proxyChanged, "b:1", now: morning.addingTimeInterval(92))
        journal.note(.proxyChanged, "b:1", now: morning.addingTimeInterval(93))
        #expect(journal.events.prefix(2).map(\.host) == ["b:1", "a:1"])
        #expect(journal.takeReminders().isEmpty)
    }

    @Test("本机地址不进日记") func loopback() {
        var journal = journal()
        journal.record([entry("1", host: "127.0.0.1", up: 99 << 20)], rules: [], now: morning)
        #expect(journal.events.isEmpty)
    }

    @Test("事件条数有上限") func capped() {
        var journal = journal()
        journal.record((0..<300).map { entry("\($0)", app: "com.\($0)") }, rules: [], now: morning)
        #expect(journal.events.count == TrafficJournal.eventCap)
        #expect(journal.events.first?.processID == ProcessID("com.299"))
    }

    @Test("存盘再读回内容一致,坏文件当没有") func roundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var journal = TrafficJournal(startedAt: .distantPast)
        journal.remember(ProcessID("com.a"))
        journal.record([entry("1", up: 60 << 20)], rules: [], now: morning)
        journal.save(to: url)
        let loaded = try #require(TrafficJournal.load(from: url))
        #expect(loaded.events == journal.events)
        #expect(loaded.sentByHalfHour == journal.sentByHalfHour)
        var resumed = loaded
        resumed.record([entry("9", up: 1 << 20)], rules: [], now: morning)
        #expect(resumed.events.count == 1, "重启后同一天、同一目标继续累加,不重复记")
        #expect(resumed.events.first?.bytes == 61 << 20)
        try Data("坏".utf8).write(to: url)
        #expect(TrafficJournal.load(from: url) == nil)
    }

    @Test("Store 把实时批次记进日记,启动回灌的历史只用来认识应用") @MainActor func store() {
        let store = Store(journal: TrafficJournal(startedAt: .distantPast))
        store.dispatch(.connectionEventReceived(entry("old", app: "com.old")))
        store.dispatch(.connectionEventsReceived([entry("1", app: "com.old"), entry("2", app: "com.new")]))
        #expect(store.journal.events.map(\.processID) == [ProcessID("com.new")])
        store.dispatch(.flowStatsDeltaReceived([ProcessID("com.new"): FlowStatsDelta(bytesUpDelta: 9, bytesDownDelta: 1)], intervalSeconds: 1))
        #expect(store.journal.sentByHalfHour.reduce(0, +) == 9)
    }
}
