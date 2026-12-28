import Foundation
import Core

/// What a reminder is about. Raw values are used as settings keys, so never rename them.
public enum ReminderKind: String, Sendable, CaseIterable {
    case proxyDown, aiNewTarget, aiTelemetry, unusualUpload, signer, firstSeen

    /// Everyday apps go online for the first time all the time, so that one is off until asked for.
    public var isOnByDefault: Bool { self != .firstSeen }
}

/// AI tools we recognise, by code-signing identifier.
public enum AITool {
    private static let identifiers: Set<String> = [
        "com.anthropic.claude-code", "com.anthropic.claudefordesktop", "codex", "com.openai.codex", "com.openai.chat",
        "com.todesktop.230313mzl4w4u92" // Cursor
    ]

    public static func isKnown(_ app: ProcessID) -> Bool { identifiers.contains(app.value) }
}

/// Public addresses of analytics and error-reporting services.
enum TelemetryHosts {
    private static let domains = [
        "datadoghq.com", "datadoghq.eu", "sentry.io", "mixpanel.com", "segment.io", "amplitude.com", "posthog.com",
        "statsig.com", "statsigapi.net", "honeycomb.io", "bugsnag.com", "newrelic.com", "nr-data.net"
    ]

    static func contains(_ host: String) -> Bool {
        let host = host.lowercased()
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// Who signed an executable.
public enum AppSigner: Sendable, Equatable, Codable {
    case apple
    case developer(team: String)
    /// Unsigned, or signed without a developer identity.
    case unidentified

    public var team: String? { if case .developer(let team) = self { team } else { nil } }
}

/// Keeps system notifications rare. The event log still gets everything.
public struct ReminderLimiter: Sendable {
    /// Doubles with each reminder of the day up to the maximum, for a proxy that keeps coming and going.
    static let proxyInterval: TimeInterval = 600, maxProxyInterval: TimeInterval = 4 * 3600
    static let perDay = 3

    private var day = Date.distantPast
    private var sent: [ReminderKind: Int] = [:]
    private var lastProxyDown = Date.distantPast
    private let calendar: Calendar

    public init(calendar: Calendar = .current) { self.calendar = calendar }

    /// Returns whether this reminder may be shown now, and counts it if so.
    public mutating func allow(_ kind: ReminderKind, now: Date) -> Bool {
        let today = calendar.startOfDay(for: now)
        if today != day { (day, sent) = (today, [:]) }
        if kind == .proxyDown {
            let count = sent[kind, default: 0]
            let interval = min(Self.proxyInterval * pow(2, Double(max(count - 1, 0))), Self.maxProxyInterval)
            guard now.timeIntervalSince(lastProxyDown) >= interval else { return false }
            (lastProxyDown, sent[kind]) = (now, count + 1)
            return true
        }
        guard sent[kind, default: 0] < Self.perDay else { return false }
        sent[kind, default: 0] += 1
        return true
    }
}

extension JournalEvent {
    /// Which reminder setting covers this event right now; nil = only worth logging.
    public var reminder: ReminderKind? {
        switch kind {
        case .firstSeen: .firstSeen
        case .blocked, .note: nil
        case .largeSend: timesUsual.map { $0 >= TrafficJournal.unusualFactor } ?? true ? .unusualUpload : nil
        case .newTarget: .aiNewTarget
        case .telemetry: .aiTelemetry
        case .signerChanged, .unidentified: .signer
        case .proxyDown: .proxyDown
        }
    }
}
