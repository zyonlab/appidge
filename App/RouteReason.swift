import Foundation
import Core

/// 连接详情里的「原因」:这条连接为什么这么走。
enum RouteReason {
    /// 为一条连接推导「为什么这么走」的原因文案。**按当前 `state` 的规则重新推导**,是一个
    /// 近似:扩展在记录这条连接的那一刻做出的真实决策,若之后规则表 / 排除集被改过,可能与这里
    /// 显示的不同(拿不到当时快照,只能用当前规则反推)。都推不出时返回 nil(不臆测)。
    ///
    /// 推导顺序刻意与扩展 `effectiveRule` 的真实优先级一致(见 `EngineKit.ProcessOriginExclusion`
    /// 的接线注释:回环/上游排除 → 来源进程排除 → 每进程规则表):先看两档来源排除,再看用户规则表,
    /// 最后回落默认直连。规则匹配用 ``RuleInspection``(扩展侧匹配器的 Core 镜像)。
    ///
    /// 新扩展会直接说出依据,那时不用反推。
    static func text(_ entry: ConnectionLogEntry, state: AppState) -> String? {
        if let insight = entry.insight, let decision = insight.decision {
            return text(decision, rule: state.rules.first { $0.id.value == insight.ruleID }, state)
        }
        let identifier = entry.processID.value
        let path = state.catalog[entry.processID]?.executablePath

        // 1) 环自愈完全旁路(最保守,扩展里最先判)。
        if isExcludedOrigin(identifier: identifier, path: path, by: state.loopAutoExclusions) {
            return String(localized: "自动 · 回环旁路")
        }
        // 2) 本地代理来源强制直连。
        if isExcludedOrigin(identifier: identifier, path: path, by: state.dynamicOriginExclusion) {
            return String(localized: "自动 · 本地代理直连")
        }
        // 3) 用户规则表:进程 × 主机 × 端口首个命中的**启用**规则(停用的从不下发,故跳过)。
        // 静态部分(「命中规则」/「任意端口」)走 String Catalog;模式串是动态数据,以插值 %@ 传入。
        if let index = RuleInspection.firstMatch(app: identifier, host: entry.host, port: entry.port, in: state.rules) {
            return ruleText(state.rules[index], state)
        }
        // 4) 规则表不命中、实际又走了直连 → 默认直连。
        if entry.rule == .direct {
            return String(localized: "默认直连")
        }
        // 其余(如经每进程赋值走代理/观测但规则表无命中)无法从规则表可靠反推,不臆测。
        return nil
    }

    private static func text(_ decision: DecisionSource, rule: ProxyMatchRule?, _ state: AppState) -> String {
        switch decision {
        case .matchRule: rule.map { ruleText($0, state) } ?? String(localized: "命中的规则已删除")
        case .processRule: String(localized: "这个应用的单独设置")
        case .defaultDirect: String(localized: "默认直连")
        case .udpPolicy: String(localized: "UDP 设置：拦截，让应用改用 TCP 走代理")
        case .privateNetwork: String(localized: "自动 · 局域网地址")
        case .appleInfrastructure: String(localized: "自动 · Apple 签名服务")
        case .localProxy: String(localized: "自动 · 本地代理程序")
        case .loopBypass: String(localized: "自动 · 回环旁路")
        }
    }

    /// 「规则：所有应用 · 所有目标 · 80 端口」。
    private static func ruleText(_ rule: ProxyMatchRule, _ state: AppState) -> String {
        let app = rule.appPattern == "*" ? String(localized: "所有应用")
            : state.catalog[ProcessID(rule.appPattern)]?.displayName ?? rule.appPattern
        let host = rule.hostPattern == "*" ? String(localized: "所有目标") : rule.hostPattern
        guard let range = rule.portRange else { return String(localized: "规则：\(app) · \(host)") }
        return String(localized: "规则：\(app) · \(host) · \(portLabel(range)) 端口")
    }

    /// 来源进程是否落在某档排除集里:签名标识精确命中(集合建时已滤掉 `a.out` 这类歧义标识),
    /// 或可执行文件路径命中——任一即算(镜像扩展侧两路信号 `ProcessOriginExclusion.shouldBypass`)。
    private static func isExcludedOrigin(identifier: String, path: String?, by discovery: OriginExclusionDiscovery) -> Bool {
        if discovery.identifiers.contains(identifier) { return true }
        if let path, discovery.executablePaths.contains(path) { return true }
        return false
    }

    /// 端口区间的紧凑文案:单端口显示数字,区间用连字符。
    private static func portLabel(_ range: ClosedRange<UInt16>) -> String {
        range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
    }
}
