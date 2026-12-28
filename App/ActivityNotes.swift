import Core
import AppFeature

/// Writes what appidge itself did into the event log: takeover on and off, proxy and rule changes.
@MainActor
enum ActivityNotes {
    private static var lastTakeover: JournalEvent.Note?

    /// Nil while it is still undecided, such as during launch.
    static func takeover(_ state: AppState) -> JournalEvent.Note? {
        guard state.isLicenseActive else { return nil }
        if TakeoverStatus.shared.isStopped { return .takeoverOff }
        switch state.extensionActivation {
        case .active: return state.isXPCChannelBroken || !state.isEngineHealthy ? .takeoverBroken : .takeoverOn
        case .activePendingReboot: return .takeoverOn
        default: return nil
        }
    }

    static func record(_ takeover: JournalEvent.Note, in store: Store) {
        guard takeover != lastTakeover else { return }
        lastTakeover = takeover
        store.note(takeover)
    }

    static func record(_ action: Core.Action, in store: Store) {
        switch action {
        case .addMatchRule(let rule): store.note(.rulesAdded, rule.appPattern, target: rule.hostPattern)
        case .importMatchRules(let rules) where !rules.isEmpty: store.note(.rulesAdded, count: rules.count)
        case .removeMatchRule: store.note(.rulesRemoved)
        case .removeMatchRules(let ids) where !ids.isEmpty: store.note(.rulesRemoved, count: ids.count)
        case .updateMatchRule, .setMatchRuleEnabled, .reorderMatchRules: store.note(.rulesChanged)
        case .setActiveProxyServer(let id): store.note(.proxyChanged, id.flatMap { store.state.proxyServers[$0] }.map { "\($0.host):\($0.port)" } ?? "")
        default: break
        }
    }
}
