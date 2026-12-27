import Testing
import IPCContract
@testable import EngineKit

/// UDP 接管决策的穷举:每进程规则 × 全局 UDP 策略 × 上游是否 SOCKS5。own 组件永远放行,
/// 每进程 block 永远拦,proxied 才看策略;proxySOCKS5 只有上游是 SOCKS5 才真代理、否则止漏。
@Suite("UDPFlowPolicy — per-process rule × global UDP policy × upstream kind")
struct UDPFlowPolicyTests {
    private let own: Set<String> = ["com.appidge.app", "com.appidge.app.ProxyExtension"]

    private func d(
        _ rule: ProxyRuleDTO?, _ policy: UDPPolicyDTO, socks5: Bool = true, source: String = "com.acme.app",
        matchRules: [MatchRuleDTO] = []
    ) -> UDPFlowPolicy.Disposition {
        UDPFlowPolicy.disposition(
            sourceIdentifier: source, ownIdentifiers: own,
            matchRules: matchRules,
            perProcessRule: rule, udpPolicy: policy, upstreamIsSOCKS5: socks5
        )
    }

    private func rule(
        _ app: String, host: String = "*", port: ClosedRange<UInt16>? = nil, _ action: ProxyRuleDTO
    ) -> MatchRuleDTO {
        MatchRuleDTO(id: app, appPattern: app, hostPattern: host, portRange: port, rule: action)
    }

    @Test("our own components are always allowed direct (loop hardening wins over everything)")
    func ownAlwaysDirect() {
        #expect(d(.proxied, .proxySOCKS5, source: "com.appidge.app.ProxyExtension") == .allowDirect)
        #expect(d(.block, .block, source: "com.appidge.app") == .allowDirect)
    }

    @Test("a direct process (or no rule) is always allowDirect regardless of policy")
    func directAlwaysDirect() {
        #expect(d(.direct, .block) == .allowDirect)
        #expect(d(nil, .proxySOCKS5) == .allowDirect)
    }

    @Test("a per-process block rule always blocks, whatever the UDP policy")
    func perProcessBlockAlwaysBlocks() {
        #expect(d(.block, .block) == .block)
        #expect(d(.block, .direct) == .block)
        #expect(d(.block, .proxySOCKS5) == .block)
    }

    @Test("proxied + policy .block → block (stop the QUIC leak)")
    func proxiedBlockPolicy() {
        #expect(d(.proxied, .block) == .block)
    }

    @Test("proxied + policy .direct → allowDirect (escape hatch for UDP-needing apps)")
    func proxiedDirectPolicy() {
        #expect(d(.proxied, .direct) == .allowDirect)
    }

    @Test("proxied + policy .proxySOCKS5 → proxy when the upstream is SOCKS5")
    func proxiedProxyPolicyWithSocks5() {
        #expect(d(.proxied, .proxySOCKS5, socks5: true) == .proxy)
    }

    @Test("proxied + policy .proxySOCKS5 but upstream is NOT SOCKS5 → block (can't proxy UDP, so stop the leak)")
    func proxiedProxyPolicyWithoutSocks5() {
        #expect(d(.proxied, .proxySOCKS5, socks5: false) == .block)
    }

    // MARK: - 规则表的 app 维度也参与 UDP 决策(修 QUIC 泄漏:经规则表 proxied 的进程 UDP 曾被放行)

    @Test("a host-agnostic match rule (app × * × any-port) drives the UDP decision — proxied app leaks no QUIC")
    func matchRuleProxiedBlocksUDP() {
        // 进程只有规则表里的「走代理」(UI 的主要入口),没有每进程规则——修复前被当成"无规则"放行。
        #expect(d(nil, .block, matchRules: [rule("com.acme.app", .proxied)]) == .block)
        #expect(d(nil, .proxySOCKS5, socks5: true, matchRules: [rule("com.acme.app", .proxied)]) == .proxy)
    }

    @Test("match rule glob matches the app pattern")
    func matchRuleGlob() {
        #expect(d(nil, .block, matchRules: [rule("com.acme.*", .proxied)]) == .block)
    }

    @Test("match rule outranks the per-process rule (same top-to-bottom recency order as TCP)")
    func matchRuleOutranksPerProcess() {
        // 规则表的派生规则在表首 = 最新意图;每进程规则只是兜底。
        #expect(d(.proxied, .block, matchRules: [rule("com.acme.app", .direct)]) == .allowDirect)
        #expect(d(.direct, .block, matchRules: [rule("com.acme.app", .block)]) == .block)
    }

    @Test("host- or port-specific rules do NOT drive UDP (no single destination to match); falls through")
    func hostSpecificRulesAreIgnoredForUDP() {
        #expect(d(nil, .block, matchRules: [rule("com.acme.app", host: "example.com", .proxied)]) == .allowDirect)
        #expect(d(nil, .block, matchRules: [rule("com.acme.app", port: 443...443, .proxied)]) == .allowDirect)
    }

    @Test("own components still bypass even when a match rule would proxy them")
    func ownBypassBeatsMatchRules() {
        #expect(d(nil, .block, source: "com.appidge.app", matchRules: [rule("*", .proxied)]) == .allowDirect)
    }

    // MARK: - 目的地硬闸(真机 0.2.20:通配代理规则 + block 策略把系统 DNS 丢包,全网 timeout)

    /// 通配「走代理」规则 + block 策略下,对给定目的地的判定——目的地硬闸就是在这种最严酷的
    /// 配置下也必须放行本地基础设施。
    private func dst(_ host: String?, _ port: UInt16?) -> UDPFlowPolicy.Disposition {
        UDPFlowPolicy.disposition(
            sourceIdentifier: "com.apple.mDNSResponder", ownIdentifiers: own,
            matchRules: [rule("*", .proxied)], perProcessRule: nil, udpPolicy: .block, upstreamIsSOCKS5: true,
            host: host, port: port
        )
    }

    @Test("DNS(端口 53)永远放行直连——即便通配代理规则 + block 策略命中,系统解析器不能死")
    func dnsAlwaysAllowedDirect() {
        #expect(dst("8.8.8.8", 53) == .allowDirect)
        #expect(dst("192.168.1.1", 53) == .allowDirect)
        // 没有 host 也一样:端口足以判定。
        #expect(dst(nil, 53) == .allowDirect)
    }

    @Test("回环 / 私网&链路本地 / 组播&广播目的地放行直连(本地基础设施,同 TCP 侧地址硬闸)")
    func localInfrastructureAllowedDirect() {
        #expect(dst("127.0.0.1", 5000) == .allowDirect)
        #expect(dst("192.168.1.20", 137) == .allowDirect)   // NetBIOS/局域网
        #expect(dst("169.254.10.10", 5353) == .allowDirect)
        #expect(dst("224.0.0.251", 5353) == .allowDirect)   // mDNS
        #expect(dst("255.255.255.255", 67) == .allowDirect) // DHCP
        #expect(dst("ff02::fb", 5353) == .allowDirect)
    }

    @Test("公网非 53 端口不受目的地硬闸豁免——QUIC 443 照样按规则/策略拦截止漏")
    func publicQUICStillBlocked() {
        #expect(dst("142.250.0.1", 443) == .block)
        #expect(dst(nil, nil) == .block) // 解析不出目的地时按规则/策略走(保守不豁免)
    }

    @Test("知道目的地时,按端口、按域名的规则和 TCP 一样生效,QUIC 不会绕过去")
    func destinationRulesApply() {
        func check(_ rules: [MatchRuleDTO], _ host: String, _ port: UInt16, hostname: String? = nil) -> UDPFlowPolicy.Disposition {
            UDPFlowPolicy.disposition(
                sourceIdentifier: "com.acme.app", ownIdentifiers: own, matchRules: rules, perProcessRule: nil,
                udpPolicy: .block, upstreamIsSOCKS5: true, host: host, hostname: hostname, port: port
            )
        }
        let https = [rule("*", port: 443...443, .proxied)]
        #expect(check(https, "142.250.0.1", 443) == .block)
        #expect(check(https, "142.250.0.1", 3478) == .allowDirect)
        let site = [rule("*", host: "*.example.com", .proxied)]
        #expect(check(site, "142.250.0.1", 443, hostname: "www.example.com") == .block)
        #expect(check(site, "142.250.0.1", 443, hostname: "other.com") == .allowDirect)
        // 更靠前的直连规则照样优先。
        #expect(check([rule("*", port: 80...80, .direct), rule("*", .proxied)], "142.250.0.1", 80) == .allowDirect)
    }

    @Test("拦截的依据:规则要拦的归规则,因为代理不了而拦的归 UDP 策略")
    func decision() {
        let block = MatchRuleDTO(id: "r1", appPattern: "com.a", hostPattern: "*", portRange: nil, rule: .block)
        let proxied = MatchRuleDTO(id: "r2", appPattern: "com.b", hostPattern: "*", portRange: nil, rule: .proxied)
        func insight(_ app: String, _ perProcess: ProxyRuleDTO? = nil, blocked: Bool = true) -> ConnectionInsightDTO {
            UDPFlowPolicy.insight(app: app, matchRules: [block, proxied], perProcessRule: perProcess, blocked: blocked)
        }
        #expect(insight("com.a").decision == .matchRule)
        #expect(insight("com.a").ruleID == "r1")
        #expect(insight("com.b").decision == .udpPolicy)
        #expect(insight("com.b", blocked: false).ruleID == "r2")
        #expect(insight("com.c", .block).decision == .processRule)
        #expect(insight("com.c", .proxied).decision == .udpPolicy)
        #expect(insight("com.c", .proxied).isUDP)
    }
}
