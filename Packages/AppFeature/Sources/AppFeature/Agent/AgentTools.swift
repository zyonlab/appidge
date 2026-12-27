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

    init(store: Store, isStopped: @escaping @MainActor () -> Bool, checkTimeout: Duration = .seconds(30)) {
        self.store = store
        self.isStopped = isStopped
        self.checkTimeout = checkTimeout
    }

    func call(_ name: String, _ arguments: Object, access: AgentAccess, client: String) async throws -> Object {
        switch name {
        case "get_status": return status(access)
        case "list_problem_apps": return problemApps()
        case "diagnose_app": return try diagnose(try text(arguments, "app"), access)
        case "list_rules": return rules(access)
        case "test_route": return try await testRoute(try target(arguments))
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
            ["app": app.value, "name": name(app), "failing_destinations": count]
        }
        return ["apps": Array(apps), "window_hours": 24]
    }

    private func diagnose(_ query: String, _ access: AgentAccess) throws -> Object {
        let known = store.state.processes.values
        guard let app = known.first(where: { $0.id.value == query })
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
        let healthy = destinations.count { $0.latest.problem == nil && $0.latest.rule != .block } - refused.count
        return [
            "app": app.id.value, "name": name(app.id), "problems": Array(groups),
            "http_errors": refused.prefix(10).map { describe($0, access) },
            "blocked_by_user_rule": destinations.count { $0.latest.rule == .block && $0.latest.insight?.decision != .udpPolicy },
            "working_destinations": healthy
        ]
    }

    private func describe(_ destination: AppDestination, _ access: AgentAccess) -> Object {
        let entry = destination.latest, insight = entry.insight
        var result: Object = [
            "target_id": id(for: Target(app: entry.processID, host: entry.host, port: entry.port, serverName: insight?.serverName)),
            "destination": shown(entry.displayHost, access), "address_type": HostMask.addressType(entry.host),
            "port": Int(entry.port), "transport": insight?.isUDP == true ? "udp" : "tcp",
            "route": route(entry.rule), "attempts": destination.count,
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
            return ["rule": index + 1, "app": rule.appPattern, "destination": shown(rule.hostPattern, access),
                    "port": ports ?? "any", "action": route(rule.action), "enabled": rule.isEnabled]
        }
        return ["rules": rules, "note": "The first matching enabled rule wins. If none matches, the connection goes direct."]
    }

    /// 由扩展从这台 Mac 真的连一次,两种走法各试一遍。
    private func testRoute(_ target: Target) async throws -> Object {
        guard !isStopped(), store.state.extensionActivation.isRunning else {
            throw AgentToolError(message: "appidge is not taking over traffic, so routes can't be tested.")
        }
        guard !isChecking else { throw AgentToolError(message: "Another route test is running. Try again when it finishes.") }
        isChecking = true
        defer { isChecking = false }
        let check = RouteCheck(id: "agent-\(UUID().uuidString)", host: target.host, port: target.port, serverName: target.serverName)
        store.dispatch(.agentCheckRequested(check))
        defer { store.dispatch(.agentCheckFinished(id: check.id)) }
        let deadline = ContinuousClock.now + checkTimeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            guard let answer = store.state.agentChecks[check.id], let direct = answer.direct else { continue }
            return ["direct": trial(direct), "proxy": answer.proxied.map { trial($0) } ?? ["result": "no_proxy_configured"]]
        }
        throw AgentToolError(message: "The route test got no answer in time.")
    }

    private func trial(_ trial: RouteTrial) -> Object {
        var result: Object = ["millis": trial.millis]
        if let failure = trial.failure {
            result["result"] = "failed"
            result.merge(["step": failure.step.rawValue, "cause": failure.cause.rawValue]) { $1 }
        } else {
            result["result"] = trial.replied ? "replied" : "connected"
            if let status = trial.httpStatus { result["http_status"] = status }
        }
        return result
    }

    // MARK: 建议

    private func propose(_ arguments: Object, _ access: AgentAccess, _ client: String) throws -> Object {
        guard access.canPropose else {
            throw AgentToolError(message: "The user only allows viewing. Tell them which rule to add in appidge's Rules tab instead.")
        }
        let target = try target(arguments), scope = try text(arguments, "scope")
        guard ["destination", "app"].contains(scope) else { throw AgentToolError(message: "scope must be destination or app.") }
        let action: ProxyRule
        switch try text(arguments, "action") {
        case "direct": action = .direct
        case "proxy": action = .proxied
        default: throw AgentToolError(message: "action must be direct or proxy.")
        }
        guard proposals.count(where: { $0.status == .pending }) < Self.pendingCap else {
            throw AgentToolError(message: "Too many proposals are waiting for the user. Wait for an answer first.")
        }
        let proposal = AgentProposal(
            id: "p-\(UUID().uuidString.prefix(8))", client: client, processID: target.app, host: scope == "app" ? "*" : target.host,
            port: arguments["this_port_only"] as? Bool == true ? target.port : nil, action: action,
            reason: HostMask.clean(try text(arguments, "reason"), limit: 200)
        )
        let rule = proposal.rule
        // 同样范围的规则已经有了:加进去等于改用户的规则,只能由用户自己改。
        if let index = store.state.rules.firstIndex(where: {
            $0.appPattern == rule.appPattern && $0.hostPattern == rule.hostPattern && $0.portRange == rule.portRange
        }) {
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
            throw AgentToolError(message: "Unknown target_id. Call diagnose_app to get a current one.")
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

    private func name(_ app: ProcessID) -> String {
        HostMask.clean(store.state.catalog[app]?.displayName ?? store.state.processes[app]?.displayName ?? app.value, limit: 60)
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
