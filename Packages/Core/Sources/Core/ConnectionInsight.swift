import Foundation

/// 一条连接的「为什么」:走法依据、耗时、失败原因、谁先断开。由扩展在连接开始和结束时给出
/// (`IPCContract.ConnectionInsightDTO` 的孪生)。旧扩展、旧日志没有。
public struct ConnectionInsight: Sendable, Equatable, Codable {
    public var decision: DecisionSource?
    public var ruleID: String?
    public var isUDP: Bool
    /// 应用直接连 IP 时,从 TLS 首包读到的域名。只供展示,规则按实际连接的地址匹配。
    public var serverName: String?
    public var connectMillis: Int?
    public var firstByteMillis: Int?
    public var failure: ConnectionFailure?
    public var endedBy: ConnectionSide?
    /// 不该有却实际经过的代理(系统报告的地址)。正常为 nil。
    public var detour: String?
    /// 没加密的 HTTP:对方第一个回复的状态码。
    public var httpStatus: Int?

    public init(decision: DecisionSource? = nil, ruleID: String? = nil, isUDP: Bool = false) {
        self.decision = decision
        self.ruleID = ruleID
        self.isUDP = isUDP
    }
}

public enum DecisionSource: String, Sendable, Equatable, Codable, CaseIterable {
    case matchRule, processRule, defaultDirect
    case udpPolicy, privateNetwork, appleInfrastructure, localProxy, loopBypass
}

public enum ConnectionSide: String, Sendable, Equatable, Codable, CaseIterable {
    case app, remote
}

public struct ConnectionFailure: Sendable, Equatable, Codable {
    public enum Step: String, Sendable, Equatable, Codable, CaseIterable {
        case proxyConnect, proxyHandshake, proxyTarget, directConnect, transfer
    }

    public enum Cause: String, Sendable, Equatable, Codable, CaseIterable {
        case refused, timeout, unreachable, dns, authentication, rejected, protocolMismatch, reset, closedEarly, other
        /// 规则要走代理,但没有可用的代理。
        case noProxy
    }

    public let step: Step
    public let cause: Cause
    /// 出问题的那台代理 `host:port`。
    public let at: String?
    /// 归不了类时的原始错误。
    public let detail: String?

    public init(step: Step, cause: Cause, at: String? = nil, detail: String? = nil) {
        self.step = step
        self.cause = cause
        self.at = at
        self.detail = detail
    }
}

public extension ConnectionLogEntry {
    /// 还占着资源的连接:连接中或已建立。
    var isLive: Bool { phase == .connecting || phase == .opened }

    /// 走了代理、发出过数据,却到结束都没收到一个字节。UDP 单向发送很常见,不算。
    var endedWithoutReply: Bool {
        phase == .closed && rule == .proxied && bytesUp > 0 && bytesDown == 0 && insight?.isUDP != true
    }

    /// 发出了请求、好几秒没收到回应,但还没结束。应用放弃之后扩展还会等一阵(见 `TCPRelay.appClosedLinger`),
    /// 这期间既不算失败,也不能算正常。
    func isAwaitingReply(now: Date) -> Bool {
        isLive && (rule == .proxied || rule == .direct) && insight?.isUDP != true
            && bytesUp > 0 && bytesDown == 0 && now.timeIntervalSince(openedAt) >= 5
    }

    /// 给人看的目标:只知道 IP 时换成读到的域名。
    var displayHost: String { insight?.serverName ?? host }
}
