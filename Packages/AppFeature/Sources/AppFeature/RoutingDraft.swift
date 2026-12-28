import Core

/// 「代理」页上还没应用的路由选择。切标签、勾选、拖动只改它,点「应用」才真正生效。
public struct RoutingDraft: Sendable, Equatable {
    public private(set) var kind: RoutingModeKind
    /// 参与的代理(按顺序)。切到单台时也留着,切回来不用重选。
    public private(set) var members: [ProxyServerID]
    /// 单台用哪一台。
    public var activeID: ProxyServerID?

    public init(_ state: AppState) {
        kind = RoutingModeKind(state.proxyRoutingMode)
        members = state.proxyRoutingMode.orderedServerIDs.filter { state.proxyServers[$0] != nil }
        activeID = state.activeProxyServerID
    }

    public var mode: ProxyRoutingMode { kind.mode(carrying: members) }

    /// 还没选过参与的代理时默认全部参与,使用中的排第一,不留一条空链。
    public mutating func select(_ kind: RoutingModeKind, available: [ProxyServerID]) {
        self.kind = kind
        guard kind != .single, members.isEmpty else { return }
        members = available.filter { $0 == activeID } + available.filter { $0 != activeID }
    }

    public mutating func toggle(_ id: ProxyServerID) {
        members = mode.togglingMember(id, included: !members.contains(id)).orderedServerIDs
    }

    /// 没参与的排在后面,没有次序可调。
    public mutating func move(from: Int, to target: Int) {
        guard members.indices.contains(from) else { return }
        members.insert(members.remove(at: from), at: max(0, min(target, members.count)))
    }

    /// 去掉期间被删的代理。
    public func pruned(_ state: AppState) -> RoutingDraft {
        var copy = self
        copy.members.removeAll { state.proxyServers[$0] == nil }
        if let activeID, state.proxyServers[activeID] == nil { copy.activeID = state.activeProxyServerID }
        return copy
    }

    public func isApplied(in state: AppState) -> Bool { actions(for: state).isEmpty }

    /// 应用后至少有一台代理可用。
    public var canApply: Bool { kind == .single ? activeID != nil : !members.isEmpty }

    /// 应用要发的动作;和当前一样就是空的。
    public func actions(for state: AppState) -> [Action] {
        let live = RoutingDraft(state)
        var actions: [Action] = []
        if kind == .single, activeID != live.activeID { actions.append(.setActiveProxyServer(activeID)) }
        if mode != live.mode { actions.append(.setProxyRoutingMode(mode)) }
        return actions
    }
}
