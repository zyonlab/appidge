import AppKit
import Core
import AppFeature

/// One line of the log: something that changed, or a single connection.
enum EventLogRow: Identifiable, Equatable {
    case event(JournalEvent)
    case connection(ConnectionLogEntry)

    var id: String {
        switch self {
        case .event(let event): "event:\(event.id)"
        case .connection(let entry): "connection:\(entry.id)"
        }
    }

    var date: Date {
        switch self {
        case .event(let event): event.date
        case .connection(let entry): entry.openedAt
        }
    }

    var app: ProcessID {
        switch self {
        case .event(let event): event.processID
        case .connection(let entry): entry.processID
        }
    }

    var event: JournalEvent? { if case .event(let event) = self { event } else { nil } }

    /// Newest first. Blocked connections have their own lines, so the merged event would only repeat them.
    @MainActor static func all(_ store: Store) -> [EventLogRow] {
        let connections = store.state.connectionLog.map(Self.connection)
        let events = store.journal.events.filter { $0.kind != .blocked }.map(Self.event)
        return (events + connections).sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    @MainActor static func important(_ store: Store) -> [EventLogRow] { store.journal.events.map(Self.event) }

    @MainActor func line(_ state: AppState) -> LiveCellContent {
        switch self {
        case .event(let event): EventText.line(event, state, showsTime: false)
        case .connection(let entry): Self.line(entry, state)
        }
    }

    /// Who, where to, which way, and how it went. Only trouble is coloured.
    @MainActor private static func line(_ entry: ConnectionLogEntry, _ state: AppState) -> LiveCellContent {
        let outcome = ConnectionOutcome(entry)
        let isTrouble = outcome.color == Theme.block || outcome.color == Theme.observe && entry.rule != .observe
        var segments: [LiveCellContent.Segment] = []
        if let launcher = entry.launchChain.app { segments.append(.init(text: "\(launcher) › ", color: Theme.muted)) }
        segments.append(.init(text: entry.appName(in: state.catalog) + "  ", color: Theme.ink))
        segments.append(.init(text: "\(entry.displayHost):\(entry.port)  ", color: Theme.muted))
        if entry.rule == .direct || entry.rule == .proxied {
            segments.append(.init(text: RouteText.text(rule: entry.rule, kind: entry.proxyKind) + " · ", color: Theme.color(entry.rule)))
        }
        segments.append(.init(text: outcome.title, color: isTrouble ? outcome.color : Theme.muted))
        return LiveCellContent(
            segments: segments, icon: AppIconCache.iconOrPlaceholder(state.catalog[entry.processID]?.executablePath),
            tooltip: outcome.explanation
        )
    }
}
