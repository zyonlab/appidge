/// **UI 展示用**的规则表推演:「这个应用访问这个地址会命中哪条」「这条规则是不是永远轮不到」。
/// 匹配语义镜像 `EngineKit.RuleMatcher.firstMatchRule`(B2 不变量禁止跨包依赖,原因见
/// ``EffectiveAppRule``),改任何一边都要同步另一边。
public enum RuleInspection {
    /// `launchers`: signing identifiers of whatever started the process, see ``ConnectionLogEntry/launchers``.
    /// 自上而下首个「进程 × 主机 × 端口」都命中的**启用**规则的下标;没有则 nil(= 默认直连)。
    public static func firstMatch(app: String, launchers: [String] = [], host: String, port: UInt16, in rules: [ProxyMatchRule]) -> Int? {
        rules.firstIndex { rule in
            rule.isEnabled && (rule.portRange?.contains(port) ?? true)
                && Glob.matches(pattern: rule.hostPattern, text: host)
                && rule.covers(app: app, launchers: launchers)
        }
    }

    /// Whether a connection would be routed differently if some app had started it: the first launch-aware rule
    /// that covers the target and comes before `index` (nil = no rule matched).
    public static func firstLaunchMatch(before index: Int?, host: String, port: UInt16, in rules: [ProxyMatchRule]) -> Int? {
        rules[..<(index ?? rules.count)].firstIndex { rule in
            rule.isEnabled && rule.includesLaunched && (rule.portRange?.contains(port) ?? true)
                && Glob.matches(pattern: rule.hostPattern, text: host)
        }
    }

    /// 完全盖住第 `index` 条、使它永远轮不到的那条启用规则;没有则 nil。只报**完全**覆盖,部分重叠不算。
    ///
    /// 把被查规则的模式串当普通文本去匹配即可:其中的 `*` 只可能被对方的 `*` 吃掉,所以命中就意味着
    /// 对方的范围包含它的全部展开。
    public static func shadowingRule(of index: Int, in rules: [ProxyMatchRule]) -> Int? {
        guard rules.indices.contains(index), rules[index].isEnabled else { return nil }
        let rule = rules[index]
        return rules[..<index].firstIndex { earlier in
            guard earlier.isEnabled else { return false }
            if let range = earlier.portRange {
                guard let own = rule.portRange, range.lowerBound <= own.lowerBound, own.upperBound <= range.upperBound
                else { return false }
            }
            // Children can have any identifier, so only "any app" covers them without being launch-aware itself.
            if rule.includesLaunched, !earlier.includesLaunched, earlier.appPattern != "*" { return false }
            return Glob.matches(pattern: earlier.appPattern, text: rule.appPattern)
                && Glob.matches(pattern: earlier.hostPattern, text: rule.hostPattern)
        }
    }
}
