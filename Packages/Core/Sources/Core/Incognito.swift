import Foundation

/// 无痕模式:规则、代理照常,流量记录只留在内存里。
extension Reducer {
    static func reduceIncognito(_ state: AppState, _ action: Action) -> (AppState, [Effect])? {
        var state = state
        switch action {
        case .setIncognito(let isOn, let now):
            guard isOn != state.isIncognito else { return (state, []) }
            if let since = state.incognitoSince {
                state.connectionLog.removeAll { $0.openedAt >= since }
                state.processes = state.processes.filter { !state.unsavedProcesses.contains($0.key) }
                state.unsavedProcesses = []
                state.appCheck = nil
            }
            state.incognitoSince = isOn ? now : nil
            return (state, [.applyIncognito(isOn), .applyPacketCapture(state.capturesPackets)])
        case .clearHistory:
            state.connectionLog = []
            state.processes = state.processes.filter { $0.value.rule != .direct }
            state.unsavedProcesses = []
            state.appCheck = nil
            return (state, [.clearConnectionLogFile, .clearExtensionHistory])
        default:
            return nil
        }
    }

    /// 流量带来的新应用记为「不存盘」;用户亲自处理过的(扫描到、定了规则)留下。
    static func trackUnsaved(from old: AppState, to new: AppState, _ action: Action) -> AppState {
        var state = new
        switch action {
        case .connectionEventsReceived where new.isIncognito && new.processes.count != old.processes.count:
            state.unsavedProcesses.formUnion(new.processes.keys.filter { old.processes[$0] == nil })
        case .assignRule(let id, _, _), .processDiscovered(let id, _, _):
            state.unsavedProcesses.remove(id)
        case .directoryScanned(let entries):
            state.unsavedProcesses.subtract(entries.map(\.id))
        default: break
        }
        return state
    }
}
