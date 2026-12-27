/// 一条连接实际经过的一站,供「流量过程」竖排显示。
public struct FlowStop: Sendable, Equatable {
    public enum Kind: Sendable, Hashable {
        case app, decision, target
        /// appidge 安排的代理。
        case proxy(String)
        /// 不该经过、却实际经过的代理。
        case detour(String)
    }

    public enum State: Sendable, Equatable {
        case passed, pending
        /// 断在这里。
        case broken
        /// 按规则拦在这里,不是故障。
        case stopped
        case unreached
        /// 到没到、对方有没有处理,从外面看不出来。
        case unknown
    }

    public let kind: Kind
    public let state: State

    public init(_ kind: Kind, _ state: State) {
        self.kind = kind
        self.state = state
    }
}

public extension ConnectionLogEntry {
    /// 应用 → 规则 → 出口 → 目标,每一站走没走通。
    var flowPath: [FlowStop] {
        let start = FlowStop(.app, .passed)
        switch rule {
        case .observe: return [start, .init(.decision, .passed), .init(.target, .passed)]
        case .block: return [start, .init(.decision, .stopped), .init(.target, .unreached)]
        case .direct, .proxied: break
        }
        let stops = [start, .init(.decision, .passed)]
        if let detour = insight?.detour {
            let answered = bytesDown > 0 && (insight?.httpStatus ?? 200) < 400
            return stops + [.init(.detour(detour), .broken), .init(.target, answered ? .passed : .unknown)]
        }
        if insight?.failure?.cause == .noProxy { return [start, .init(.decision, .broken), .init(.target, .unreached)] }
        guard rule == .proxied, let proxy = upstreamLabel ?? insight?.failure?.at else { return stops + [.init(.target, targetState)] }
        switch insight?.failure?.step {
        case .proxyConnect, .proxyHandshake:
            return stops + [.init(.proxy(proxy), .broken), .init(.target, .unreached)]
        default:
            return stops + [.init(.proxy(proxy), phase == .connecting ? .pending : .passed), .init(.target, targetState)]
        }
    }

    private var targetState: FlowStop.State {
        if phase == .failed || insight?.failure != nil { return .broken }
        if phase == .connecting { return .pending }
        return endedWithoutReply ? .unknown : .passed
    }

    /// 连得快、回得慢:慢在线路那头,不在连接这一步。
    var isSlowToReply: Bool {
        guard bytesDown > 0, let connect = insight?.connectMillis, let reply = insight?.firstByteMillis else { return false }
        return reply >= 1500 && reply >= connect * 3
    }
}
