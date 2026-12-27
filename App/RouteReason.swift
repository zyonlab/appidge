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
    static func text(_ entry: ConnectionLogEntry, state: AppState) -> String? {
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
            let rule = state.rules[index]
            if let range = rule.portRange {
                let portText = portLabel(range)
                return String(localized: "命中规则 \(rule.appPattern) · \(rule.hostPattern) · \(portText)")
            } else {
                return String(localized: "命中规则 \(rule.appPattern) · \(rule.hostPattern) · 任意端口")
            }
        }
        // 4) 规则表不命中、实际又走了直连 → 默认直连。
        if entry.rule == .direct {
            return String(localized: "默认直连")
        }
        // 其余(如经每进程赋值走代理/观测但规则表无命中)无法从规则表可靠反推,不臆测。
        return nil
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
