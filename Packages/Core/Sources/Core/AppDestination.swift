import Foundation

/// 为什么没连成。原因相同的目标合成一条说。
public enum ConnectionProblem: Sendable, Hashable {
    case detour(String)
    case failure(ConnectionFailure.Step, ConnectionFailure.Cause, at: String?)
    case noReply
    case unspecified
}

public extension ConnectionLogEntry {
    /// 按规则拦截、已经收到数据后才断开的都不算问题。
    var problem: ConnectionProblem? {
        guard rule == .direct || rule == .proxied else { return nil }
        if let failure = insight?.failure {
            return failure.step == .transfer && bytesDown > 0 ? nil : .failure(failure.step, failure.cause, at: failure.at)
        }
        if let detour = insight?.detour { return .detour(detour) }
        if endedWithoutReply { return .noReply }
        return phase == .failed ? .unspecified : nil
    }
}

/// 一个应用连过的一个目标,汇总它的所有连接;好坏只看最近一次——后来连上了就不算问题。
public struct AppDestination: Sendable, Equatable, Identifiable {
    public struct Target: Sendable, Hashable {
        public let host: String
        public let port: UInt16
    }

    public private(set) var latest: ConnectionLogEntry
    public private(set) var count = 1
    public private(set) var bytesUp: Int64
    public private(set) var bytesDown: Int64
    public var id: Target { .init(host: latest.displayHost, port: latest.port) }

    init(_ entry: ConnectionLogEntry) {
        latest = entry
        bytesUp = entry.bytesUp
        bytesDown = entry.bytesDown
    }

    private mutating func merge(_ entry: ConnectionLogEntry) {
        count += 1
        bytesUp &+= entry.bytesUp
        bytesDown &+= entry.bytesDown
        if entry.openedAt >= latest.openedAt { latest = entry }
    }

    /// `since` 之后这个应用连过的目标:有问题的在前,其余按最近排。
    public static func list(for app: ProcessID, in log: [ConnectionLogEntry], since: Date) -> [AppDestination] {
        var found: [Target: AppDestination] = [:]
        for entry in log where entry.processID == app && entry.openedAt >= since {
            let id = Target(host: entry.displayHost, port: entry.port)
            if found[id]?.merge(entry) == nil { found[id] = AppDestination(entry) }
        }
        return found.values.sorted {
            let lhs = $0.latest, rhs = $1.latest
            if (lhs.problem == nil) != (rhs.problem == nil) { return lhs.problem != nil }
            return lhs.openedAt == rhs.openedAt ? lhs.id < rhs.id : lhs.openedAt > rhs.openedAt
        }
    }

    /// 每个应用有几个目标没连成。一次扫完整张日志,供应用表用。
    public static func problemCounts(in log: [ConnectionLogEntry], since: Date) -> [ProcessID: Int] {
        latestPerTarget(log, since).reduce(into: [:]) { if $1.problem != nil { $0[$1.processID, default: 0] += 1 } }
    }

    /// 被 UDP 设置拦下的目标数。443 端口多半是网页的 QUIC,应用会自动改用 TCP,所以单独数。
    public struct UDPBlocked: Sendable, Equatable {
        public var total = 0
        public var onPort443 = 0
        public init() {}
    }

    /// 每个应用有几个目标被 UDP 设置拦下。只和 UDP 比:同一目标后来用 TCP 连上了,UDP 仍然是被拦的。
    public static func udpBlockedCounts(in log: [ConnectionLogEntry], since: Date) -> [ProcessID: UDPBlocked] {
        let udp = log.filter { $0.insight?.isUDP == true }
        return latestPerTarget(udp, since).reduce(into: [:]) { counts, entry in
            guard entry.rule == .block, entry.insight?.decision == .udpPolicy else { return }
            counts[entry.processID, default: UDPBlocked()].total += 1
            if entry.port == 443 { counts[entry.processID, default: UDPBlocked()].onPort443 += 1 }
        }
    }

    /// 每个应用的每个目标只留最近一次。
    private static func latestPerTarget(_ log: [ConnectionLogEntry], _ since: Date) -> [ConnectionLogEntry] {
        struct Key: Hashable { let app: ProcessID, target: Target }
        var latest: [Key: ConnectionLogEntry] = [:]
        for entry in log where entry.openedAt >= since {
            let key = Key(app: entry.processID, target: .init(host: entry.displayHost, port: entry.port))
            if let known = latest[key], known.openedAt > entry.openedAt { continue }
            latest[key] = entry
        }
        return Array(latest.values)
    }

    /// 没连成的目标按原因归组,多的在前。
    public static func problemGroups(_ destinations: [AppDestination]) -> [[AppDestination]] {
        var order: [ConnectionProblem] = [], groups: [ConnectionProblem: [AppDestination]] = [:]
        for destination in destinations {
            guard let problem = destination.latest.problem else { continue }
            if groups[problem] == nil { order.append(problem) }
            groups[problem, default: []].append(destination)
        }
        return order.compactMap { groups[$0] }.enumerated()
            .sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }.map(\.element)
    }
}
