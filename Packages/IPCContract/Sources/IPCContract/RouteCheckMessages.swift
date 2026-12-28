/// app → 扩展:把这个目标按直连和走代理各试一次。由扩展来试,因为 app 自己的连接也会被规则接管。
public struct RouteCheckRequestDTO: Sendable, Equatable, Codable {
    public let id: String
    public let host: String
    public let port: UInt16
    public let serverName: String?

    public init(id: String, host: String, port: UInt16, serverName: String? = nil) {
        self.id = id
        self.host = host
        self.port = port
        self.serverName = serverName
    }
}

public struct RouteTrialDTO: Sendable, Equatable, Codable {
    public let failure: ConnectionFailureDTO?
    /// 真的收到了对方的数据。端口不认识、不知道该发什么时只能确认连接建立,为 false。
    public let replied: Bool
    public let httpStatus: Int?
    public let millis: Int

    public init(failure: ConnectionFailureDTO? = nil, replied: Bool = false, httpStatus: Int? = nil, millis: Int) {
        self.failure = failure
        self.replied = replied
        self.httpStatus = httpStatus
        self.millis = millis
    }
}

/// 扩展 → app。`proxied` 为 nil 表示没配代理。
public struct RouteCheckResultDTO: Sendable, Equatable, Codable {
    public let id: String
    public let direct: RouteTrialDTO
    public let proxied: RouteTrialDTO?

    public init(id: String, direct: RouteTrialDTO, proxied: RouteTrialDTO?) {
        self.id = id
        self.direct = direct
        self.proxied = proxied
    }
}

/// app → 扩展:按这个应用现在的规则试连一个目标。**只走规则指定的那条路**,该走代理的绝不直连。
public struct TargetCheckRequestDTO: Sendable, Equatable, Codable {
    public let id: String
    public let app: String
    public let host: String
    public let port: UInt16
    public let serverName: String?
    /// 出问题时它本来就是直连的。否则就算规则现在算出来是直连也不试。
    public let mayGoDirect: Bool
    /// What started the app, so that rules covering launched processes are applied here too.
    public let launchers: [String]?

    public init(id: String, app: String, host: String, port: UInt16, serverName: String? = nil, mayGoDirect: Bool, launchers: [String]? = nil) {
        self.id = id
        self.app = app
        self.host = host
        self.port = port
        self.serverName = serverName
        self.mayGoDirect = mayGoDirect
        self.launchers = launchers
    }
}

/// 扩展 → app。
public struct TargetCheckResultDTO: Sendable, Equatable, Codable {
    public let id: String
    /// 规则指定的走法。
    public let rule: ProxyRuleDTO
    /// 按这个走法试的结果。nil = 没有试(被拦截,或不许直连)。
    public let trial: RouteTrialDTO?
    /// 只有规则是直连、直连又不行时,才再试代理。
    public let proxied: RouteTrialDTO?

    public init(id: String, rule: ProxyRuleDTO, trial: RouteTrialDTO?, proxied: RouteTrialDTO? = nil) {
        self.id = id
        self.rule = rule
        self.trial = trial
        self.proxied = proxied
    }
}
