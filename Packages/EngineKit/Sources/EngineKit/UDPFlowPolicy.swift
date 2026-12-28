import IPCContract

/// UDP/QUIC 的接管决策(纯函数,给扩展的 handleNewFlow 同步调用)。
///
/// 背景:HTTP CONNECT 天生不能代理 UDP、SOCKS5 UDP ASSOCIATE 尚未实现,所以对"该走代理"的进程,
/// 它的 UDP 不能真代理出去。若放任直连,proxied 应用的 QUIC(UDP 443)就绕过代理明文泄漏。
/// 主流做法(Surge/Clash 的 block-QUIC 默认)是**拦截止漏**:drop 掉这些 UDP,逼 QUIC 回落 TCP
/// 走代理。本策略据此裁决;完整 SOCKS5 UDP 代理是后续增强。
public enum UDPFlowPolicy {
    public enum Disposition: Sendable, Equatable {
        /// 拦截:接管并 drop,逼回落 TCP。
        case block
        /// 放行直连:不接管,UDP 原生直连。
        case allowDirect
        /// 经 SOCKS5 UDP ASSOCIATE 代理出去。
        case proxy
    }

    /// - Parameters:
    ///   - sourceIdentifier: flow 的来源进程身份(`sourceAppSigningIdentifier`)。
    ///   - launchers: signing identifiers of whatever started the process.
    ///   - ownIdentifiers: 我们自己组件的身份集合;命中则放行(转发环硬化,同 TCP)。
    ///   - matchRules: 细粒度规则表,知道目的地时与 TCP 完全一样地匹配(先域名、后 IP),否则「443
    ///     端口走代理」这类规则管不到 QUIC,流量悄悄直连。目的地未知时只看主机 `*`、端口任意的规则
    ///     (``RuleMatcher/firstAppLevelRule(_:app:)``)。命中时**优先于**每进程规则(同 TCP 的求值顺序,规则表
    ///     的置顶序即时间倒排)。修复:经规则表 proxied 的进程(UI 的主要入口)此前在这里被当作
    ///     "无规则"直接放行,QUIC/UDP 绕过代理泄漏。
    ///   - perProcessRule: 该进程的每进程规则(nil = 无显式规则,按 direct)。
    ///   - udpPolicy: 全局 UDP 策略(仅对 `.proxied` 进程生效)。
    ///   - upstreamIsSOCKS5: 当前 active 上游是否 SOCKS5(只有 SOCKS5 能代理 UDP)。
    ///   - host/port: flow 的初始远端(`handleNewUDPFlow(_:initialRemoteFlowEndpoint:)` 给的;
    ///     解析不出时为 nil,跳过目的地类硬闸)。**目的地硬闸先于一切规则**(真机实锤 0.2.20):
    ///     - **端口 53(DNS)永远放行直连**——`mDNSResponder` 是全系统共享的解析器,一条
    ///       `*→*→代理` 通配规则(user case 的"默认全走代理"就是它)会命中它,UDP 默认
    ///       「拦截止漏」就把全系统 DNS 静默丢包,所有应用一律 timeout,系统直接残废。
    ///       DNS 防泄漏该走"TCP 侧 DNS-over-proxy(域名交给代理解析)",不该靠掐死系统解析器。
    ///     - 回环 / 私网&链路本地 / 组播&广播:本地基础设施(mDNS/SSDP/DHCP/局域网),与 TCP 侧
    ///       hardBypassReason 的地址类硬闸对称。
    /// - Returns:
    ///   - 我们自己组件 / 目的地硬闸 / `.direct` / 无规则 → `.allowDirect`;
    ///   - `.block` → 永远 `.block`;
    ///   - `.proxied` → 按 `udpPolicy`:block→`.block`,direct→`.allowDirect`,
    ///     proxySOCKS5→上游是 SOCKS5 则 `.proxy`,否则 `.block`(没法代理就止漏)。
    public static func disposition(
        sourceIdentifier: String,
        launchers: [String] = [],
        ownIdentifiers: Set<String>,
        matchRules: [MatchRuleDTO] = [],
        perProcessRule: ProxyRuleDTO?,
        udpPolicy: UDPPolicyDTO,
        upstreamIsSOCKS5: Bool,
        host: String? = nil,
        hostname: String? = nil,
        port: UInt16? = nil
    ) -> Disposition {
        if ProcessOriginExclusion.shouldBypass(sourceIdentifier: sourceIdentifier, ownIdentifiers: ownIdentifiers) {
            return .allowDirect
        }
        if destinationIsHardAllowed(host: host, port: port) { return .allowDirect }
        let effectiveRule = matchedRule(matchRules, app: sourceIdentifier, launchers: launchers, hosts: [hostname, host], port: port)?.rule ?? perProcessRule
        switch effectiveRule {
        case .some(.block):
            return .block
        case .some(.proxied):
            switch udpPolicy {
            case .block: return .block
            case .direct: return .allowDirect
            case .proxySOCKS5: return upstreamIsSOCKS5 ? .proxy : .block
            }
        case .some(.direct), .some(.observe), .none:
            // observe 只对 TCP 有"记录后放行"的语义;对 UDP 没有专门的观测通道,按直连放行处理。
            return .allowDirect
        }
    }

    /// 一条被拦或走代理的 UDP 为什么这样:规则直接要拦的归规则;规则要代理、却因 UDP 策略拦下的归策略。
    public static func insight(
        app: String, launchers: [String] = [], matchRules: [MatchRuleDTO], perProcessRule: ProxyRuleDTO?, blocked: Bool,
        host: String? = nil, hostname: String? = nil, port: UInt16? = nil
    ) -> ConnectionInsightDTO {
        let matched = matchedRule(matchRules, app: app, launchers: launchers, hosts: [hostname, host], port: port)
        if blocked, (matched?.rule ?? perProcessRule) != .block {
            return ConnectionInsightDTO(decision: .udpPolicy, isUDP: true)
        }
        return ConnectionInsightDTO(decision: matched == nil ? .processRule : .matchRule, ruleID: matched?.id, isUDP: true)
    }

    private static func matchedRule(
        _ rules: [MatchRuleDTO], app: String, launchers: [String], hosts: [String?], port: UInt16?
    ) -> MatchRuleDTO? {
        let hosts = hosts.compactMap(\.self)
        guard let port, !hosts.isEmpty else { return RuleMatcher.firstAppLevelRule(rules, app: app, launchers: launchers) }
        return hosts.lazy.compactMap { RuleMatcher.firstMatchRule(rules, app: app, launchers: launchers, host: $0, port: port) }.first
    }

    /// 目的地类硬闸(见 `disposition` 文档的「目的地硬闸先于一切规则」):DNS(53)/回环/
    /// 私网&链路本地/组播&广播 → 永远放行直连。host 为 nil 时只有端口 53 可判。
    private static func destinationIsHardAllowed(host: String?, port: UInt16?) -> Bool {
        if port == 53 { return true }
        guard let host else { return false }
        return LoopbackDetector.isLoopback(host: host)
            || PrivateNetworkExclusion.isPrivateNetwork(host: host)
            || NonUnicastExclusion.isNonUnicast(host: host)
    }
}
