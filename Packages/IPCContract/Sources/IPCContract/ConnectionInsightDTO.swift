/// 连接断在哪一步。
public enum FailureStepDTO: String, Sendable, Equatable, Codable, CaseIterable {
    /// 连不上代理本身。
    case proxyConnect
    /// 连上了代理,但握手没通过(不应答、要认证、协议不对)。
    case proxyHandshake
    /// 代理正常,是它连不到目标。
    case proxyTarget
    /// 直连目标没连上。
    case directConnect
    /// 已经在传数据,中途断了。
    case transfer
}

public enum FailureCauseDTO: String, Sendable, Equatable, Codable, CaseIterable {
    case refused, timeout, unreachable, dns, authentication, rejected, protocolMismatch, reset, closedEarly, other
    /// 规则要走代理,但没有可用的代理。
    case noProxy
}

public struct ConnectionFailureDTO: Sendable, Equatable, Codable {
    public let step: FailureStepDTO
    public let cause: FailureCauseDTO
    /// 出问题的那台代理 `host:port`(故障转移、代理链里才分得清是哪台)。
    public let at: String?
    /// 归不了类时的原始错误。
    public let detail: String?

    public init(step: FailureStepDTO, cause: FailureCauseDTO, at: String? = nil, detail: String? = nil) {
        self.step = step
        self.cause = cause
        self.at = at
        self.detail = detail
    }
}

/// 为什么这么走。前三种来自用户的设置,其余是内置规则。
public enum DecisionSourceDTO: String, Sendable, Equatable, Codable, CaseIterable {
    case matchRule, processRule, defaultDirect
    case udpPolicy, privateNetwork, appleInfrastructure, localProxy, loopBypass
}

public enum ConnectionSideDTO: String, Sendable, Equatable, Codable, CaseIterable {
    case app, remote
}

/// 一条连接的「为什么」:走法依据、各步耗时、失败原因、谁先断开。只随连接事件带一次,不逐包记录。
public struct ConnectionInsightDTO: Sendable, Equatable, Codable {
    public var decision: DecisionSourceDTO?
    /// `decision == .matchRule` 时命中的规则 id。
    public var ruleID: String?
    public var isUDP = false
    /// 应用直接连 IP 时,从 TLS 首包里读到的域名。
    public var serverName: String?
    /// 拨号加握手用了多久。
    public var connectMillis: Int?
    /// 从连上到收到第一个字节。
    public var firstByteMillis: Int?
    public var failure: ConnectionFailureDTO?
    /// 先结束的一边。
    public var endedBy: ConnectionSideDTO?
    /// 不该有却实际经过的代理(系统报告的地址)。正常为 nil。
    public var detour: String?
    /// 没加密的 HTTP:对方第一个回复的状态码。
    public var httpStatus: Int?

    public init(decision: DecisionSourceDTO? = nil, ruleID: String? = nil, isUDP: Bool = false) {
        self.decision = decision
        self.ruleID = ruleID
        self.isUDP = isUDP
    }
}
