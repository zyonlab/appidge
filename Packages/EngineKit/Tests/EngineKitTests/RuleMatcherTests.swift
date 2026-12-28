import Testing
import IPCContract
@testable import EngineKit

@Suite("RuleMatcher — MatchRuleDTO: process × host × port, glob + range, first match")
struct RuleMatcherTests {

    private func rule(
        _ id: String, app: String = "*", host: String = "*",
        ports: ClosedRange<UInt16>? = nil, _ rule: ProxyRuleDTO = .proxied
    ) -> MatchRuleDTO {
        MatchRuleDTO(id: id, appPattern: app, hostPattern: host, portRange: ports, rule: rule)
    }

    @Test("wildcard-everything matches any flow")
    func matchAll() {
        #expect(RuleMatcher.matches(rule("a"), app: "com.x", host: "example.com", port: 443))
    }

    @Test("exact host is case-insensitive, only that host")
    func exactHost() {
        let r = rule("a", host: "Example.com")
        #expect(RuleMatcher.matches(r, app: "x", host: "EXAMPLE.COM", port: 443))
        #expect(!RuleMatcher.matches(r, app: "x", host: "mail.example.com", port: 443))
    }

    @Test("*.example.com matches subdomains, not the apex")
    func wildcardSubdomain() {
        let r = rule("a", host: "*.example.com")
        #expect(RuleMatcher.matches(r, app: "x", host: "mail.example.com", port: 443))
        #expect(RuleMatcher.matches(r, app: "x", host: "a.b.example.com", port: 443))
        #expect(!RuleMatcher.matches(r, app: "x", host: "example.com", port: 443))
        #expect(!RuleMatcher.matches(r, app: "x", host: "notexample.com", port: 443))
    }

    @Test("*example.com matches apex and subdomains")
    func wildcardPrefix() {
        let r = rule("a", host: "*example.com")
        #expect(RuleMatcher.matches(r, app: "x", host: "example.com", port: 443))
        #expect(RuleMatcher.matches(r, app: "x", host: "mail.example.com", port: 443))
    }

    @Test("app pattern globs on the signing identifier")
    func appGlob() {
        let r = rule("a", app: "com.google.*")
        #expect(RuleMatcher.matches(r, app: "com.google.Chrome", host: "h", port: 1))
        #expect(!RuleMatcher.matches(r, app: "com.apple.Safari", host: "h", port: 1))
    }

    @Test("nil port range = any; a range is inclusive")
    func portRange() {
        #expect(RuleMatcher.matches(rule("a", ports: nil), app: "x", host: "h", port: 65535))
        let web = rule("a", ports: 80...443)
        #expect(RuleMatcher.matches(web, app: "x", host: "h", port: 80))
        #expect(RuleMatcher.matches(web, app: "x", host: "h", port: 443))
        #expect(!RuleMatcher.matches(web, app: "x", host: "h", port: 444))
    }

    @Test("all three dimensions must match")
    func conjunction() {
        let r = rule("a", app: "com.x", host: "*.corp.net", ports: 22...22)
        #expect(RuleMatcher.matches(r, app: "com.x", host: "git.corp.net", port: 22))
        #expect(!RuleMatcher.matches(r, app: "com.y", host: "git.corp.net", port: 22))
        #expect(!RuleMatcher.matches(r, app: "com.x", host: "git.other.net", port: 22))
        #expect(!RuleMatcher.matches(r, app: "com.x", host: "git.corp.net", port: 80))
    }

    @Test("firstMatch propagates a .block action just like direct/proxied (matcher is action-agnostic)")
    func firstMatchBlock() {
        let rules = [rule("a", host: "ads.example.com", .block), rule("b", .proxied)]
        // block 规则先命中 → 返回 .block;不命中它的走后面的 proxied。
        #expect(RuleMatcher.firstMatch(rules, app: "x", host: "ads.example.com", port: 443) == .block)
        #expect(RuleMatcher.firstMatch(rules, app: "x", host: "other.com", port: 443) == .proxied)
    }

    @Test("firstMatch returns the first matching rule's action, top to bottom")
    func firstMatchWins() {
        let rules = [rule("1", host: "*.internal", .direct), rule("2", host: "*", .proxied)]
        #expect(RuleMatcher.firstMatch(rules, app: "x", host: "wiki.internal", port: 443) == .direct)
        #expect(RuleMatcher.firstMatch(rules, app: "x", host: "example.com", port: 443) == .proxied)
    }

    @Test("order matters — a broad rule above a specific one shadows it")
    func orderMatters() {
        let broadFirst = [rule("1", host: "*", .proxied), rule("2", host: "*.internal", .direct)]
        #expect(RuleMatcher.firstMatch(broadFirst, app: "x", host: "wiki.internal", port: 443) == .proxied)
    }

    @Test("no match / empty list returns nil")
    func noMatch() {
        #expect(RuleMatcher.firstMatch([rule("1", app: "com.only")], app: "com.other", host: "h", port: 1) == nil)
        #expect(RuleMatcher.firstMatch([], app: "x", host: "h", port: 1) == nil)
    }

    @Test("firstMatchRule returns the whole matched rule (identity + patterns), not just the action")
    func firstMatchRuleReturnsRule() {
        let rules = [rule("internal", host: "*.internal", .direct), rule("all", host: "*", .proxied)]
        // 首个命中的是 "internal" 那条——拿回整条,便于 UI 显示「命中了哪条规则」。
        let hit = RuleMatcher.firstMatchRule(rules, app: "x", host: "wiki.internal", port: 443)
        #expect(hit?.id == "internal")
        #expect(hit?.hostPattern == "*.internal")
        #expect(hit?.rule == .direct)
        // 落到兜底那条。
        #expect(RuleMatcher.firstMatchRule(rules, app: "x", host: "example.com", port: 443)?.id == "all")
    }

    @Test("firstMatchRule honors top-to-bottom order and port/app conjunction; nil when nothing matches")
    func firstMatchRuleOrderAndMiss() {
        let broadFirst = [rule("broad", host: "*", .proxied), rule("spec", host: "*.internal", .direct)]
        // 宽规则在上,遮蔽下面更具体的——命中的是 broad。
        #expect(RuleMatcher.firstMatchRule(broadFirst, app: "x", host: "wiki.internal", port: 443)?.id == "broad")
        // 三维都要命中:端口不在区间 → 该条不算,继续找 → 全表无命中 → nil。
        let ssh = [rule("ssh", app: "com.x", host: "*.corp.net", ports: 22...22, .direct)]
        #expect(RuleMatcher.firstMatchRule(ssh, app: "com.x", host: "git.corp.net", port: 80) == nil)
        #expect(RuleMatcher.firstMatchRule([], app: "x", host: "h", port: 1) == nil)
    }
}

@Suite("Rules that also cover launched processes")
struct LaunchedProcessRuleTests {
    private let iTerm = MatchRuleDTO(
        id: "1", appPattern: "com.googlecode.iterm2", hostPattern: "*", portRange: nil, rule: .proxied, includesLaunched: true
    )
    private let chain = ["com.apple.zsh", "com.apple.login", "com.googlecode.iterm2"]

    @Test("matches the app and anything below it, at any depth") func matches() {
        #expect(RuleMatcher.firstMatch([iTerm], app: "com.googlecode.iterm2", host: "a.com", port: 443) == .proxied)
        #expect(RuleMatcher.firstMatch([iTerm], app: "python3", launchers: chain, host: "a.com", port: 443) == .proxied)
        #expect(RuleMatcher.firstMatch([iTerm], app: "python3", launchers: ["com.apple.Terminal"], host: "a.com", port: 443) == nil)
        #expect(RuleMatcher.firstMatch([iTerm], app: "python3", host: "a.com", port: 443) == nil, "unknown launcher: no guess")
    }

    @Test("an ordinary rule never looks at launchers") func ordinary() {
        let plain = MatchRuleDTO(id: "1", appPattern: "com.googlecode.iterm2", hostPattern: "*", portRange: nil, rule: .proxied)
        #expect(RuleMatcher.firstMatch([plain], app: "python3", launchers: chain, host: "a.com", port: 443) == nil)
    }

    @Test("host, port and order still count") func order() {
        let direct = MatchRuleDTO(id: "0", appPattern: "python3", hostPattern: "*.local.example", portRange: nil, rule: .direct)
        #expect(RuleMatcher.firstMatch([direct, iTerm], app: "python3", launchers: chain, host: "x.local.example", port: 1) == .direct)
        #expect(RuleMatcher.firstMatch([direct, iTerm], app: "python3", launchers: chain, host: "a.com", port: 1) == .proxied)
    }

    @Test("UDP follows the same rule, so QUIC doesn't slip past the proxy", arguments: [UInt16?.none, 443]) func udp(port: UInt16?) {
        let host = port == nil ? nil : "a.com"
        #expect(UDPFlowPolicy.disposition(
            sourceIdentifier: "python3", launchers: chain, ownIdentifiers: [], matchRules: [iTerm], perProcessRule: nil,
            udpPolicy: .block, upstreamIsSOCKS5: false, host: host, port: port
        ) == .block)
        #expect(UDPFlowPolicy.insight(
            app: "python3", launchers: chain, matchRules: [iTerm], perProcessRule: nil, blocked: false, host: host, port: port
        ).ruleID == "1")
    }
}
