import Foundation
import Testing
@testable import Core

@Suite("规则试算与遮挡") struct RuleInspectionTests {
    private func rule(
        _ id: String, _ app: String, _ host: String, _ port: ClosedRange<UInt16>? = nil, on: Bool = true
    ) -> ProxyMatchRule {
        ProxyMatchRule(id: RuleID(id), appPattern: app, hostPattern: host, portRange: port, action: .proxied, isEnabled: on)
    }

    @Test("取第一条三维都命中的启用规则") func firstMatch() {
        let rules = [rule("a", "com.a", "*", on: false), rule("b", "com.a", "*.x.com", 80...90), rule("c", "*", "*")]
        #expect(RuleInspection.firstMatch(app: "com.a", host: "www.x.com", port: 85, in: rules) == 1)
        #expect(RuleInspection.firstMatch(app: "com.a", host: "www.x.com", port: 443, in: rules) == 2)
        #expect(RuleInspection.firstMatch(app: "com.a", host: "www.x.com", port: 443, in: Array(rules.prefix(2))) == nil)
    }

    @Test("被更靠前、范围更大的启用规则挡住") func shadowed() {
        let rules = [rule("a", "*", "*.google.com", 443...443), rule("b", "com.a", "fonts.google.com", 443...443)]
        #expect(RuleInspection.shadowingRule(of: 1, in: rules) == 0)
        #expect(RuleInspection.shadowingRule(of: 0, in: rules) == nil)
    }

    @Test("端口更宽、规则停用、只部分重叠都不算挡住") func notShadowed() {
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("a", "*", "*", 443...443), rule("b", "com.a", "*")]) == nil)
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("a", "*", "*", on: false), rule("b", "com.a", "*")]) == nil)
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("a", "*", "*"), rule("b", "com.a", "*", on: false)]) == nil)
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("a", "com.a*", "*"), rule("b", "com.*", "*")]) == nil)
    }
}

@Suite("Rules that also cover launched processes")
struct LaunchedProcessRuleTests {
    private func rule(_ id: String, _ app: String, launched: Bool = false, host: String = "*", _ action: ProxyRule = .proxied) -> ProxyMatchRule {
        ProxyMatchRule(id: RuleID(id), appPattern: app, hostPattern: host, portRange: nil, action: action, includesLaunched: launched)
    }

    @Test("matches what the app starts, and only then") func match() {
        let rules = [rule("1", "iterm", launched: true)]
        #expect(RuleInspection.firstMatch(app: "python3", launchers: ["zsh", "iterm"], host: "a.com", port: 1, in: rules) == 0)
        #expect(RuleInspection.firstMatch(app: "python3", host: "a.com", port: 1, in: rules) == nil)
        #expect(RuleInspection.firstMatch(app: "python3", launchers: ["iterm"], host: "a.com", port: 1, in: [rule("1", "iterm")]) == nil)
    }

    @Test("an app-only rule doesn't shadow the wider one; any app does") func shadowing() {
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("1", "iterm"), rule("2", "iterm", launched: true)]) == nil)
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("1", "iterm", launched: true), rule("2", "iterm")]) == 0)
        #expect(RuleInspection.shadowingRule(of: 1, in: [rule("1", "*"), rule("2", "iterm", launched: true)]) == 0)
    }

    @Test("points out a launch-aware rule that would come first") func launchMatch() {
        let rules = [rule("1", "a", launched: true, host: "x.com"), rule("2", "iterm", launched: true), rule("3", "*")]
        #expect(RuleInspection.firstLaunchMatch(before: 2, host: "a.com", port: 1, in: rules) == 1)
        #expect(RuleInspection.firstLaunchMatch(before: 1, host: "a.com", port: 1, in: rules) == nil)
        #expect(RuleInspection.firstLaunchMatch(before: nil, host: "x.com", port: 1, in: rules) == 0)
    }

    @Test("old configurations decode, new ones round-trip") func coding() throws {
        let plain = try JSONEncoder().encode(rule("1", "a"))
        #expect(String(bytes: plain, encoding: .utf8)?.contains("launched") == false)
        #expect(try JSONDecoder().decode(ProxyMatchRule.self, from: plain) == rule("1", "a"))
        let wide = rule("1", "a", launched: true)
        #expect(try JSONDecoder().decode(ProxyMatchRule.self, from: JSONEncoder().encode(wide)) == wide)
    }

    @Test("the wider rule is a rule of its own, not an update of the app's") func upsert() {
        var state = AppState(hasCompletedOnboarding: true, rules: [rule("1", "a", .direct)])
        state = Reducer.reduce(state, .addMatchRule(rule("2", "a", launched: true))).0
        #expect(state.rules.map(\.id.value) == ["2", "1"])
        #expect(state.rules[1].action == .direct)
    }

    @Test("widening the rule made on the Apps page doesn't bring the old one back after a restart") func derived() throws {
        let app = ProcessID("iterm")
        var state = AppState(hasCompletedOnboarding: true)
        state = Reducer.reduce(state, .processDiscovered(id: app, displayName: "iTerm", executablePath: "")).0
        state = Reducer.reduce(state, .assignRule(processID: app, rule: .proxied)).0
        let made = try #require(state.rules.first)
        state = Reducer.reduce(state, .updateMatchRule(
            id: made.id, appPattern: "iterm", hostPattern: "*", portRange: nil, action: .proxied, includesLaunched: true
        )).0
        #expect(state.rules.count == 1)
        #expect(state.rules[0].includesLaunched && state.rules[0].id != made.id)
        #expect(state.processes[app]?.rule == .direct)
        state = Reducer.reduce(state, .assignRule(processID: app, rule: .direct)).0
        #expect(Set(state.rules.map(\.id)).count == 2)
    }
}
