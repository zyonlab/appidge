import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("Profile checks") struct ProfileInspectionTests {
    private func server(_ id: String, user: String? = nil) -> PersistedProxyServer {
        PersistedProxyServer(id: id, host: "\(id).example.com", port: 1080, kind: .socks5, username: user)
    }

    private func rule(_ id: String, app: String = "*", via: String? = nil, action: ProxyRule = .proxied) -> ProxyMatchRule {
        ProxyMatchRule(id: RuleID(id), appPattern: app, hostPattern: "*", portRange: nil, action: action, proxyServerID: via.map { ProxyServerID($0) })
    }

    @Test("a healthy profile has no issues") func healthy() {
        let config = PersistedConfiguration(proxyServers: [server("a", user: "u")], activeProxyServerID: "a", matchRules: [rule("1")])
        #expect(config.issues { _ in true }.isEmpty)
    }

    @Test("missing password, missing proxy, nothing selected and unreachable rules are all found") func issues() {
        let lost = rule("2", app: "git", via: "gone")
        let config = PersistedConfiguration(proxyServers: [server("a", user: "u"), server("b")], activeProxyServerID: "gone",
                                            matchRules: [lost, rule("1"), rule("3", app: "x", action: .direct)])
        #expect(config.issues { _ in false } == [.missingPassword(server("a", user: "u")), .missingProxy(lost), .noProxySelected, .shadowedRules(1)])
    }

    @Test("a disabled rule isn't checked") func disabled() {
        var lost = rule("2", via: "gone")
        lost.isEnabled = false
        #expect(PersistedConfiguration(matchRules: [lost]).issues { _ in true }.isEmpty)
    }

    @Test("changes count rules and proxies, and ignore discovered apps") func changes() {
        let saved = PersistedConfiguration(proxyServers: [server("a")], activeProxyServerID: "a", matchRules: [rule("1")])
        var now = saved
        now.processes = [ProcessID("x"): MonitoredProcess(id: ProcessID("x"), displayName: "X", executablePath: "/x")]
        #expect(now.change(from: saved).isEmpty)
        now.matchRules.append(rule("2", app: "b"))
        now.proxyServers.append(server("b"))
        #expect(now.change(from: saved) == { var change = ProfileChange(); change.rules = 1; change.proxies = 1; return change }())
        now = saved
        now.matchRules[0].action = .direct
        now.activeProxyServerID = nil
        #expect(now.change(from: saved) == { var change = ProfileChange(); change.rulesEdited = true; change.exitChanged = true; return change }())
    }

    @Test("an exported profile carries no app list and still loads past onboarding") func portable() throws {
        var config = PersistedConfiguration(proxyServers: [server("a", user: "u")], matchRules: [rule("1")])
        config.processes = [ProcessID("x"): MonitoredProcess(id: ProcessID("x"), displayName: "X", executablePath: "/Users/someone/x")]
        let data = try JSONEncoder().encode(NamedProfile(name: "P", configuration: config.portable))
        #expect(String(bytes: data, encoding: .utf8)?.contains("someone") == false)
        #expect(try JSONDecoder().decode(NamedProfile.self, from: data).configuration.hasCompletedOnboarding)
    }

    @Test("a damaged config.json is kept aside") func damagedConfig() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("config.json"), store = FilePersistenceStore(fileURL: url)
        try Data("{".utf8).write(to: url)
        #expect(await store.load() == nil)
        await store.save(PersistedConfiguration())
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }
}
