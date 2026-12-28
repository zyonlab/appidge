import Foundation

/// 「排查这个应用」:记下开始时间 → 用户重做一遍出错的操作 → 对没连成的目标分别试直连和走代理。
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
    public internal(set) var checks: [RouteCheck] = []

    /// 最多对比几个目标。
    static let limit = 3

    public init(processID: ProcessID, startedAt: Date) {
        self.processID = processID
        self.startedAt = startedAt
    }
}

/// 要对比的一个目标,和两种走法的结果。
public struct RouteCheck: Sendable, Equatable, Identifiable {
    public let id: String
    public let host: String
    public let port: UInt16
    public let serverName: String?
    public var direct: RouteTrial?
    /// 没配代理时为 nil。
    public var proxied: RouteTrial?
    public var displayHost: String { serverName ?? host }

    public init(id: String, host: String, port: UInt16, serverName: String? = nil) {
        self.id = id
        self.host = host
        self.port = port
        self.serverName = serverName
    }
}

/// 给 AI 排查用的一次试连:只走规则指定的那条路(见 `TargetCheckRequestDTO`)。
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
    public internal(set) var result: Result?

    public init(id: String, processID: ProcessID, host: String, port: UInt16, serverName: String?, mayGoDirect: Bool) {
        self.id = id
        self.processID = processID
        self.host = host
        self.port = port
        self.serverName = serverName
        self.mayGoDirect = mayGoDirect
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

    /// 不通 < 通了但被拒绝 < 正常。
    var rank: Int { failure != nil ? 0 : (httpStatus ?? 200) >= 400 ? 1 : 2 }
}

public enum RouteConclusion: Sendable, Equatable {
    case proxyIsBetter, directIsBetter, bothWork, neitherWorks
    /// 有的目标直连好、有的走代理好。
    case mixed
    /// 扩展没有回应。
    case noAnswer
}

extension AppCheck {
    mutating func record(_ id: String, _ direct: RouteTrial, _ proxied: RouteTrial?) {
        guard let index = checks.firstIndex(where: { $0.id == id }) else { return }
        (checks[index].direct, checks[index].proxied) = (direct, proxied)
        if checks.allSatisfy({ $0.direct != nil }) { phase = .done }
    }
}

public extension AppCheck {
    var conclusion: RouteConclusion {
        let answered = checks.compactMap { check in check.direct.map { ($0.rank, check.proxied?.rank ?? 0) } }
        guard !answered.isEmpty else { return .noAnswer }
        let proxyWins = answered.contains { $0.1 > $0.0 }
        // 没配代理时谈不上「直连更好」。
        let directWins = checks.contains { $0.proxied != nil && ($0.direct?.rank ?? 0) > ($0.proxied?.rank ?? 0) }
        if proxyWins && directWins { return .mixed }
        if proxyWins { return .proxyIsBetter }
        if directWins { return .directIsBetter }
        return answered.contains { max($0.0, $0.1) > 0 } ? .bothWork : .neitherWorks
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
        case .routeCheckReceived(let id, let direct, let proxied):
            state.appCheck?.record(id, direct, proxied)
        case .targetCheckReceived(let id, let result):
            state.agentChecks[id]?.result = result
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
        // 用户说了操作失败,所以对方回错误码的也拿来对比。
        check.checks = seen.filter {
            $0.insight?.isUDP != true && ($0.problem != nil || ($0.rule != .observe && ($0.insight?.httpStatus ?? 0) >= 400))
        }
        .prefix(AppCheck.limit)
        .map { RouteCheck(id: $0.id, host: $0.host, port: $0.port, serverName: $0.insight?.serverName) }
        check.phase = check.checks.isEmpty ? .done : .comparing
        var state = state
        state.appCheck = check
        return (state, check.checks.isEmpty ? [] : [.checkRoutes(check.checks)])
    }
}
