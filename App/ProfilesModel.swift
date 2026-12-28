import Foundation
import Observation
import Core
import AppFeature

/// Saved profiles: named snapshots of the proxies, rules and exit. Loading one replaces the running setup;
/// the running setup itself keeps being saved to `config.json` as before.
@MainActor
@Observable
final class ProfilesModel {
    enum Failure: Equatable { case notSaved, unreadableFile }

    /// Whether each proxy answers. Filled in by ``check(_:)``.
    enum Reach: Equatable { case checking, reachable(Int), unreachable }

    private(set) var collection = ProfileCollection()
    /// The library file was unreadable and has been kept here.
    private(set) var damagedCopy: URL?
    private(set) var issues: [String: [ProfileIssue]] = [:]
    private(set) var reach: [String: Reach] = [:]
    var failure: Failure?
    private let store: Store
    private let profileStore: any ProfileStoring
    private let credentialStore: any CredentialStore
    private let probe: any ProxyReachabilityProbe

    init(
        store: Store, profileStore: any ProfileStoring, credentialStore: any CredentialStore,
        probe: any ProxyReachabilityProbe = NWConnectionProxyProbe()
    ) {
        self.store = store
        self.profileStore = profileStore
        self.credentialStore = credentialStore
        self.probe = probe
    }

    /// Fills the list at launch; the running setup isn't touched.
    func loadLibrary() async {
        let library = await profileStore.loadLibrary()
        collection = library.collection
        damagedCopy = library.damagedCopy
    }

    var current: PersistedConfiguration {
        var config = PersistedConfiguration(from: store.state)
        config.udpPolicy = nil // belongs to the whole app, not to a profile
        return config
    }

    /// What was changed since the active profile was saved or loaded. Nil = no active profile.
    var pendingChange: ProfileChange? { collection.activeConfiguration.map { current.change(from: $0) } }

    func profile(_ name: String) -> NamedProfile? { collection.profiles.first { $0.name == name } }

    /// Saves the running setup under a name (an existing profile of that name is updated) and marks it active.
    @discardableResult
    func saveCurrent(as name: String) async -> Bool {
        let config = current
        var updated = collection
        if profile(name) != nil { updated.updateConfiguration(named: name, to: config) } else { updated.add(name: name, configuration: config) }
        updated.setActive(name: name)
        guard await commit(updated) else { return false }
        await PersistedConfiguration.saveCredentials(from: Array(store.state.proxyServers.values), to: credentialStore)
        await inspect()
        return true
    }

    /// Replaces the running setup. If the current one was to be kept but couldn't be saved, nothing is replaced.
    @discardableResult
    func load(name: String, keepingCurrentAs backup: String? = nil) async -> Bool {
        if let backup, await !saveCurrent(as: backup) { return false }
        guard let profile = profile(name) else { return false }
        var updated = collection
        updated.setActive(name: name)
        guard await commit(updated) else { return false }
        let actions = await profile.configuration.restorationActions(rehydratingCredentialsFrom: credentialStore)
        store.dispatch(.resetState)
        for action in actions { store.dispatch(action) }
        store.dispatch(.appLaunched) // rescan installed apps
        // `resetState` closed the restore gate so a reconnect can't push a half-built setup. Open it, then push everything once.
        store.dispatch(.configurationReplayCompleted)
        store.dispatch(.resyncExtension)
        return true
    }

    func delete(name: String) async {
        var updated = collection
        updated.remove(name: name)
        if await commit(updated) { issues[name] = nil }
    }

    func rename(_ name: String, to newName: String) async {
        var updated = collection
        updated.rename(from: name, to: newName)
        if await commit(updated) { await inspect() }
    }

    func duplicate(_ name: String) async {
        guard let profile = profile(name) else { return }
        await add(profile.configuration, name: String(localized: "\(name) 副本"))
    }

    func exportedData(_ name: String) throws -> Data {
        guard let profile = profile(name) else { throw CocoaError(.fileNoSuchFile) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(NamedProfile(name: name, configuration: profile.configuration.portable))
    }

    /// Adds a profile from a file to the list. It isn't loaded.
    func importProfile(_ data: Data) async {
        guard let profile = try? JSONDecoder().decode(NamedProfile.self, from: data) else {
            failure = .unreadableFile
            return
        }
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        await add(profile.configuration.portable, name: name.isEmpty ? String(localized: "导入的档案") : String(name.prefix(60)))
    }

    private func add(_ configuration: PersistedConfiguration, name: String) async {
        var unique = name, number = 2
        while profile(unique) != nil { (unique, number) = ("\(name) \(number)", number + 1) }
        var updated = collection
        updated.add(name: unique, configuration: configuration)
        if await commit(updated) { await inspect() }
    }

    /// Memory follows the disk: a list that wasn't written must not look saved.
    private func commit(_ updated: ProfileCollection) async -> Bool {
        do {
            try await profileStore.save(updated)
            collection = updated
            failure = nil
            return true
        } catch {
            failure = .notSaved
            return false
        }
    }

    // MARK: Checks

    /// Static checks for every profile. Reads the Keychain, never the network.
    func inspect() async {
        var found: [String: [ProfileIssue]] = [:]
        for profile in collection.profiles {
            var known = Set<String>()
            for server in profile.configuration.proxyServers where await credentialStore.password(for: ProxyServerID(server.id)) != nil {
                known.insert(server.id)
            }
            found[profile.name] = profile.configuration.issues { known.contains($0.id) }
        }
        issues = found
    }

    /// Connects once to each proxy of this profile that is reached from this Mac directly.
    func check(_ name: String) async {
        guard let config = profile(name)?.configuration else { return }
        let servers = Self.probed(config)
        for server in servers { reach[server.id] = .checking }
        await inspect()
        await withTaskGroup(of: (String, Reach).self) { group in
            for server in servers {
                group.addTask { [probe] in
                    let start = ContinuousClock.now
                    let isUp = await ProxyChecker.check(host: server.host, port: server.port, using: probe) == .reachable
                    return (server.id, isUp ? .reachable(max(1, Int((ContinuousClock.now - start) / .milliseconds(1)))) : .unreachable)
                }
            }
            for await (id, result) in group { reach[id] = result }
        }
    }

    /// In a chain only the first proxy can be reached from here; the others are behind it.
    static func probed(_ config: PersistedConfiguration) -> [PersistedProxyServer] {
        guard case .chain(let ids) = config.proxyRoutingMode else { return config.proxyServers }
        let behind = Set(ids.dropFirst().map(\.value))
        return config.proxyServers.filter { !behind.contains($0.id) }
    }
}
