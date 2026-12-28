import SwiftUI
import Testing
import Core
import AppFeature
@testable import appidge

/// One serialized root: the screens share the settings and the keyboard focus of the host.
@Suite("UI", .serialized) enum UITests {}

extension UITests {
    @MainActor @Suite("Reminders") struct RemindersUI {
        private static let claude = "com.anthropic.claude-code", telemetry = "http-intake.logs.us5.datadoghq.com"
        init() { useEmptySettings() }

        private func eventLog(_ store: Store, draft: Binding<ProxyMatchRule?> = .constant(nil)) -> Screen {
            UserDefaults.standard.set(true, forKey: "eventLogExpanded")
            return Screen(EventLogPane(store: store, covered: 0, draft: draft) { _ in }, size: NSSize(width: 1000, height: 260))
        }

        private func sendTelemetry(_ store: Store) {
            store.dispatch(.connectionEventsReceived([connection("1", app: Self.claude, host: Self.telemetry)]))
        }

        @Test("telemetry shows in the event log; its button only opens a filled-in form") func writeRule() async {
            let store = setup()
            sendTelemetry(store)
            var draft: ProxyMatchRule?
            let screen = eventLog(store, draft: Binding(get: { draft }, set: { draft = $0 }))
            await screen.wait(for: "在发遥测：\(Self.telemetry)")
            await screen.wait(for: "写规则…")
            await screen.press("写规则…")
            #expect(store.state.rules == [rule("all")], "nothing is added by the click")
            #expect(draft?.appPattern == Self.claude)
            #expect(draft?.hostPattern == Self.telemetry)
            #expect(draft?.action == .proxied)
        }

        @Test("the form starts at proxy with the app and target filled in, and adds after confirming") func form() async throws {
            let store = setup()
            sendTelemetry(store)
            let event = try #require(store.journal.events.first { $0.kind == .telemetry })
            let screen = Screen(MatchRuleSheet(store: store, editing: nil, draft: EventText.draft(event)), size: NSSize(width: 430, height: 360))
            await screen.wait(for: Self.telemetry)
            #expect(store.state.rules.count == 1)
            await screen.press("拦截")
            await screen.press("添加")
            #expect(store.state.rules.first?.action == .block)
            #expect(store.state.rules.first?.hostPattern == Self.telemetry)
            #expect(store.state.rules.first?.id != RuleID("draft"))
            #expect(EventText.isBlocked(event, store.state))
        }

        @Test("switched-off kinds aren't counted, and folding the log marks the rest as seen") func pending() async {
            let store = setup()
            sendTelemetry(store)
            #expect(EventText.pendingCount(store) == 1)
            ReminderSettings.set(.aiTelemetry, false)
            #expect(EventText.pendingCount(store) == 0)
            ReminderSettings.set(.aiTelemetry, true)
            let screen = eventLog(store)
            await screen.wait(for: "事件日志")
            await screen.press("事件日志")
            #expect(EventText.pendingCount(store) == 0)
        }

        @Test("settings: six kinds, the first-use one off, and switches stick") func settings() async {
            let center = FakeNotifications(), reminders = Reminders(center: center)
            let screen = Screen(ReminderSettingsPage(reminders: reminders).modifier(SettingsForm()), size: NSSize(width: 620, height: 620))
            for text in ["代理连不上或没有回应", "AI 工具连了没见过的目标", "AI 工具在发遥测", "上传量不寻常", "应用签名变了", "普通应用第一次联网",
                         "只提醒，不会自动拦截"] { await screen.wait(for: text) }
            #expect(ReminderKind.allCases.filter(ReminderSettings.isOn) == ReminderKind.allCases.filter { $0 != .firstSeen })
            let switches = screen.views(NSSwitch.self)
            #expect(switches.map(\.state) == [.on, .on, .on, .on, .on, .off])
            switches.last?.performClick(nil)
            await screen.wait("the switch") { ReminderSettings.isOn(.firstSeen) }
            await screen.wait(for: "发一条试试")
            await screen.press("发一条试试")
            for _ in 0..<50 where await center.posted.isEmpty { await screen.settle() }
            #expect(await center.posted.map(\.title) == ["提醒会这样出现"])
            let scroll = screen.views(NSScrollView.self).first
            #expect((scroll?.documentView?.frame.height ?? 0) <= (scroll?.contentSize.height ?? 0) + 1, "fits without scrolling")
        }

        @Test("without permission the page asks for it, and says when it was turned off") func permission() async {
            let ask = Screen(ReminderSettingsPage(reminders: Reminders(center: FakeNotifications(.unknown))), size: NSSize(width: 620, height: 620))
            await ask.press("允许…")
            await ask.wait(for: "发一条试试")
            let off = Screen(ReminderSettingsPage(reminders: Reminders(center: FakeNotifications(.denied))), size: NSSize(width: 620, height: 620))
            await off.wait(for: "系统设置里关掉了")
        }

        @Test("notifications follow the switches and never name anything in incognito") func deliver() async throws {
            let store = setup(), center = FakeNotifications(), reminders = Reminders(center: center)
            var events: [JournalEvent] = []
            store.onReminder = { events.append($0) }
            sendTelemetry(store)
            store.noteProxyDown("home.example.com:1080")
            #expect(events.map(\.kind) == [.telemetry, .proxyDown])
            for event in events { await reminders.deliver(event, in: store.state) }
            #expect(await center.posted.map(\.body) == ["在发遥测：\(Self.telemetry)，当天 1 次", "home.example.com:1080 连不上。走代理的连接会断开，不会改成直连。"])
            ReminderSettings.set(.aiTelemetry, false)
            await reminders.deliver(events[0], in: store.state)
            #expect(await center.posted.count == 2)
            let quiet = FakeNotifications()
            await Reminders(center: quiet).deliverUnnamedProxyDown()
            #expect(await quiet.posted.first?.app.isEmpty == true)
            #expect(await quiet.posted.first?.body.contains("example") == false)
        }

        @Test("signatures: Apple's, a developer's, none") func signer() throws {
            #expect(SignerInspector.signer(at: "/usr/bin/curl") == .apple)
            #expect(SignerInspector.signer(at: "/nonexistent") == nil)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            try Data("#!/bin/sh\n".utf8).write(to: file)
            #expect(SignerInspector.signer(at: file.path) == .unidentified)
        }
    }
}
