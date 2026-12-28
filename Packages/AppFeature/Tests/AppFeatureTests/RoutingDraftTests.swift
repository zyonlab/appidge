import Testing
import Core
@testable import AppFeature

@Suite("RoutingDraft")
struct RoutingDraftTests {
    private let ids = ["a", "b", "c"].map { ProxyServerID($0) }

    private func state(_ mode: ProxyRoutingMode = .single, active: String? = "b") -> AppState {
        var state = AppState()
        for id in ids { state.proxyServers[id] = ProxyServer(id: id, host: id.value, port: 1, kind: .socks5) }
        state.activeProxyServerID = active.map { ProxyServerID($0) }
        state.proxyRoutingMode = mode
        return state
    }

    @Test("只看不应用:切过去再切回来,没有任何动作")
    func browsing() {
        let state = state()
        var draft = RoutingDraft(state)
        #expect(draft.isApplied(in: state))
        draft.select(.chain, available: ids)
        #expect(draft.members == [ids[1], ids[0], ids[2]])
        #expect(!draft.isApplied(in: state))
        draft.select(.single, available: ids)
        #expect(draft.isApplied(in: state))
    }

    @Test("勾选和顺序留在草稿里,应用时一次发出")
    func editing() {
        let state = state(.chain(ids))
        var draft = RoutingDraft(state)
        draft.toggle(ids[1])
        draft.move(from: 1, to: 0)
        #expect(draft.actions(for: state) == [.setProxyRoutingMode(.chain([ids[2], ids[0]]))])
        draft.select(.single, available: ids)
        draft.select(.failover, available: ids)
        #expect(draft.mode == .failover([ids[2], ids[0]]))
    }

    @Test("从代理链换到单台的另一台")
    func single() {
        let state = state(.chain(ids))
        var draft = RoutingDraft(state)
        draft.select(.single, available: ids)
        draft.activeID = ids[2]
        #expect(draft.actions(for: state) == [.setActiveProxyServer(ids[2]), .setProxyRoutingMode(.single)])
    }

    @Test("一台都没选不能应用;删掉的代理不留在草稿里")
    func empty() {
        var state = state(.chain([ids[0]]))
        var draft = RoutingDraft(state)
        draft.toggle(ids[0])
        #expect(!draft.canApply)
        draft.toggle(ids[2])
        #expect(draft.canApply)
        state.proxyServers[ids[2]] = nil
        #expect(!draft.pruned(state).canApply)
        #expect(!RoutingDraft(self.state(active: nil)).canApply)
    }
}
