import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("Log and reminders under load") struct JournalStressTests {
    private let day = Date(timeIntervalSince1970: 1_800_000_060)

    private func entry(_ id: Int, app: String, host: String, _ rule: ProxyRule = .proxied) -> ConnectionLogEntry {
        ConnectionLogEntry(id: "c\(id)", processID: ProcessID(app), host: host, port: 443, rule: rule, proxyKind: nil,
                           phase: .opened, bytesUp: 1, bytesDown: 0, openedAt: day)
    }

    @Test("a flood of new apps and rule changes doesn't push warnings out of the log") func warningsSurvive() {
        var journal = TrafficJournal(startedAt: day.addingTimeInterval(-3 * 86_400))
        journal.record([entry(0, app: "codex", host: "o1.ingest.sentry.io")], rules: [], now: day)
        journal.noteProxyDown("a:1", now: day)
        journal.record((1...500).map { entry($0, app: "app\($0)", host: "h.com") }, rules: [], now: day)
        for minute in 1...300 { journal.note(.rulesChanged, now: day.addingTimeInterval(Double(minute) * 90)) }
        #expect(journal.events.count == TrafficJournal.eventCap)
        #expect(journal.events.contains { $0.kind == .telemetry })
        #expect(journal.events.contains { $0.kind == .proxyDown })
    }

    @Test("a blocked target whose entry was dropped is logged again") func blockedAgain() {
        var journal = TrafficJournal(startedAt: day)
        let blocks = (0...TrafficJournal.eventCap).map { entry($0, app: "a", host: "h\($0)", .block) }
        journal.remember(ProcessID("a"))
        journal.record(blocks, rules: [], now: day)
        #expect(!journal.events.contains { $0.host == "h0" })
        journal.record([entry(999, app: "a", host: "h0", .block)], rules: [], now: day)
        #expect(journal.events.first?.host == "h0")
        #expect(journal.events.count == TrafficJournal.eventCap)
    }

    @Test("a proxy that flaps all day") func flapping() {
        var limiter = ReminderLimiter()
        let midnight = Calendar.current.startOfDay(for: day)
        let shown = (0..<1440).count { limiter.allow(.proxyDown, now: midnight.addingTimeInterval(Double($0) * 60)) }
        #expect(shown == 10, "\(shown)")
    }

    @Test("every other kind at most three a day") func daily() {
        for kind in ReminderKind.allCases where kind != .proxyDown {
            var limiter = ReminderLimiter()
            #expect((0..<10_000).count { limiter.allow(kind, now: day.addingTimeInterval(Double($0))) } == 3)
        }
    }
}
