import Core
import Foundation
import Network

/// 这台 Mac 自己的网络。只读系统已有的状态,不发任何数据。
struct LocalNetwork: Sendable, Equatable {
    var isOnline = true
    var hasGateway = true
    var hasDNS = true
    var hasIPv4 = true
    var hasIPv6 = true

    static func current() async -> LocalNetwork {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        let path = await withCheckedContinuation { (continuation: CheckedContinuation<NWPath?, Never>) in
            let once = Once(continuation)
            monitor.pathUpdateHandler = { once.finish($0) }
            monitor.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { once.finish(nil) }
        }
        guard let path else { return LocalNetwork() }
        return LocalNetwork(isOnline: path.status == .satisfied, hasGateway: !path.gateways.isEmpty,
                            hasDNS: path.supportsDNS, hasIPv4: path.supportsIPv4, hasIPv6: path.supportsIPv6)
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<NWPath?, Never>?
        init(_ continuation: CheckedContinuation<NWPath?, Never>) { self.continuation = continuation }
        func finish(_ path: NWPath?) {
            lock.withLock { defer { continuation = nil }; return continuation }?.resume(returning: path)
        }
    }
}

/// 固定的排查流程:本机网络 → appidge → DNS → 代理 → 目标 → 应用自己的记录。
/// 前一步不过就停,结论从固定的几种里选,不由 AI 判断。
struct AgentDiagnosis {
    enum Step: String, CaseIterable { case network, appidge, dns, proxy, target, app }
    enum Outcome: String { case passed, failed, skipped, notChecked = "not_checked" }

    enum Verdict: String, CaseIterable {
        case networkDown = "mac_offline", noIPv6 = "mac_has_no_ipv6"
        case appidgeNotReady = "appidge_not_ready", noAnswer = "extension_no_answer"
        case blockedByRule = "blocked_by_rule", notHandled = "not_handled_by_appidge", udpNotTestable = "udp_not_testable"
        case ruleNowDirect = "rule_now_direct_not_tested"
        case dnsFailed = "dns_failed", noProxy = "no_proxy_available"
        case proxyUnreachable = "proxy_unreachable", proxyRefused = "proxy_refused_us", proxyCannotReachTarget = "proxy_cannot_reach_target"
        case onlyProxyWorks = "direct_fails_proxy_works", targetUnreachable = "target_unreachable"
        case serverRefused = "server_refused_request", worksNow = "works_now_failed_earlier", healthy
        case detoured = "went_through_another_proxy"
        case connectedOnly = "connected_but_reply_not_checked"
    }

    private(set) var steps: [Step: Outcome] = [:]
    private(set) var verdict = Verdict.healthy

    /// 不用试连就能定的;返回 nil 表示要继续试连。
    static func beforeTrial(_ entry: ConnectionLogEntry, network: LocalNetwork, isReady: Bool) -> AgentDiagnosis? {
        var result = AgentDiagnosis()
        if !network.isOnline { return result.stop(.network, .networkDown) }
        // 走代理时由代理去连 IPv6,本机没有也不要紧。
        if entry.rule != .proxied, HostMask.addressType(entry.host) == "ipv6", !network.hasIPv6 { return result.stop(.network, .noIPv6) }
        result.steps[.network] = .passed
        guard isReady else { return result.stop(.appidge, .appidgeNotReady) }
        result.steps[.appidge] = .passed
        if entry.rule == .observe { return result.end(.notHandled) }
        if entry.rule == .block { return result.end(entry.insight?.isUDP == true ? .udpNotTestable : .blockedByRule) }
        if entry.insight?.isUDP == true { return result.end(.udpNotTestable) }
        return nil
    }

    /// `answer` 为 nil 表示扩展没回应。
    static func afterTrial(_ entry: ConnectionLogEntry, _ answer: TargetCheck.Result?) -> AgentDiagnosis {
        var result = AgentDiagnosis()
        result.steps[.network] = .passed
        guard let answer else { return result.stop(.appidge, .noAnswer) }
        result.steps[.appidge] = .passed
        guard let trial = answer.trial else {
            return result.end(answer.rule == .block ? .blockedByRule : answer.rule == .direct ? .ruleNowDirect : .notHandled)
        }
        return answer.rule == .proxied ? result.judgeProxied(entry, trial) : result.judgeDirect(entry, trial, answer.proxied)
    }

    private mutating func judgeProxied(_ entry: ConnectionLogEntry, _ trial: RouteTrial) -> AgentDiagnosis {
        // 域名交给代理解析;在本机解析会把目标透露给本地 DNS。
        steps[.dns] = .skipped
        guard let failure = trial.failure else {
            steps[.proxy] = .passed
            // 不少代理先答「连上了」再真的去连,所以没收到回应就不能说目标通了。应用自己的请求也没等到回应,那就是不通。
            if !trial.replied {
                return entry.problem == .noReply || entry.isAwaitingReply(now: .now) ? stop(.target, .proxyCannotReachTarget) : end(.connectedOnly)
            }
            return judgeReached(entry, trial)
        }
        if failure.cause == .noProxy { return stop(.proxy, .noProxy) }
        switch failure.step {
        case .proxyConnect, .directConnect: return stop(.proxy, .proxyUnreachable)
        case .proxyHandshake: return stop(.proxy, .proxyRefused)
        case .proxyTarget, .transfer:
            steps[.proxy] = .passed
            return stop(.target, .proxyCannotReachTarget)
        }
    }

    private mutating func judgeDirect(_ entry: ConnectionLogEntry, _ trial: RouteTrial, _ proxied: RouteTrial?) -> AgentDiagnosis {
        let isName = HostMask.addressType(entry.host) == "hostname"
        steps[.proxy] = .skipped
        steps[.dns] = isName ? .passed : .skipped
        guard let failure = trial.failure else { return judgeReached(entry, trial) }
        let proxyWorks = proxied.map { $0.failure == nil && $0.replied } ?? false
        if failure.cause == .dns { return stop(.dns, proxyWorks ? .onlyProxyWorks : .dnsFailed) }
        return stop(.target, proxyWorks ? .onlyProxyWorks : .targetUnreachable)
    }

    private mutating func judgeReached(_ entry: ConnectionLogEntry, _ trial: RouteTrial) -> AgentDiagnosis {
        steps[.target] = .passed
        if (entry.insight?.httpStatus ?? 0) >= 400 { return stop(.app, .serverRefused) }
        if !trial.replied { return end(.connectedOnly) }
        if case .detour = entry.problem { return stop(.app, .detoured) }
        if entry.problem != nil { return stop(.app, .worksNow) }
        steps[.app] = .passed
        return end(.healthy)
    }

    private mutating func stop(_ step: Step, _ verdict: Verdict) -> AgentDiagnosis {
        steps[step] = .failed
        return end(verdict)
    }

    private mutating func end(_ verdict: Verdict) -> AgentDiagnosis {
        self.verdict = verdict
        return self
    }

    /// 只有直连确实不行、走代理确实行,才许建议规则。反过来的建议一律没有。
    var supportsProxyRule: Bool { verdict == .onlyProxyWorks }

    /// 给 AI 的结果。结论的意思和下一步是固定的,AI 只负责翻译成用户的话。
    var report: [String: Any] {
        let (meaning, next) = verdict.explanation
        return [
            "steps": Step.allCases.map { ["step": $0.rawValue, "result": (steps[$0] ?? .notChecked).rawValue] },
            "verdict": verdict.rawValue, "meaning": meaning, "next_step": next, "may_propose_proxy_rule": supportsProxyRule,
            "note": "Skipped steps don't apply: the proxy resolves names for proxied traffic, IP targets need no DNS, and direct traffic uses no proxy."
        ]
    }
}

extension AgentDiagnosis.Verdict {
    var explanation: (meaning: String, next: String) {
        switch self {
        case .networkDown: ("This Mac has no network connection.", "Ask the user to check Wi-Fi or the cable and the router.")
        case .noIPv6:
            ("The app uses an IPv6 address, but this Mac's network has no IPv6.",
             "Usually apps fall back to IPv4. If not, the user can check the router's IPv6 setting.")
        case .appidgeNotReady:
            ("appidge itself isn't working properly.",
             "Call get_status and have the user fix the failed check in Settings > Diagnostics first.")
        case .noAnswer:
            ("The appidge extension didn't answer in time. Nothing is known about the target.",
             "Ask the user to restart takeover in appidge, then check again. Draw no other conclusion.")
        case .blockedByRule:
            ("A rule the user made blocks this connection. That is not a fault.",
             "Tell the user which rule it is. Only they can change it.")
        case .notHandled: ("appidge doesn't handle this connection, so appidge isn't the cause.", "Look at the app itself or its server.")
        case .udpNotTestable:
            ("UDP can't be tested.",
             "If the UDP setting blocked it and calls or games have trouble, explain Settings > Network > UDP / QUIC.")
        case .ruleNowDirect:
            ("It didn't go direct before, but the current rules say direct. Not tested, to avoid bypassing the proxy.",
             "Ask the user whether the rule change was intended.")
        case .dnsFailed: ("The domain name can't be resolved on this Mac.", "Ask the user to check the DNS setting of their network.")
        case .noProxy:
            ("The rule needs a proxy but none is available, so appidge drops the connection.",
             "Ask the user to add or select a proxy in the Proxies tab.")
        case .proxyUnreachable:
            ("appidge can't connect to the user's proxy.",
             "Ask the user to check that the proxy program is running and its address and port match the Proxies tab.")
        case .proxyRefused: ("The proxy answered but refused the handshake.", "Ask the user to check the proxy's type, username and password.")
        case .proxyCannotReachTarget:
            ("The proxy works, but this target can't be reached or doesn't answer through it.",
             "Ask the user to try another node or server in the proxy program. Don't suggest going direct.")
        case .onlyProxyWorks:
            ("Direct fails, but the proxy works.",
             "Suggest a proxy rule: use propose_rule when permitted, otherwise tell the user what to add in Rules.")
        case .targetUnreachable:
            ("The rule says direct, and the target can't be reached.",
             "The cause is the target or this Mac's network, not the rules.")
        case .serverRefused:
            ("The network path works. The server refused this request with an HTTP error.",
             "Rules don't need to change. If the app works, ignore it; otherwise look at the app or its account.")
        case .worksNow: ("It failed earlier but works now, so the failure was temporary.", "Ask the user to try the app again. Change nothing.")
        case .detoured:
            ("The path works, but this connection went through another proxy set in macOS, not the route appidge chose.",
             "Ask the user to check the system proxy setting or another proxy program.")
        case .healthy: ("This connection is fine.", "Say so plainly. Change nothing.")
        case .connectedOnly:
            ("Nothing refused the connection, but whether the server really answers is unknown for this port.",
             "Say this is uncertain. Change nothing.")
        }
    }
}
