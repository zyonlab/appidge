import Foundation
import Core

/// Reads rules a person converted into appidge's own JSON format (see ``example``).
/// Never guesses: a rule that can't be read exactly is listed with the reason instead of being widened.
public struct RuleImport: Sendable, Equatable {
    public enum Failure: Error, Equatable { case notJSON, noRules }

    public enum Reason: Sendable, Equatable, CaseIterable {
        case noApp, noHost, hostHasScheme, addressRange, badHost, badPort, badAction, badLaunched, duplicate
    }

    public struct Skipped: Sendable, Equatable, Identifiable {
        /// 1-based position in the file.
        public let id: Int
        public let app: String
        public let host: String
        public let reason: Reason
    }

    /// In file order: the first one ends up on top.
    public private(set) var rules: [ProxyMatchRule] = []
    public private(set) var skipped: [Skipped] = []
    /// 1-based position in ``rules`` of a rule that matches everything, so nothing after it is ever reached.
    public private(set) var catchAll: Int?

    public static let example = """
    {
      "rules": [
        { "app": "com.google.Chrome", "host": "*.example.com", "port": "443", "action": "block" },
        { "app": "com.apple.curl", "host": "api.example.com", "action": "proxy" },
        { "app": "com.googlecode.iterm2", "includeLaunched": true, "host": "*", "action": "proxy" },
        { "app": "*", "host": "printer.example.net", "port": "9100-9103", "action": "direct" }
      ]
    }
    """

    private struct Key: Hashable {
        let app: String, launched: Bool, host: String, ports: ClosedRange<UInt16>?
        init(_ rule: ProxyMatchRule) {
            (app, launched) = (rule.appPattern.lowercased(), rule.includesLaunched)
            (host, ports) = (rule.hostPattern.lowercased(), rule.portRange)
        }
    }

    public init(_ data: Data, existing: [ProxyMatchRule], makeID: () -> String = { UUID().uuidString }) throws {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { throw Failure.notJSON }
        guard let list = json as? [Any] ?? (json as? [String: Any])?["rules"] as? [Any], !list.isEmpty else { throw Failure.noRules }
        var seen = Set(existing.map(Key.init))
        for (index, item) in list.enumerated() {
            let fields = item as? [String: Any] ?? [:]
            let app = Self.text(fields["app"]), host = Self.text(fields["host"])
            switch Self.read(app: app, host: host, port: Self.text(fields["port"]), action: Self.text(fields["action"]), id: makeID()) {
            case .failure(let reason):
                skipped.append(Skipped(id: index + 1, app: app, host: host, reason: reason))
            case .success(var rule):
                guard let launched = Self.flag(fields["includeLaunched"]) else {
                    skipped.append(Skipped(id: index + 1, app: app, host: host, reason: .badLaunched))
                    continue
                }
                rule.includesLaunched = launched && app != "*" // Any app already includes them.
                guard seen.insert(Key(rule)).inserted else {
                    skipped.append(Skipped(id: index + 1, app: app, host: host, reason: .duplicate))
                    continue
                }
                rules.append(rule)
                if catchAll == nil, app == "*", host == "*", rule.portRange == nil { catchAll = rules.count }
            }
        }
    }

    private static func text(_ value: Any?) -> String {
        switch value {
        case let text as String: text.trimmingCharacters(in: .whitespacesAndNewlines)
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }

    /// nil = present but not true or false.
    private static func flag(_ value: Any?) -> Bool? {
        guard let value else { return false }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func read(app: String, host: String, port: String, action: String, id: String) -> Result<ProxyMatchRule, Reason> {
        guard !app.isEmpty else { return .failure(.noApp) }
        guard !host.isEmpty else { return .failure(.noHost) }
        guard !host.contains("://") else { return .failure(.hostHasScheme) }
        guard host.range(of: #"/\d+$"#, options: .regularExpression) == nil else { return .failure(.addressRange) }
        guard host.rangeOfCharacter(from: CharacterSet(charactersIn: "/,;").union(.whitespacesAndNewlines)) == nil else { return .failure(.badHost) }
        guard let ports = ports(port) else { return .failure(.badPort) }
        let actions: [String: ProxyRule] = ["proxy": .proxied, "direct": .direct, "block": .block]
        guard let action = actions[action.lowercased()] else { return .failure(.badAction) }
        return .success(ProxyMatchRule(id: RuleID(id), appPattern: app, hostPattern: host.lowercased(), portRange: ports, action: action))
    }

    /// Outer nil = unreadable, inner nil = any port.
    private static func ports(_ text: String) -> ClosedRange<UInt16>?? {
        if text.isEmpty { return .some(nil) }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { UInt16($0.trimmingCharacters(in: .whitespaces)) }
        guard (1...2).contains(parts.count), let low = parts[0], let high = parts[parts.count - 1], low > 0, low <= high else { return nil }
        return .some(low...high)
    }
}
extension RuleImport.Reason: Error {}
