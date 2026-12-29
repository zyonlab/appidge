import Testing
@testable import Core

@Suite("绕圈提醒:只提醒,不改任何应用的走向;忽略过的不再弹")
struct LoopWarningReducerTests {
    private func raise(_ state: AppState, _ signature: String = "claude → 1.2.3.4:443") -> (AppState, [Effect]) {
        Reducer.reduce(state, .loopWarningRaised(signature: signature))
    }

    @Test("只弹提醒,不下发任何东西")
    func onlyWarns() {
        let (state, effects) = raise(AppState())
        #expect(state.loopWarning == "claude → 1.2.3.4:443")
        #expect(state.dynamicOriginExclusion == OriginExclusionDiscovery())
        #expect(effects.isEmpty)
    }

    @Test("忽略过的不再弹,新的照常提醒")
    func dismissed() {
        var (state, _) = raise(AppState())
        (state, _) = Reducer.reduce(state, .dismissLoopWarning)
        #expect(state.loopWarning == nil)
        (state, _) = raise(state)
        #expect(state.loopWarning == nil)
        (state, _) = raise(state, "node → 5.6.7.8:443")
        #expect(state.loopWarning == "node → 5.6.7.8:443")
    }

    @Test("没有提醒时忽略:什么都不记")
    func dismissWithoutWarningIsNoOp() {
        let (state, _) = Reducer.reduce(AppState(), .dismissLoopWarning)
        #expect(state.dismissedLoopSignatures.isEmpty)
    }
}
