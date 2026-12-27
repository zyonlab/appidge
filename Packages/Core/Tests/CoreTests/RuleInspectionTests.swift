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
