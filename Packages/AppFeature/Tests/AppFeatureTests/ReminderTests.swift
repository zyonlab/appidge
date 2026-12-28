import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("Reminders") struct ReminderTests {
    private static let claude = "com.anthropic.claude-code", telemetry = "http-intake.logs.us5.datadoghq.com"
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let start = Date(timeIntervalSince1970: 1_800_000_060)
    private func day(_ number: Double) -> Date { start.addingTimeInterval(number * 86_400) }

    private func entry(_ id: String, _ host: String, app: String = claude, rule: ProxyRule = .proxied, up: Int64 = 0, at date: Date) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: ProcessID(app), host: host, port: 443, rule: rule, proxyKind: nil, phase: .opened,
                           bytesUp: up, bytesDown: 0, openedAt: date)
    }

    private func taken(_ journal: inout TrafficJournal) -> [JournalEvent] { journal.takeReminders() }
    private func allowed(_ limiter: inout ReminderLimiter, _ kind: ReminderKind, now: Date) -> Bool { limiter.allow(kind, now: now) }

    private func journal() -> TrafficJournal { TrafficJournal(startedAt: start.addingTimeInterval(-2 * 86_400), calendar: calendar) }

    @Test("an AI tool's targets are learned for a week, then new ones merge into one reminder a day") func newTargets() {
        var journal = journal()
        journal.remember(ProcessID(Self.claude))
        journal.record([entry("1", "api.anthropic.com", at: day(0))], rules: [], now: day(0))
        #expect(taken(&journal).isEmpty)
        let now = day(8)
        journal.record([entry("2", "downloads.anthropic.com", at: now)], rules: [], now: now)
        #expect(taken(&journal).isEmpty, "same main domain")
        journal.record([entry("3", "files.example.net", at: now), entry("4", "b.example.org", at: now)], rules: [], now: now)
        let reminders = taken(&journal)
        #expect(reminders.map(\.kind) == [.newTarget])
        #expect(reminders.first?.count == 2)
        #expect(reminders.first?.target == "b.example.org")
        journal.record([entry("5", "files.example.net", at: now)], rules: [], now: now)
        #expect(taken(&journal).isEmpty)
    }

    @Test("telemetry reminds once per tool and day, and needs no learning") func telemetry() {
        var journal = journal()
        journal.remember(ProcessID(Self.claude))
        let entries = [entry("1", Self.telemetry, at: start), entry("2", Self.telemetry, at: start), entry("3", "o1.ingest.sentry.io", at: start)]
        journal.record(entries, rules: [], now: start)
        #expect(taken(&journal).map(\.reminder) == [.aiTelemetry])
        #expect(journal.events.filter { $0.kind == .telemetry }.map(\.count) == [1, 2])
        journal.record([entry("4", Self.telemetry, at: day(1))], rules: [], now: day(1))
        #expect(taken(&journal).count == 1)
    }

    @Test("blocked telemetry and other apps' telemetry stay quiet") func noFalseTelemetry() {
        var journal = journal()
        ["com.b", Self.claude].forEach { journal.remember(ProcessID($0)) }
        journal.record([entry("1", Self.telemetry, app: "com.b", at: start), entry("2", Self.telemetry, rule: .block, at: start),
                        entry("3", "notsentry.io", at: start)], rules: [], now: start)
        #expect(taken(&journal).isEmpty)
    }

    @Test("uploads are compared with the app's own past days") func uploads() {
        var journal = journal()
        ["big", "small"].forEach { journal.remember(ProcessID($0)) }
        for number in 0..<7 {
            let now = day(Double(number))
            let big = entry("b\(number)", "x.com", app: "big", up: 100 << 20, at: now)
            let small = entry("s\(number)", "x.com", app: "small", up: 10 << 20, at: now)
            journal.record([big, small], rules: [], now: now)
        }
        _ = taken(&journal)
        let now = day(7)
        journal.record([entry("b", "x.com", app: "big", up: 120 << 20, at: now), entry("s", "x.com", app: "small", up: 60 << 20, at: now)], rules: [], now: now)
        let reminders = taken(&journal)
        #expect(reminders.map(\.processID.value) == ["small"])
        #expect(reminders.first?.timesUsual == 6)
        journal.record([entry("b", "x.com", app: "big", up: 350 << 20, at: now)], rules: [], now: now)
        #expect(taken(&journal).map(\.processID.value) == ["big"], "crossed the line later the same day")
        journal.record([entry("b", "x.com", app: "big", up: 400 << 20, at: now)], rules: [], now: now)
        #expect(taken(&journal).isEmpty)
    }

    @Test("a different signer at the same path is reported; a copy elsewhere isn't") func signers() {
        var journal = journal(), app = ProcessID("node")
        func note(_ journal: inout TrafficJournal, _ signer: AppSigner, _ path: String) {
            journal.noteSigner(signer, path: path, app: app, name: nil, now: start)
        }
        note(&journal, .developer(team: "A"), "/a/node")
        note(&journal, .developer(team: "A"), "/a/node")
        note(&journal, .developer(team: "B"), "/b/node")
        #expect(taken(&journal).isEmpty)
        note(&journal, .unidentified, "/a/node")
        #expect(taken(&journal).first?.signers == ["A", ""])
        app = ProcessID("x")
        note(&journal, .unidentified, "/x")
        note(&journal, .unidentified, "/x")
        #expect(taken(&journal).map(\.kind) == [.unidentified])
    }

    @Test("what was learned survives a restart, and old files still load") func persistence() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var journal = TrafficJournal(startedAt: Date(timeIntervalSinceNow: -20 * 86_400))
        journal.remember(ProcessID(Self.claude))
        let now = Date()
        journal.record([entry("1", Self.telemetry, at: now)], rules: [], now: now)
        journal.save(to: url)
        var loaded = try #require(TrafficJournal.load(from: url))
        loaded.record([entry("2", Self.telemetry, at: now)], rules: [], now: now)
        #expect(taken(&loaded).isEmpty)
        #expect(loaded.events.first?.count == 2)
        var old = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        ["aiTools", "uploads", "signers"].forEach { old[$0] = nil }
        try JSONSerialization.data(withJSONObject: old).write(to: url)
        #expect(TrafficJournal.load(from: url) != nil)
    }

    @Test("notifications are capped per kind and day, the proxy one by time") func limiter() {
        var limiter = ReminderLimiter(calendar: calendar)
        let five = (0..<5).map { _ in limiter.allow(.aiNewTarget, now: start) }
        #expect(five == [true, true, true, false, false])
        #expect(allowed(&limiter, .unusualUpload, now: start))
        #expect(allowed(&limiter, .aiNewTarget, now: day(1)))
        #expect(allowed(&limiter, .proxyDown, now: start))
        #expect(!allowed(&limiter, .proxyDown, now: start.addingTimeInterval(599)))
        #expect(allowed(&limiter, .proxyDown, now: start.addingTimeInterval(600)))
    }

    @Test("incognito notes nothing") @MainActor func incognito() {
        let store = Store()
        var reminded = 0
        store.onReminder = { _ in reminded += 1 }
        store.noteProxyDown("127.0.0.1:1")
        #expect(reminded == 1)
        store.dispatch(.setIncognito(true, now: Date()))
        store.noteProxyDown("127.0.0.1:1")
        store.noteSigner(.unidentified, path: "/x", app: ProcessID("x"), name: nil)
        store.dispatch(.connectionEventsReceived([entry("1", Self.telemetry, at: Date())]))
        #expect(reminded == 1)
    }
}
