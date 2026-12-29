import Testing
@testable import Core

@Suite("Reducer — dynamic process-origin exclusion discovery")
struct ProcessOriginExclusionReducerTests {

    @Test("default state has no dynamic origin-exclusion discovery")
    func defaultEmpty() {
        #expect(AppState().dynamicOriginExclusion == OriginExclusionDiscovery())
    }

    @Test("proxyProcessIdentitiesResolved sets the discovery and emits applyProcessOriginExclusions")
    func resolvedSetsStateAndPushes() {
        let discovery = OriginExclusionDiscovery(
            identifiers: ["com.example.xray", "com.example.v2ray"],
            executablePaths: ["/usr/local/bin/xray"]
        )
        let (state, effects) = Reducer.reduce(AppState(), .proxyProcessIdentitiesResolved(discovery))
        #expect(state.dynamicOriginExclusion == discovery)
        #expect(effects == [.applyProcessOriginExclusions(discovery)])
    }

    @Test("resolving the same discovery again is a no-op, no duplicate push")
    func unchangedIsNoOp() {
        let discovery = OriginExclusionDiscovery(identifiers: ["com.example.xray"])
        var (state, _) = Reducer.reduce(AppState(), .proxyProcessIdentitiesResolved(discovery))
        let effects: [Effect]
        (state, effects) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(discovery))
        #expect(state.dynamicOriginExclusion == discovery)
        #expect(effects.isEmpty)
    }

    @Test("resolving an empty discovery clears previously discovered data and pushes the clear")
    func resolvingEmptyClears() {
        var (state, _) = Reducer.reduce(
            AppState(), .proxyProcessIdentitiesResolved(OriginExclusionDiscovery(identifiers: ["com.example.xray"]))
        )
        let effects: [Effect]
        (state, effects) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(OriginExclusionDiscovery()))
        #expect(state.dynamicOriginExclusion == OriginExclusionDiscovery())
        #expect(effects == [.applyProcessOriginExclusions(OriginExclusionDiscovery())])
    }

    @Test("a discovery that only changes executablePaths still counts as changed and pushes")
    func pathsOnlyChangeStillPushes() {
        var (state, _) = Reducer.reduce(
            AppState(), .proxyProcessIdentitiesResolved(OriginExclusionDiscovery(identifiers: ["com.example.xray"]))
        )
        let updated = OriginExclusionDiscovery(identifiers: ["com.example.xray"], executablePaths: ["/usr/local/bin/xray"])
        let effects: [Effect]
        (state, effects) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(updated))
        #expect(state.dynamicOriginExclusion == updated)
        #expect(effects == [.applyProcessOriginExclusions(updated)])
    }

    // MARK: - 代理重启

    private static let port: UInt16 = 9099
    private func found(_ pid: Int32, startedAt: UInt64) -> OriginExclusionDiscovery {
        OriginExclusionDiscovery(
            executablePaths: ["/opt/node"],
            processes: [LocalProxyProcess(port: Self.port, pid: pid, startedAt: startedAt, executablePath: "/opt/node")]
        )
    }
    private func using(_ host: String, port: UInt16 = port) -> AppState {
        let id = ProxyServerID("p")
        return AppState(proxyServers: [id: ProxyServer(id: id, host: host, port: port)], activeProxyServerID: id)
    }

    @Test("端口上暂时没人监听:旧结果留着,等新进程出现再换")
    func restartKeepsLastKnown() {
        var (state, effects) = Reducer.reduce(using("127.0.0.1"), .proxyProcessIdentitiesResolved(found(10, startedAt: 1)))
        (state, effects) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(OriginExclusionDiscovery()))
        #expect(state.dynamicOriginExclusion == found(10, startedAt: 1))
        #expect(effects.isEmpty)
        (state, effects) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(found(11, startedAt: 2)))
        #expect(state.dynamicOriginExclusion == found(11, startedAt: 2))
        #expect(effects == [state.originExclusionsPush])
    }

    @Test("同一个进程号、不同启动时间:是新进程,要重新下发")
    func reusedPidPushes() {
        var (state, effects) = Reducer.reduce(using("127.0.0.1"), .proxyProcessIdentitiesResolved(found(10, startedAt: 1)))
        (state, effects) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(found(10, startedAt: 2)))
        #expect(effects == [state.originExclusionsPush])
    }

    @Test("换成远程代理或另一个端口:旧结果清掉", arguments: [("proxy.example.com", UInt16(9099)), ("127.0.0.1", 1080)])
    func switchingProxyClears(host: String, port: UInt16) {
        var state = using(host, port: port)
        state.dynamicOriginExclusion = found(10, startedAt: 1)
        (state, _) = Reducer.reduce(state, .proxyProcessIdentitiesResolved(OriginExclusionDiscovery()))
        #expect(state.dynamicOriginExclusion == OriginExclusionDiscovery())
    }
}
