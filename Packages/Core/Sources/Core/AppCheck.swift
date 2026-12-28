import Foundation

/// 「排查这个应用」:记下开始时间 → 用户重做一遍出错的操作 → 对没连成的目标按现在的规则各试一次。
/// 该走代理的绝不直连;规则本来就是直连、又不通时,才再试一次走代理。
/// 记录本身不多花资源,只是从已有的连接日志里取这段时间的。
public struct AppCheck: Sendable, Equatable {
    public enum Phase: Sendable, Equatable { case recording, comparing, done }

    public let processID: ProcessID
    public let startedAt: Date
    public internal(set) var phase = Phase.recording
    /// 期间记录到的目标数。0 = 没录到,不能说「都正常」。
    public internal(set) var destinationCount = 0
    /// 期间被用户规则拦下的目标。
    public internal(set) var blockedHosts: [String] = []
    public internal(set) var checks: [TargetCheck] = []

    /// 最多试几个目标。
    static let limit = 3

    public init(processID: ProcessID, startedAt: Date) {
        self.processID = processID
        self.startedAt = startedAt
    }
}

/// 一次试连,「排查这个应用」和 AI 排查共用:只走规则指定的那条路(见 `TargetCheckRequestDTO`)。
public struct TargetCheck: Sendable, Equatable, Identifiable {
    public struct Result: Sendable, Equatable {
        public let rule: ProxyRule
        /// nil = 没有试。
        public let trial: RouteTrial?
        /// 规则是直连、直连又不行时,走代理的结果。
        public let proxied: RouteTrial?

        public init(rule: ProxyRule, trial: RouteTrial?, proxied: RouteTrial? = nil) {
            self.rule = rule
            self.trial = trial
            self.proxied = proxied
        }
    }

    public let id: String
    public let processID: ProcessID
    public let host: String
    public let port: UInt16
    public let serverName: String?
    public let mayGoDirect: Bool
    /// Rules may depend on what started the app, so the check has to know it as well.
    public let launchers: [String]?
    public internal(set) var result: Result?
    public var displayHost: String { serverName ?? host }

    public init(id: String, processID: ProcessID, host: String, port: UInt16, serverName: String?, mayGoDirect: Bool, launchers: [String]? = nil) {
        self.id = id
        self.processID = processID
        self.host = host
        self.port = port
        self.serverName = serverName
        self.mayGoDirect = mayGoDirect
        self.launchers = launchers
    }
}

/// 一种走法试出来的结果。
public struct RouteTrial: Sendable, Equatable {
    public let failure: ConnectionFailure?
    /// 真的收到了对方的数据;否则只知道连接建立了。
    public let replied: Bool
    public let httpStatus: Int?
    public let millis: Int

    public init(failure: ConnectionFailure? = nil, replied: Bool = false, httpStatus: Int? = nil, millis: Int = 0) {
        self.failure = failure
        self.replied = replied
        self.httpStatus = httpStatus
        self.millis = millis
    }
}

/// 试出来说明什么。越靠前越该先告诉用户。
public enum CheckConclusion: Int, Sendable, Equatable {
    /// 规则是直连,直连不通、走代理能通。
    case onlyProxyWorks
    /// 没有代理可用、连不上代理,或代理不接受。
    case proxyDown
    case proxyCannotReachTarget, targetUnreachable
    /// 连得上,但对方回了错误码。
    case refused
    /// 代理接受了连接,但这个端口没法问对方一句,确认不了通没通。
    case unconfirmed
    case worksNow
    /// 规则已经变了,没有试。
    case notTested
    /// 扩展没有回应。
    case noAnswer
}

public extension TargetCheck {
    var conclusion: CheckConclusion {
        guard let result else { return .noAnswer }
        guard let trial = result.trial else { return .notTested }
        if let failure = trial.failure {
            guard result.rule == .proxied else {
                // 代理常常先答应再去连,收到回话才算通。
                return result.proxied.map { $0.failure == nil && $0.replied } == true ? .onlyProxyWorks : .targetUnreachable
            }
            return failure.step == .proxyTarget || failure.step == .transfer ? .proxyCannotReachTarget : .proxyDown
        }
        if (trial.httpStatus ?? 0) >= 400 { return .refused }
        return result.rule == .proxied && !trial.replied ? .unconfirmed : .worksNow
    }
}

extension AppCheck {
    mutating func record(_ id: String, _ result: TargetCheck.Result) {
        guard let index = checks.firstIndex(where: { $0.id == id }) else { return }
        checks[index].result = result
        if checks.allSatisfy({ $0.result != nil }) { phase = .done }
    }
}

public extension AppCheck {
    /// 几个目标结果不同时,取最该处理的那个。
    var conclusion: CheckConclusion {
        checks.map(\.conclusion).min { $0.rawValue < $1.rawValue } ?? .noAnswer
    }
}

extension Reducer {
    static func reduceAppCheck(_ state: AppState, _ action: Action) -> (AppState, [Effect])? {
        var state = state
        switch action {
        case .startAppCheck(let processID, let now):
            state.appCheck = AppCheck(processID: processID, startedAt: now)
        case .finishAppCheck:
            return finishAppCheck(state)
        case .agentCheckRequested(let check):
            state.agentChecks[check.id] = check
            return (state, [.checkTarget(check)])
        case .agentCheckFinished(let id):
            state.agentChecks[id] = nil
        case .targetCheckReceived(let id, let result):
            state.agentChecks[id]?.result = result
            state.appCheck?.record(id, result)
        case .appCheckTimedOut(let startedAt):
            guard state.appCheck?.startedAt == startedAt, state.appCheck?.phase == .comparing else { return (state, []) }
            state.appCheck?.phase = .done
        default:
            return nil
        }
        return (state, [])
    }

    private static func finishAppCheck(_ state: AppState) -> (AppState, [Effect]) {
        guard var check = state.appCheck, check.phase == .recording else { return (state, []) }
        let seen = AppDestination.list(for: check.processID, in: state.connectionLog, since: check.startedAt).map(\.latest)
        check.destinationCount = seen.count
        check.blockedHosts = seen.filter { $0.rule == .block && $0.insight?.decision != .udpPolicy }.map(\.displayHost)
        // 用户说了操作失败,所以对方回错误码的也再试一次。
        check.checks = seen.filter {
            guard $0.rule == .proxied || $0.rule == .direct, $0.insight?.isUDP != true else { return false }
            return $0.problem != nil || ($0.insight?.httpStatus ?? 0) >= 400
        }
        .prefix(AppCheck.limit)
        .map {
            TargetCheck(id: $0.id, processID: check.processID, host: $0.host, port: $0.port,
                        serverName: $0.insight?.serverName, mayGoDirect: $0.rule == .direct, launchers: $0.launchers)
        }
        check.phase = check.checks.isEmpty ? .done : .comparing
        var state = state
        state.appCheck = check
        return (state, check.checks.map { .checkTarget($0) })
    }
}
