import Foundation
import Testing
@testable import Core

@Suite("无痕模式") struct IncognitoReducerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ id: String, app: String, at offset: TimeInterval = 1) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: ProcessID(app), host: "x.com", port: 443, rule: .direct, proxyKind: nil,
                           phase: .opened, bytesUp: 1, bytesDown: 1, openedAt: now.addingTimeInterval(offset))
    }

    private func reduce(_ state: AppState, _ actions: Action...) -> AppState { actions.reduce(state) { Reducer.reduce($0, $1).0 } }

    @Test("开关下发给扩展;抓包同时停用,关掉无痕后恢复原来的选择") func pushes() {
        let state = reduce(AppState(), .setPacketCaptureEnabled(true))
        let (on, effects) = Reducer.reduce(state, .setIncognito(true, now: now))
        #expect(on.isIncognito && on.isPacketCaptureEnabled)
        #expect(effects == [.applyIncognito(true), .applyPacketCapture(false)])
        #expect(Reducer.reduce(on, .setIncognito(true, now: now)).1.isEmpty)
        #expect(Reducer.reduce(on, .setIncognito(false, now: now)).1 == [.applyIncognito(false), .applyPacketCapture(true)])
        #expect(Reducer.reduce(on, .setPacketCaptureEnabled(true)).1 == [.applyPacketCapture(false)])
        var ready = on
        ready.isConfigurationReplayComplete = true
        let resync = Reducer.reduce(ready, .resyncExtension).1
        #expect(resync[1] == .applyIncognito(true), "只排在防环名单后面;扩展攒 10 秒才落盘,来得及")
        #expect(resync.contains(.applyPacketCapture(false)))
    }

    @Test("期间新认识的应用不存盘;用户给它定了规则就留下") func unsaved() {
        var state = reduce(AppState(), .processDiscovered(id: ProcessID("old"), displayName: "Old", executablePath: ""),
                           .setIncognito(true, now: now),
                           .connectionEventsReceived([entry("1", app: "old"), entry("2", app: "new"), entry("3", app: "ruled")]))
        #expect(state.unsavedProcesses == [ProcessID("new"), ProcessID("ruled")])
        state = reduce(state, .assignRule(processID: ProcessID("ruled"), rule: .proxied))
        #expect(state.unsavedProcesses == [ProcessID("new")])
    }

    @Test("关掉时,期间的连接和应用一起消失,之前的还在") func leaving() {
        let before = reduce(AppState(), .connectionEventsReceived([entry("1", app: "old", at: -5)]))
        let state = reduce(before, .setIncognito(true, now: now), .connectionEventsReceived([entry("2", app: "new")]),
                           .setIncognito(false, now: now.addingTimeInterval(9)))
        #expect(state.connectionLog.map(\.id) == ["1"])
        #expect(Set(state.processes.keys) == [ProcessID("old")])
        #expect(!state.isIncognito && state.unsavedProcesses.isEmpty)
    }

    @Test("清除以前的记录:表、磁盘日志、扩展日志都清,规则留着") func clearing() {
        let state = reduce(AppState(), .connectionEventsReceived([entry("1", app: "a"), entry("2", app: "b")]),
                           .assignRule(processID: ProcessID("b"), rule: .proxied))
        let (cleared, effects) = Reducer.reduce(state, .clearHistory)
        #expect(cleared.connectionLog.isEmpty)
        #expect(Set(cleared.processes.keys) == [ProcessID("b")])
        #expect(cleared.rules == state.rules)
        #expect(effects == [.clearConnectionLogFile, .clearExtensionHistory])
    }

    @Test("切换档案不会悄悄关掉无痕") func profileSwitch() {
        let state = reduce(AppState(), .setIncognito(true, now: now), .resetState)
        #expect(state.isIncognito)
    }
}
