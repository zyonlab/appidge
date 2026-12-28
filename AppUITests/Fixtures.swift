import Foundation
import Testing
import Core
import AppFeature
@testable import appidge

actor FakeNotifications: NotificationPosting {
    private(set) var posted: [ReminderMessage] = []
    private var state: NotificationPermission
    init(_ state: NotificationPermission = .allowed) { self.state = state }

    func permission() async -> NotificationPermission { state }
    func requestPermission() async -> NotificationPermission {
        state = .allowed
        return state
    }
    func post(_ message: ReminderMessage) async { posted.append(message) }
}

/// Fails every write while `isBroken`.
actor FlakyProfileStore: ProfileStoring {
    private var library: ProfileLibrary
    private var isBroken = false
    init(_ library: ProfileLibrary = ProfileLibrary()) { self.library = library }

    func setBroken(_ value: Bool) { isBroken = value }
    func loadLibrary() async -> ProfileLibrary { library }
    func save(_ collection: ProfileCollection) async throws {
        if isBroken { throw CocoaError(.fileWriteNoPermission) }
        library.collection = collection
    }
}

func rule(_ id: String, app: String = "*", host: String = "*", via: String? = nil, _ action: ProxyRule = .proxied) -> ProxyMatchRule {
    ProxyMatchRule(id: RuleID(id), appPattern: app, hostPattern: host, portRange: nil, action: action, proxyServerID: via.map { ProxyServerID($0) })
}

func proxy(_ id: String, user: String? = nil) -> ProxyServer {
    ProxyServer(id: ProxyServerID(id), host: "\(id).example.com", port: 1080, kind: .socks5, username: user, password: nil)
}

func connection(_ id: String, app: String, host: String, up: Int64 = 0, _ rule: ProxyRule = .proxied) -> ConnectionLogEntry {
    ConnectionLogEntry(id: id, processID: ProcessID(app), host: host, port: 443, rule: rule, proxyKind: .socks5, phase: .opened,
                       bytesUp: up, bytesDown: 0, openedAt: Date(), processDisplayName: app)
}

@MainActor
func setup(rules: [ProxyMatchRule] = [rule("all")], proxies: [ProxyServer] = [proxy("home")]) -> Store {
    var state = AppState(hasCompletedOnboarding: true, rules: rules)
    for proxy in proxies { state.proxyServers[proxy.id] = proxy }
    state.activeProxyServerID = proxies.first?.id
    return Store(initialState: state)
}

/// Settings of the test host only, emptied for each test.
@MainActor
func useEmptySettings() {
    let name = "appidge.uitests.\(UUID().uuidString)"
    ReminderSettings.defaults = UserDefaults(suiteName: name)!
    ReminderSettings.defaults.removePersistentDomain(forName: name)
}
