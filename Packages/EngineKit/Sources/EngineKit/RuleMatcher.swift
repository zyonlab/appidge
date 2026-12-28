import IPCContract

/// 对 `IPCContract.MatchRuleDTO` 求值的规则匹配器——这是扩展真正按规则路由用的那份
/// (EngineKit 只依赖 IPCContract,不依赖 Core,见架构不变量 B2)。逻辑与 `Core.ProxyMatchRule`
/// 的语义一致,但住在这一层、按 DTO 工作,并在这里重点测试。
public enum RuleMatcher {
    /// 单条规则:进程 × 主机 × 端口 三个维度全部命中才算命中。
    /// `launchers`: signing identifiers of whatever started the process, see ``ProcessAncestry``.
    public static func matches(_ rule: MatchRuleDTO, app: String, launchers: [String] = [], host: String, port: UInt16) -> Bool {
        matchesApp(rule, app: app, launchers: launchers)
            && Glob.matches(pattern: rule.hostPattern, text: host)
            && (rule.portRange?.contains(port) ?? true)
    }

    private static func matchesApp(_ rule: MatchRuleDTO, app: String, launchers: [String]) -> Bool {
        Glob.matches(pattern: rule.appPattern, text: app)
            || rule.includesLaunched && launchers.contains { Glob.matches(pattern: rule.appPattern, text: $0) }
    }

    /// 规则表从上到下,返回首个命中规则的动作;都不命中返回 nil(调用方回落每进程/默认)。
    public static func firstMatch(_ rules: [MatchRuleDTO], app: String, launchers: [String] = [], host: String, port: UInt16) -> ProxyRuleDTO? {
        firstMatchRule(rules, app: app, launchers: launchers, host: host, port: port)?.rule
    }

    /// 同 `firstMatch`,但返回**整条**命中规则(不只是动作),便于调用方回答「命中的是哪条规则」
    /// ——UI 要据此显示规则的 app/host/port 文案。都不命中返回 nil。
    public static func firstMatchRule(_ rules: [MatchRuleDTO], app: String, launchers: [String] = [], host: String, port: UInt16) -> MatchRuleDTO? {
        for rule in rules where matches(rule, app: app, launchers: launchers, host: host, port: port) {
            return rule
        }
        return nil
    }

    /// **app 维度**的首个命中:只考虑「主机 `*` 且端口任意」的 host-agnostic 规则(含 `assignRule`
    /// 派生的「进程 × * × *」规则)。UDP flow 没有单一目的地,host/port 特定的规则对它没意义,
    /// 直接跳过——命中与否只看进程 glob。给 ``UDPFlowPolicy`` 用。
    public static func firstAppLevelMatch(_ rules: [MatchRuleDTO], app: String, launchers: [String] = []) -> ProxyRuleDTO? {
        firstAppLevelRule(rules, app: app, launchers: launchers)?.rule
    }

    /// 同上,返回整条规则(要说明是哪条命中的)。
    public static func firstAppLevelRule(_ rules: [MatchRuleDTO], app: String, launchers: [String] = []) -> MatchRuleDTO? {
        for rule in rules where rule.hostPattern == "*" && rule.portRange == nil
            && matchesApp(rule, app: app, launchers: launchers) {
            return rule
        }
        return nil
    }
}

/// 极简 glob:只支持 `*`(匹配任意长度任意字符,含点),大小写不敏感。经典贪心回溯,零依赖。
enum Glob {
    static func matches(pattern: String, text: String) -> Bool {
        let pattern = Array(pattern.lowercased())
        let text = Array(text.lowercased())

        var textIndex = 0
        var patternIndex = 0
        var starPatternIndex = -1
        var starTextMark = 0

        while textIndex < text.count {
            if patternIndex < pattern.count, pattern[patternIndex] == text[textIndex] {
                textIndex += 1
                patternIndex += 1
            } else if patternIndex < pattern.count, pattern[patternIndex] == "*" {
                starPatternIndex = patternIndex
                starTextMark = textIndex
                patternIndex += 1
            } else if starPatternIndex != -1 {
                patternIndex = starPatternIndex + 1
                starTextMark += 1
                textIndex = starTextMark
            } else {
                return false
            }
        }

        while patternIndex < pattern.count, pattern[patternIndex] == "*" {
            patternIndex += 1
        }
        return patternIndex == pattern.count
    }
}
