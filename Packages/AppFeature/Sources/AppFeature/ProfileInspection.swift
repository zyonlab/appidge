import Foundation
import Core

/// What would go wrong if this profile were loaded. Reachability is probed separately by the app.
public enum ProfileIssue: Sendable, Equatable {
    /// The proxy has a user name but its password isn't on this Mac.
    case missingPassword(PersistedProxyServer)
    /// The rule names a proxy the profile doesn't contain. Its connections fail; they never go direct.
    case missingProxy(ProxyMatchRule)
    /// Rules say "proxy" but no proxy is selected.
    case noProxySelected
    /// Rules that can never be reached because an earlier one covers them.
    case shadowedRules(Int)

    public var isError: Bool { if case .shadowedRules = self { false } else { true } }
}

/// What a person would notice between two setups.
public struct ProfileChange: Sendable, Equatable {
    public var rules = 0
    public var proxies = 0
    public var rulesEdited = false
    public var proxiesEdited = false
    public var exitChanged = false

    public var isEmpty: Bool { self == ProfileChange() }
}

public extension PersistedConfiguration {
    func issues(hasPassword: (PersistedProxyServer) -> Bool) -> [ProfileIssue] {
        var found = proxyServers.filter { !($0.username ?? "").isEmpty && !hasPassword($0) }.map(ProfileIssue.missingPassword)
        let servers = Set(proxyServers.map(\.id)), proxied = matchRules.filter { $0.isEnabled && $0.action == .proxied }
        found += proxied.filter { rule in rule.proxyServerID.map { !servers.contains($0.value) } ?? false }.map(ProfileIssue.missingProxy)
        if proxied.contains(where: { $0.proxyServerID == nil }), exitServerIDs.isEmpty { found.append(.noProxySelected) }
        let shadowed = matchRules.indices.count { RuleInspection.shadowingRule(of: $0, in: matchRules) != nil }
        if shadowed > 0 { found.append(.shadowedRules(shadowed)) }
        return found
    }

    /// The proxies "go through the proxy" rules really use, in order. Unknown ids are dropped.
    var exitServerIDs: [String] {
        let servers = Set(proxyServers.map(\.id))
        let ordered = proxyRoutingMode.orderedServerIDs.map(\.value).filter(servers.contains)
        return ordered.isEmpty ? [activeProxyServerID].compactMap(\.self).filter(servers.contains) : ordered
    }

    /// How `self` differs from `saved`. Discovered apps change all the time and don't count.
    func change(from saved: PersistedConfiguration) -> ProfileChange {
        var change = ProfileChange()
        change.rules = matchRules.count - saved.matchRules.count
        change.proxies = proxyServers.count - saved.proxyServers.count
        change.rulesEdited = change.rules == 0 && matchRules != saved.matchRules
        change.proxiesEdited = change.proxies == 0 && Set(proxyServers.map(\.identity)) != Set(saved.proxyServers.map(\.identity))
        change.exitChanged = proxyRoutingMode != saved.proxyRoutingMode || activeProxyServerID != saved.activeProxyServerID
        return change
    }

    /// For a file that leaves this Mac: no password (never stored here), no list of installed apps, nothing learned locally.
    var portable: PersistedConfiguration {
        var copy = self
        copy.catalog = [:]
        copy.processes = [:]
        copy.loopAutoExclusions = OriginExclusionDiscovery()
        copy.udpPolicy = nil
        copy.hasCompletedOnboarding = true
        return copy
    }
}

private extension PersistedProxyServer {
    var identity: String { "\(id)|\(host)|\(port)|\(kind)|\(username ?? "")" }
}
