import Foundation
import Network
import NetworkExtension
import EngineKit
import IPCContract

/// 透明代理的网络设置构造(放 provider 类外,免得撑大类体)。remote/local 均 nil ⇒ 匹配所有
/// 出站流量,**回环除外**(Apple 文档明说 nil/nil 不含 loopback)——正好与 LoopbackDetector
/// 一致:本地/回环流量不进代理、也不被拦。
///
/// `protocol` 用显式 `.TCP` + `.UDP` 两条,与单条 `.any` 等价(Apple SDK 头文件明确 `.any`
/// 同时匹配 TCP+UDP;ProxyBridge 等真实项目用 `.any` 亦可)。逐协议写只是防御/可读性选择,**不是**
/// 修复本身——"provider connected 却收不到 flow" 的真因是转发环死循环(catch-all + 接管 .direct
/// 并 pump → 自建连接继承系统代理 → Network.framework 代理解析递归),已在 ProxyExtensionProvider
/// 的 handleNewTCPFlow 按进程选择性接管里根治。
enum TransparentProxySettings {
    static func make() -> NETransparentProxyNetworkSettings {
        let settings = NETransparentProxyNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.includedNetworkRules = [
            NENetworkRule(
                remoteNetworkEndpoint: nil, remotePrefix: 0,
                localNetworkEndpoint: nil, localPrefix: 0,
                protocol: .TCP, direction: .outbound
            ),
            NENetworkRule(
                remoteNetworkEndpoint: nil, remotePrefix: 0,
                localNetworkEndpoint: nil, localPrefix: 0,
                protocol: .UDP, direction: .outbound
            )
        ]
        return settings
    }
}

/// `handleNewTCPFlow` 同步解出的、要传给 `beginFlow` 的判定结果:来源身份(含可读显示名)+
/// 最终生效的 rule。打包成一个类型只是为了把 `beginFlow` 的参数数压回 lint 阈值内
/// (处理来源信息的参数原本就有好几个,新增可读进程名会超),不是必须的抽象。
struct FlowOrigin {
    let processID: ProcessIdentifierDTO
    /// 人类可读的进程名(见 `ProcessPathResolver.displayName(fromExecutablePath:)`)。
    /// 解不出可执行文件路径、或路径解不出文件名时为 nil。
    let displayName: String?
    /// 可执行文件路径(audit token 解出,可能为 nil)——环检测命中时随 loopDetected 上报,
    /// app 据此把来源进程双信号自动加入旁路排除(环自愈)。
    var executablePath: String? { lineage.first?.path }
    /// The process, then whatever started it.
    let lineage: [ProcessAncestry.Member]
    /// 来源进程 pid(audit token 解出,可能为 nil)——「来源即上游」环判定用它采样进程家族
    /// (pid/ppid/pgid)与本机上游监听进程比对(见 `evaluateSelfForwardLoop`)。
    let pid: pid_t?
    let rule: ProxyRuleDTO
    /// `rule == .proxied` 时命中规则指定走哪个上游 server 的 id;nil = 跟随全局活动 server / 路由模式。
    let proxyServerID: String?
    /// 走法的依据(哪条规则 / 默认),随连接事件上报。
    let insight: ConnectionInsightDTO
}

/// 一条 flow 的判定:怎么处理、写进诊断日志的原因、上报给 app 的依据(nil = 不必让用户看到)。
struct FlowVerdict {
    let decision: TCPFlowDecision
    let log: String
    let insight: ConnectionInsightDTO?

    init(_ decision: TCPFlowDecision, _ log: String, _ insight: ConnectionInsightDTO? = nil) {
        self.decision = decision
        self.log = log
        self.insight = insight
    }

    init(_ decision: TCPFlowDecision, _ log: String, _ source: DecisionSourceDTO) {
        self.init(decision, log, ConnectionInsightDTO(decision: source))
    }
}

/// 单条连接的上下文:身份 + 目标 + 决策 + 累计字节与耗时 + 结束只发一次的闸门。
/// 拨号任务、转发回调、2 秒节拍并发访问,可变部分全部用锁保护。
final class ConnectionContext: @unchecked Sendable {
    /// 走的哪台上游。拨号前按路由模式估计,拨号后换成**实际用的那台**。
    struct Upstream {
        var proxyKind: ProxyKindDTO?
        /// 内容部分(host:port 或 `A → B`,语言中立);模式前缀由 app 本地化。直连为 nil。
        var label: String?
        var mode: UpstreamKindDTO?
    }

    let id: String
    let processID: ProcessIdentifierDTO
    let host: String
    let port: UInt16
    let rule: ProxyRuleDTO
    /// 连接建立时间戳,进每条 ConnectionEventDTO(app 侧据此排序 + 显示时间列)。
    let openedAt: Date
    /// 逐连接抓包写入器(抓包开关关时为 nil)。
    let capture: PacketCaptureWriter?
    /// 人类可读的进程名(见 `FlowOrigin.displayName` 的注释)。
    let processDisplayName: String?
    /// See `ConnectionEventDTO.processPaths` and `launchers`.
    let lineage: [ProcessAncestry.Member]
    /// 弱引用:转发由自己挂起的读回调持有,这里只供 2 秒节拍收拾半关闭的连接。
    weak var relay: TCPRelay? {
        get { lock.withLock { storedRelay } }
        set { lock.withLock { storedRelay = newValue } }
    }

    private let lock = NSLock()
    private let startedAt = ProcessInfo.processInfo.systemUptime
    private weak var storedRelay: TCPRelay?
    private var storedUpstream: Upstream
    private var insight: ConnectionInsightDTO
    private var connectedAt: TimeInterval?
    private var announced = false
    private var up: Int64 = 0
    private var down: Int64 = 0
    private var closed = false

    init(
        id: String = UUID().uuidString, processID: ProcessIdentifierDTO, host: String, port: UInt16,
        rule: ProxyRuleDTO, upstream: Upstream, insight: ConnectionInsightDTO,
        capture: PacketCaptureWriter? = nil, processDisplayName: String? = nil, lineage: [ProcessAncestry.Member] = []
    ) {
        self.id = id
        self.processID = processID
        self.host = host
        self.port = port
        self.rule = rule
        storedUpstream = upstream
        self.insight = insight
        openedAt = Date()
        self.capture = capture
        self.processDisplayName = processDisplayName
        self.lineage = lineage
    }

    var upstream: Upstream {
        get { lock.withLock { storedUpstream } }
        set { lock.withLock { storedUpstream = newValue } }
    }

    /// 拨号(含握手)完成。
    func connected() {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            connectedAt = now
            insight.connectMillis = Int((now - startedAt) * 1000)
        }
    }

    /// 拨了一会儿还没结果:该让用户看见了。每条连接只返回一次 true。
    func shouldAnnounceDialing() -> Bool {
        lock.withLock {
            guard !closed, !announced, connectedAt == nil, ProcessInfo.processInfo.systemUptime - startedAt >= 1 else { return false }
            announced = true
            return true
        }
    }

    /// 发出一块。应用直接连 IP 时,从第一块里读域名。
    func sent(_ data: Data) {
        let isFirst = lock.withLock {
            defer { up += Int64(data.count) }
            return up == 0
        }
        guard isFirst, IPv4Address(host) != nil || host.contains(":"), let name = TLSServerName.parse(data) else { return }
        lock.withLock { insight.serverName = name }
    }

    func addUp(_ count: Int64) { lock.withLock { up += count } }

    /// 系统说这条连接绕到了某个代理上。
    func detoured(via proxy: String) { lock.withLock { insight.detour = proxy } }

    func received(_ data: Data) {
        let isFirst = received(Int64(data.count))
        guard isFirst, let status = HTTPStatusLine.parse(data) else { return }
        lock.withLock { insight.httpStatus = status }
    }

    @discardableResult
    func received(_ count: Int64) -> Bool {
        lock.withLock {
            defer { down += count }
            if down == 0, let connectedAt {
                insight.firstByteMillis = Int((ProcessInfo.processInfo.systemUptime - connectedAt) * 1000)
            }
            return down == 0
        }
    }

    func snapshotBytes() -> (up: Int64, down: Int64) { lock.withLock { (up, down) } }

    /// 是否已结束(周期字节回填据此跳过,不再重发 .opened)。
    var isClosed: Bool { lock.withLock { closed } }

    /// 第一次调用返回 true(该发结束事件),之后都返回 false。
    func finish(failure: ConnectionFailureDTO?, endedBy: ConnectionSideDTO?) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            closed = true
            insight.failure = failure
            insight.endedBy = endedBy
            return true
        }
    }

    func event(_ phase: ConnectionPhaseDTO) -> ConnectionEventDTO {
        lock.withLock {
            ConnectionEventDTO(
                id: id, processID: processID, targetHost: host, targetPort: port,
                rule: rule, proxyKind: storedUpstream.proxyKind, phase: phase, bytesUp: up, bytesDown: down,
                openedAt: openedAt, processDisplayName: processDisplayName,
                upstreamLabel: storedUpstream.label, upstreamKind: storedUpstream.mode,
                processPaths: lineage.paths, launchers: lineage.launchers, insight: insight
            )
        }
    }
}
