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
