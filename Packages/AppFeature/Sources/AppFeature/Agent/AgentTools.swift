import Core
import Foundation

/// AI 助手能做到哪一步。只有用户能在设置里改。
public struct AgentAccess: Sendable, Equatable {
    /// 可以提出加规则的建议;每条都要用户在 appidge 里点头。
    public var canPropose: Bool
    /// 可以看完整的目标地址;无痕时不算数。
    public var showsHosts: Bool

    public init(canPropose: Bool = false, showsHosts: Bool = false) {
        self.canPropose = canPropose
        self.showsHosts = showsHosts
    }
}

/// AI 建议加的一条规则,等用户决定。
public struct AgentProposal: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable { case pending, accepted, declined }

    public let id: String
    public let client: String
    public let processID: ProcessID
    /// `*` = 这个应用的所有目标。
    public let host: String
    /// nil = 所有端口。
    public let port: UInt16?
    public let action: ProxyRule
    /// AI 写的理由,原样当作它说的话展示。
    public let reason: String
    public internal(set) var status = Status.pending

    var rule: ProxyMatchRule {
        ProxyMatchRule(id: RuleID(UUID().uuidString), appPattern: processID.value, hostPattern: host,
                       portRange: port.map { $0...$0 }, action: action)
    }
}

/// 工具报给 AI 的错误,文字给模型看。
struct AgentToolError: Error { let message: String }

/// AI 能调用的工具。只读内存里的状态,只交出排障要用的部分:
/// 不给完整日志、流量数字、正常目标、代理地址和密码;不能改删规则、换代理、停接管。
@MainActor
final class AgentTools {
    typealias Object = [String: Any]

    private struct Target: Hashable { let app: ProcessID, host: String, port: UInt16, serverName: String? }

    private static let targetCap = 300
    private static let pendingCap = 3
    /// 只看最近一天。
    private static let window: TimeInterval = 86_400

    private let store: Store
    private let isStopped: @MainActor () -> Bool
    private let checkTimeout: Duration
    private(set) var proposals: [AgentProposal] = []
    /// 编号 → 真实目标。真实地址只在 appidge 里。
    private var targets: [String: Target] = [:]
    private var targetIDs: [Target: String] = [:]
    private var nextTarget = 1
    private var isChecking = false
    private let localNetwork: @Sendable () async -> LocalNetwork
    /// 最近查出的结论;建议规则要有它撑着。
    private var verdicts: [Target: (diagnosis: AgentDiagnosis, at: ContinuousClock.Instant)] = [:]
    /// 用户点「MCP 分析」选中的连接,编号 → 当时的样子。旧的先走。
    private var records: [(id: String, entry: ConnectionLogEntry)] = []

    init(store: Store, isStopped: @escaping @MainActor () -> Bool, checkTimeout: Duration = .seconds(45),
         localNetwork: @escaping @Sendable () async -> LocalNetwork = LocalNetwork.current) {
        self.localNetwork = localNetwork
        self.store = store
        self.isStopped = isStopped
        self.checkTimeout = checkTimeout
    }

    func call(_ name: String, _ arguments: Object, access: AgentAccess, client: String) async throws -> Object {
        switch name {
        case "get_status": return status(access)
        case "list_problem_apps": return problemApps()
        case "diagnose_app": return try diagnose(try text(arguments, "app"), access)
        case "diagnose_connection": return try diagnoseRecord(try text(arguments, "record_id"), access)
        case "list_rules": return rules(access)
        case "check_target": return try await checkTarget(try target(arguments))
        case "propose_rule": return try propose(arguments, access, client)
        case "get_proposal":
            let id = try text(arguments, "proposal_id")
            guard let proposal = proposals.first(where: { $0.id == id }) else { throw AgentToolError(message: "Unknown proposal_id.") }
            return ["proposal_id": id, "status": proposal.status.rawValue]
        default: throw AgentToolError(message: "Unknown tool: \(HostMask.clean(name, limit: 40))")
        }
    }

    /// 用户点了添加或拒绝。
    func resolve(_ id: String, accept: Bool) {
        guard let index = proposals.firstIndex(where: { $0.id == id && $0.status == .pending }) else { return }
        proposals[index].status = accept ? .accepted : .declined
        if accept { store.dispatch(.addMatchRule(proposals[index].rule)) }
    }

    /// 关掉 AI 助手后,之前给过的编号和建议全部作废。
    func forget() {
        (targets, targetIDs, proposals) = ([:], [:], [])
        forgetRecords()
        verdicts = [:]
    }

    /// 用户清了记录:选过的那些也不能再给。
    func forgetRecords() { records = [] }

    /// 用户选中一条连接交给 AI,换一个编号。同一条总是同一个编号。
    func share(_ entry: ConnectionLogEntry) -> String {
        if let index = records.firstIndex(where: { $0.entry.id == entry.id }) {
            records[index].entry = entry
            return records[index].id
        }
        if records.count >= 20 { records.removeFirst() }
        let id = "c-\(UUID().uuidString.prefix(8).lowercased())"
        records.append((id, entry))
        return id
    }

    // MARK: 只看

    private func status(_ access: AgentAccess) -> Object {
        let state = store.state
        let checks = state.healthChecks(isStopped: isStopped())
        return [
            "takeover": isStopped() ? "stopped_by_user" : checks.allSatisfy(\.isPassing) ? "working" : "needs_attention",
            "failed_checks": checks.filter { !$0.isPassing }.map(\.check.rawValue),
            "proxy_count": state.proxyServers.count,
            "has_active_proxy": !state.isProxyMissing,
            "udp_policy": String(describing: state.udpPolicy),
            "incognito": state.isIncognito,
            "permissions": ["propose_rules": access.canPropose, "full_destinations": access.showsHosts && !state.isIncognito],
            "note": "While appidge is on, connections that cannot follow the user's rules are dropped. They never fall back to direct."
        ]
    }

    private func problemApps() -> Object {
        let counts = AppDestination.problemCounts(in: store.state.connectionLog, since: since)
        let apps = counts.sorted { ($0.value, $1.key.value) > ($1.value, $0.key.value) }.prefix(20).map { app, count -> Object in
            ["app": shown(app), "name": name(app), "failing_destinations": count]
        }
        let blocked = AppDestination.udpBlockedCounts(in: store.state.connectionLog, since: since)
            .sorted { ($0.value.total, $1.key.value) > ($1.value.total, $0.key.value) }.prefix(20).map { app, count -> Object in
                ["app": shown(app), "name": name(app)].merging(udpBlocked(count)) { $1 }
            }
        let waiting = Set(store.state.connectionLog.filter { $0.openedAt >= since && $0.isAwaitingReply(now: .now) }.map(\.processID))
            .sorted { $0.value < $1.value }.prefix(20).map { ["app": shown($0), "name": name($0)] }
        return ["apps": Array(apps), "apps_with_no_reply_yet": Array(waiting), "udp_blocked_apps": Array(blocked), "window_hours": 24]
    }

    /// 只给数量,不给目标。
    private func udpBlocked(_ count: AppDestination.UDPBlocked) -> Object {
        ["udp_blocked_destinations": count.total, "udp_blocked_on_port_443": count.onPort443]
    }

    private func diagnose(_ query: String, _ access: AgentAccess) throws -> Object {
        let known = store.state.processes.values
        guard let app = known.first(where: { $0.id.value == query || shown($0.id) == query })
            ?? known.first(where: { $0.displayName.localizedCaseInsensitiveCompare(query) == .orderedSame }) else {
            throw AgentToolError(message: "No connections from this app in the last 24 hours. Ask the user to reproduce the problem, then try again.")
        }
        let destinations = AppDestination.list(for: app.id, in: store.state.connectionLog, since: since)
        let groups = AppDestination.problemGroups(destinations).prefix(8).map { group -> Object in
            var result = problem(group[0].latest.problem)
            result["destinations"] = group.prefix(10).map { describe($0, access) }
            result["destination_count"] = group.count
            return result
        }
        // 连上了但对方回了错误码,也常是用户说的「打不开」。
        let refused = destinations.filter { $0.latest.problem == nil && ($0.latest.insight?.httpStatus ?? 0) >= 400 }
        let waiting = destinations.filter { $0.latest.isAwaitingReply(now: .now) }
        let healthy = destinations.count { $0.latest.problem == nil && $0.latest.rule != .block } - refused.count - waiting.count
        let blocked = AppDestination.udpBlockedCounts(in: store.state.connectionLog, since: since)[app.id] ?? .init()
        return [
            "app": shown(app.id), "name": name(app.id), "problems": Array(groups),
            "http_errors": refused.prefix(10).map { describe($0, access) },
            "no_reply_yet": waiting.prefix(10).map { describe($0, access) },
            "blocked_by_user_rule": destinations.count { $0.latest.rule == .block && $0.latest.insight?.decision != .udpPolicy },
            "working_destinations": healthy
        ].merging(udpBlocked(blocked)) { $1 }
    }

    /// 用户亲自选的一条,连接正常也能看;目标照样按权限缩短,不给流量。
    private func diagnoseRecord(_ id: String, _ access: AgentAccess) throws -> Object {
        guard let record = records.first(where: { $0.id == id }) else {
            throw AgentToolError(message: "This record is gone: the user cleared it, or MCP or appidge was restarted. "
                + "Ask the user to select the connection in the Activity tab and click the MCP analysis button again.")
        }
        // 还在表里就用最新的:选的时候可能还没连完。
        let entry = store.state.connectionLog.last { $0.id == record.entry.id } ?? record.entry
        var result = describe(entry, access)
        result.merge(["app": shown(entry.processID), "name": name(entry.processID)]) { $1 }
        if let problem = entry.problem {
            result["result"] = "failed"
            result.merge(self.problem(problem)) { $1 }
        } else {
            result["result"] = entry.rule == .block ? "blocked" : entry.isLive ? "open" : "closed_normally"
        }
        if let millis = entry.insight?.connectMillis { result["connect_millis"] = millis }
        if let millis = entry.insight?.firstByteMillis { result["reply_millis"] = millis }
        if let side = entry.insight?.endedBy { result["closed_first_by"] = side.rawValue }
        return result
    }

    private func describe(_ destination: AppDestination, _ access: AgentAccess) -> Object {
        describe(destination.latest, access).merging(["attempts": destination.count]) { $1 }
    }

    private func describe(_ entry: ConnectionLogEntry, _ access: AgentAccess) -> Object {
        let insight = entry.insight
        var result: Object = [
            "target_id": id(for: Target(app: entry.processID, host: entry.host, port: entry.port, serverName: insight?.serverName)),
            "destination": shown(entry.displayHost, access), "address_type": HostMask.addressType(entry.host),
            "port": Int(entry.port), "transport": insight?.isUDP == true ? "udp" : "tcp",
            "route": route(entry.rule),
            "minutes_ago": max(0, Int(Date().timeIntervalSince(entry.openedAt) / 60))
        ]
        if let decision = insight?.decision { result["decided_by"] = decision.rawValue }
        if let index = store.state.rules.firstIndex(where: { $0.id.value == insight?.ruleID }) { result["rule"] = index + 1 }
        if let status = insight?.httpStatus { result["http_status"] = status }
        return result
    }

    /// 不带原始错误和代理地址。
    private func problem(_ problem: ConnectionProblem?) -> Object {
        switch problem {
        case .failure(let step, let cause, _): ["step": step.rawValue, "cause": cause.rawValue]
        case .detour: ["step": "route", "cause": "went_through_another_proxy_outside_appidge"]
        case .noReply: ["step": "proxyTarget", "cause": "no_reply_through_proxy"]
        case .unspecified, nil: ["step": "unknown", "cause": "unknown"]
        }
    }

    private func rules(_ access: AgentAccess) -> Object {
        let rules = store.state.rules.prefix(200).enumerated().map { index, rule -> Object in
            let ports = rule.portRange.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound)" }
            return ["rule": index + 1, "app": HostMask.hideUser(rule.appPattern), "destination": shown(rule.hostPattern, access),
                    "port": ports ?? "any", "action": route(rule.action), "enabled": rule.isEnabled,
                    "includes_processes_started_by_app": rule.includesLaunched]
        }
        return ["rules": rules, "note": "The first matching enabled rule wins. If none matches, the connection goes direct."]
    }

}

extension AgentTools {
    // MARK: 固定流程

    /// 按固定顺序查一个目标。试连只走规则指定的那条路,该走代理的绝不直连。
    private func checkTarget(_ target: Target) async throws -> Object {
        guard !isChecking else { throw AgentToolError(message: "Another check is running. Try again when it finishes.") }
        guard let entry = record(of: target) else {
            throw AgentToolError(message: "The record of this target is gone. Ask the user to reproduce the problem, then call diagnose_app again.")
        }
        isChecking = true
        defer { isChecking = false }
        let network = await localNetwork()
        // 同时开着别的 VPN 不影响试连,get_status 里会提到。
        let isReady = store.state.healthChecks(isStopped: isStopped()).allSatisfy { $0.isPassing || $0.check == .noOtherTunnel }
        let early = AgentDiagnosis.beforeTrial(entry, network: network, isReady: isReady)
        let diagnosis = if let early { early } else { AgentDiagnosis.afterTrial(entry, await trial(target, entry)) }
        verdicts[target] = (diagnosis, .now)
        var result = diagnosis.report
        result["network"] = ["online": network.isOnline, "gateway": network.hasGateway, "dns_configured": network.hasDNS,
                             "ipv4": network.hasIPv4, "ipv6": network.hasIPv6]
        return result
    }

    /// 最近一次的样子;表里没了就用用户选中时的。
    private func record(of target: Target) -> ConnectionLogEntry? {
        func isSame(_ entry: ConnectionLogEntry) -> Bool {
            entry.processID == target.app && entry.host == target.host && entry.port == target.port
        }
        return store.state.connectionLog.last(where: isSame) ?? records.last { isSame($0.entry) }?.entry
    }

    private func trial(_ target: Target, _ entry: ConnectionLogEntry) async -> TargetCheck.Result? {
        let check = TargetCheck(id: "agent-\(UUID().uuidString)", processID: target.app, host: target.host, port: target.port,
                                serverName: target.serverName, mayGoDirect: entry.rule == .direct, launchers: entry.launchers)
        store.dispatch(.agentCheckRequested(check))
        defer { store.dispatch(.agentCheckFinished(id: check.id)) }
        let deadline = ContinuousClock.now + checkTimeout
        while ContinuousClock.now < deadline {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return nil }
            if let result = store.state.agentChecks[check.id]?.result { return result }
        }
        return nil
    }

    // MARK: 建议

    private func propose(_ arguments: Object, _ access: AgentAccess, _ client: String) throws -> Object {
        guard access.canPropose else {
            throw AgentToolError(message: "The user only allows viewing. Tell them which rule to add in appidge's Rules tab instead.")
        }
        let target = try target(arguments), scope = try text(arguments, "scope")
        guard ["destination", "app"].contains(scope) else { throw AgentToolError(message: "scope must be destination or app.") }
        // 只能建议走代理,而且要刚查出「直连不行、代理行」。改成直连会绕过代理,只能由用户自己决定。
        guard try text(arguments, "action") == "proxy" else {
            throw AgentToolError(message: "Only proxy rules can be proposed. Never suggest going direct: that would bypass the user's proxy.")
        }
        guard let known = verdicts[target], known.diagnosis.supportsProxyRule, ContinuousClock.now - known.at < .seconds(600) else {
            throw AgentToolError(message: "No evidence for this rule. Call check_target first; only the verdict direct_fails_proxy_works allows a proposal.")
        }
        guard proposals.count(where: { $0.status == .pending }) < Self.pendingCap else {
            throw AgentToolError(message: "Too many proposals are waiting for the user. Wait for an answer first.")
        }
        let proposal = AgentProposal(
            id: "p-\(UUID().uuidString.prefix(8))", client: client, processID: target.app, host: scope == "app" ? "*" : target.host,
            port: arguments["this_port_only"] as? Bool == true ? target.port : nil, action: .proxied,
            reason: HostMask.clean(try text(arguments, "reason"), limit: 200)
        )
        let rule = proposal.rule
        // 同样范围的规则已经有了:加进去等于改用户的规则,只能由用户自己改。
        if let index = store.state.rules.firstIndex(where: { $0.hasSameScope(as: rule) }) {
            throw AgentToolError(message: "Rule \(index + 1) already covers exactly this. You can't change existing rules; ask the user to edit it.")
        }
        if proposals.count >= 50 { proposals.removeFirst() }
        proposals.append(proposal)
        return ["proposal_id": proposal.id, "status": "pending",
                "note": "Nothing has changed yet. The user must confirm in the appidge window. Check get_proposal after they answer."]
    }

    // MARK: 公用

    private var since: Date { Date().addingTimeInterval(-Self.window) }

    private func text(_ arguments: Object, _ key: String) throws -> String {
        guard let value = arguments[key] as? String, !value.isEmpty, value.count <= 1000 else {
            throw AgentToolError(message: "Missing or invalid argument: \(key)")
        }
        return value
    }

    private func target(_ arguments: Object) throws -> Target {
        guard let target = targets[try text(arguments, "target_id")] else {
            throw AgentToolError(message: "Unknown target_id. Call diagnose_app or diagnose_connection to get a current one.")
        }
        return target
    }

    private func id(for target: Target) -> String {
        if let id = targetIDs[target] { return id }
        if targets.count >= Self.targetCap { (targets, targetIDs) = ([:], [:]) }
        let id = "t\(nextTarget)"
        nextTarget += 1
        (targets[id], targetIDs[target]) = (target, id)
        return id
    }

    private func shown(_ host: String, _ access: AgentAccess) -> String {
        access.showsHosts && !store.state.isIncognito ? HostMask.clean(host, limit: 253) : HostMask.mask(host)
    }

    /// The identifier handed to the AI; `diagnose_app` accepts it back.
    func shown(_ app: ProcessID) -> String { HostMask.hideUser(app.value) }

    func name(_ app: ProcessID) -> String {
        HostMask.clean(HostMask.hideUser(store.state.catalog[app]?.displayName ?? store.state.processes[app]?.displayName ?? app.value), limit: 60)
    }

    private func route(_ rule: ProxyRule) -> String {
        switch rule {
        case .direct: "direct"
        case .proxied: "proxy"
        case .block: "block"
        case .observe: "not_handled"
        }
    }
}
