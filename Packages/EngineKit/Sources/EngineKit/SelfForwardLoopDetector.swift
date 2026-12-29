/// 「来源即上游」主动环判定 —— 确定性、单条 flow 即判,零阈值零窗口。
///
/// 转发环的充分条件其实不需要任何速率/时序统计:一条被判 `.proxied` 的 flow,若它的**来源进程**
/// 与「即将拨号的本机上游端口的监听进程」是同一个软件(见 ``ProcessFamily/isSameSoftware(asListener:)``),
/// 那么把它转发给上游就是把它转发回它自己——按定义成环,当场可报。这是 ``LoopDetector``
/// (速率启发式,60 次/0.25s)之上的一级判定:速率检测对慢环(每圈一次 TCP+SOCKS 握手,
/// 未必冲得到 240/s)可能永远不触发,而这里两跳都不用等;速率检测退居兜底,只覆盖
/// 「监听者解析失败」的 fail-open 缺口。
///
/// 为什么必须比「进程家族」而不是 pid 相等:yunti 一类多进程代理,监听配置端口的进程和实际
/// 出站的进程**不是同一个**(真机实锤,见 `ProcessPathResolver` 的类型注释)。
///
/// 与 ``LoopDetector`` 同一套设计纪律:纯值类型、无 I/O、不读时钟(时间戳一律调用方传入),
/// 任意隔离域可用。监听者解析(全进程表遍历)是毫秒级系统调用,**不在**本类型内——调用方拿着
/// `portsToResolve` 异步解析后经 ``storeListener(_:forPort:now:)`` 回灌,TTL 缓存;缓存冷/过期
/// 一律 fail-open(不判环),宁漏勿误。
public struct SelfForwardLoopDetector: Sendable {

    /// 一次判定的产出:是否成环 + 需要调用方发起异步解析的端口(已做在途去重)。
    public struct Verdict: Sendable, Equatable {
        public let isLoop: Bool
        public let portsToResolve: [UInt16]
    }

    /// 监听者缓存的有效期。过期后旧值**不再用于判环**(pid 可能已易主/代理已重启),
    /// 等待重新解析——fail-open。
    private let cacheTTLSeconds: Double
    /// 同一来源两次 `loopDetected` 上报之间的最小间隔(环存续期间每条 flow 都会命中,
    /// 不节流会拿转发速率刷爆 XPC)。
    private let reportIntervalSeconds: Double
    /// 解析在途的超时:发起解析后迟迟没有 `storeListener` 回灌(解析任务挂了/被丢弃),
    /// 超过此时限允许重新发起。
    private let resolutionTimeoutSeconds: Double

    private var listenerCache: [UInt16: (family: ProcessFamily?, at: Double)] = [:]
    private var resolutionRequestedAt: [UInt16: Double] = [:]
    private var lastReportedAt: [String: Double] = [:]

    public init(
        cacheTTLSeconds: Double = 30,
        reportIntervalSeconds: Double = 5,
        resolutionTimeoutSeconds: Double = 10
    ) {
        self.cacheTTLSeconds = cacheTTLSeconds
        self.reportIntervalSeconds = reportIntervalSeconds
        self.resolutionTimeoutSeconds = resolutionTimeoutSeconds
    }

    /// 对一条即将转发的 flow 判定。`flowFamily` 是来源进程的家族信息(解析失败传 nil,fail-open);
    /// `localCandidatePorts` 是本次路由里指向**本机**的候选上游端口(远程上游不可能构成本机环,
    /// 调用方已过滤;空列表 = 与本机上游无关,直接惰性返回)。
    public mutating func evaluate(
        flowFamily: ProcessFamily?, localCandidatePorts: [UInt16], now: Double
    ) -> Verdict {
        var isLoop = false
        var portsToResolve: [UInt16] = []

        for port in localCandidatePorts {
            if let cached = listenerCache[port], now - cached.at < cacheTTLSeconds {
                if let listener = cached.family, let flowFamily, flowFamily.isSameSoftware(asListener: listener) {
                    isLoop = true
                }
                continue
            }
            // 缓存冷/过期:fail-open,不判环;把解析请求交还调用方(在途去重 + 超时重试)。
            if let requestedAt = resolutionRequestedAt[port], now - requestedAt < resolutionTimeoutSeconds {
                continue
            }
            resolutionRequestedAt[port] = now
            portsToResolve.append(port)
        }
        return Verdict(isLoop: isLoop, portsToResolve: portsToResolve)
    }

    /// 回灌一次监听者解析结果。`family` 为 nil 表示「该端口当前无监听者/解析不出」——同样缓存
    /// (负缓存),TTL 内不再反复发起注定失败的全进程表遍历。
    public mutating func storeListener(_ family: ProcessFamily?, forPort port: UInt16, now: Double) {
        listenerCache[port] = (family, now)
        resolutionRequestedAt.removeValue(forKey: port)
    }

    /// app 换了排除名单:刚报过的来源可能已不在里面,再绕圈要立刻能报,不能等节流过去。
    public mutating func forgetReports() { lastReportedAt.removeAll(keepingCapacity: true) }

    /// 判环后是否该向 app 上报(同一来源按 `reportIntervalSeconds` 节流)。
    public mutating func shouldReport(sourceKey: String, now: Double) -> Bool {
        if let last = lastReportedAt[sourceKey], now - last < reportIntervalSeconds {
            return false
        }
        // 上限防御:key 是来源路径/标识,量级本就有限;真被打爆时整体清空重来,不做 LRU。
        if lastReportedAt.count >= 256 { lastReportedAt.removeAll(keepingCapacity: true) }
        lastReportedAt[sourceKey] = now
        return true
    }
}

import IPCContract

extension SelfForwardLoopDetector {
    /// 一条已解析路由里指向**本机**的候选上游端口(远程上游的出站不经过本机 NE,不可能构成
    /// 本机环,直接排除)。链只看第一跳(扩展只拨它);故障转移/负载均衡列全部候选
    /// (任一台都可能被拨到)。
    /// 这条连接有没有可能成环:只有走代理、且代理在本机才会绕回来。判成环的后果是该应用从此直连,
    /// 所以被拦截的应用反复重试、远程代理下的高并发都不能算。
    public static func canLoop(rule: ProxyRuleDTO, route: ResolvedRoute) -> Bool {
        rule == .proxied && !localCandidatePorts(of: route).isEmpty
    }

    public static func localCandidatePorts(of route: ResolvedRoute) -> [UInt16] {
        let candidates: [ProxyServerDTO]
        switch route {
        case .direct, .unavailable: return []
        case .single(let server): candidates = [server]
        case .chain(let servers): candidates = servers.first.map { [$0] } ?? []
        case .failover(let servers), .loadBalance(let servers): candidates = servers
        }
        return candidates.filter { LoopbackDetector.isLoopback(host: $0.host) }.map(\.port)
    }
}

/// 进程亲缘信息。值语义、可注入构造,真实采样在 ``ListeningProcessFamilyResolver``(系统调用,不进单测)。
public struct ProcessFamily: Sendable, Equatable {
    public let pid: Int32
    public let parentPid: Int32?
    public let groupID: Int32?
    /// 进程组的组长是 launchd 直接启动的,也就是一个正常打开的 app 或系统服务。
    /// 终端、脚本、AI 工具里启动的程序,组长的父进程是 shell 之类,这里是 false。
    public let isAppGroup: Bool

    public init(pid: Int32, parentPid: Int32? = nil, groupID: Int32? = nil, isAppGroup: Bool = false) {
        self.pid = pid
        self.parentPid = parentPid
        self.groupID = groupID
        self.isAppGroup = isAppGroup
    }

    /// 和监听代理端口的 `listener` 是不是同一个软件。判成是,这个程序就会改成直连,所以宁可漏判:
    /// - 同一个进程:ClashX(核心在 app 进程里)、Clash Party 的 mihomo、xray 都是自己监听自己出站;
    /// - 代理启动的子进程;
    /// - 同一个 app 里的进程(云梯和它的 xray):同进程组,且组长是正常打开的 app。
    ///
    /// 「启动了代理」和「同一个父进程」都不算:从同一个终端或 Claude Code 里启动代理,不等于它们是代理。
    public func isSameSoftware(asListener listener: ProcessFamily) -> Bool {
        if pid == listener.pid || parentPid == listener.pid { return true }
        guard isAppGroup, listener.isAppGroup, let groupID, groupID > 1 else { return false }
        return groupID == listener.groupID
    }
}
