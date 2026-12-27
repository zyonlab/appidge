import Core
import Foundation
import IPCContract
import Testing
@testable import AppFeature

@Suite("无痕模式:磁盘上留下什么") @MainActor struct IncognitoTests {
    private func entry(_ id: String, app: String, host: String, bytes: Int64 = 10, rule: Core.ProxyRule = .proxied) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: ProcessID(app), host: host, port: 443, rule: rule, proxyKind: nil,
                           phase: .opened, bytesUp: bytes, bytesDown: bytes, openedAt: Date())
    }

    private func savedText(_ journal: TrafficJournal) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        journal.save(to: url)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test("日记和配置里都没有应用名、目标;今天的总数照样累计") func disk() throws {
        let store = Store()
        store.dispatch(.connectionEventsReceived([entry("1", app: "com.before", host: "before.com")]))
        store.dispatch(.setIncognito(true, now: Date()))
        store.dispatch(.connectionEventsReceived([
            entry("2", app: "com.secret", host: "secret.com", bytes: 90 << 20),
            entry("observe:com.secret|secret.com|443", app: "com.secret", host: "secret.com", rule: .observe),
            entry("3", app: "com.secret", host: "secret.com", rule: .block)
        ]))
        let config = String(bytes: try JSONEncoder().encode(PersistedConfiguration(from: store.state)), encoding: .utf8) ?? ""
        for text in [try savedText(store.journal), config] {
            #expect(!text.contains("secret"))
            #expect(text.contains("com.before"))
        }
        #expect(store.journal.totalUsage(in: .today).all.up == 20 + (90 << 20))
        #expect(store.journal.usageByApp(in: .today).keys.map(\.value) == ["com.before"])
        #expect(store.state.connectionLog.count == 4, "屏幕上照常看得到")
    }

    @Test("平时也不把放行连接的目标写进账本") func observed() throws {
        var journal = TrafficJournal()
        journal.record([entry("observe:a|seen.com|443", app: "a", host: "seen.com", rule: .observe)], rules: [], now: Date())
        #expect(try !savedText(journal).contains("seen.com"))
    }

    @Test("原始日志不落盘,关掉后恢复") func rawLog() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = ConnectionLogFileStore(fileURL: url), store = Store(), transport = MockAppSideTransport()
        let receiver = IPCReceiver(store: store, transport: transport, connectionLogFileStore: file, coalesceWindow: .milliseconds(1))
        await receiver.start()
        store.dispatch(.setIncognito(true, now: Date()))
        await transport.simulateIncoming(event("hidden.com"))
        try await waitUntil { store.state.connectionLog.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await file.loadRecent(limit: 9).isEmpty)
        store.dispatch(.setIncognito(false, now: Date()))
        await transport.simulateIncoming(event("shown.com"))
        for _ in 0..<200 where await file.loadRecent(limit: 9).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await file.loadRecent(limit: 9).map(\.host) == ["shown.com"])
    }

    @Test("清除以前的记录:应用和事件没了,总数还在") func forget() throws {
        let store = Store()
        store.dispatch(.connectionEventsReceived([entry("1", app: "com.old", host: "old.com", rule: .block), entry("2", app: "com.old", host: "old.com")]))
        let total = store.journal.totalUsage(in: .all)
        #expect(!store.journal.events.isEmpty)
        store.dispatch(.clearHistory)
        #expect(store.journal.events.isEmpty && store.journal.usageByApp(in: .all).isEmpty)
        #expect(store.journal.totalUsage(in: .all) == total && total.all.up == 20)
        #expect(try !savedText(store.journal).contains("old"))
        #expect(store.state.connectionLog.isEmpty)
    }

    private func event(_ host: String) -> ExtensionToAppMessage {
        .connectionEvent(ConnectionEventDTO(
            id: host, processID: ProcessIdentifierDTO("app"), targetHost: host, targetPort: 443, rule: .proxied,
            proxyKind: .httpConnect, phase: .closed, bytesUp: 1, bytesDown: 1, openedAt: Date()
        ))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }
}
