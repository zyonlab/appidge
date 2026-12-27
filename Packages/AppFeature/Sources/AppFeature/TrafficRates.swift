import Foundation
import Core

/// 字节 / 秒,分发出与收到。
public struct TrafficRate: Sendable, Equatable {
    public var up: Double = 0
    public var down: Double = 0
    public var total: Double { up + down }

    public init(up: Double = 0, down: Double = 0) {
        self.up = up
        self.down = down
    }
}

/// 界面上的「速率」:最近 2 秒的真实平均,读的时候才算。
///
/// 界面约 2 秒刷新一次,而扩展每 0.5 秒报一批。直接显示最后一批等于抽样:四分之三的流量看不到,
/// 断断续续的应用会在 0 和大数之间乱闪;流量全停时扩展不再发消息,数字还会停在最后一次。
struct TrafficRates: Sendable {
    /// 平均窗口,与界面刷新、扩展回填连接字节的节奏一致。
    static let window: TimeInterval = 2
    /// 扩展两批之间的正常间隔(0.5 秒)加余量。超过它还没消息,才算真的停了。
    private static let reportGap: TimeInterval = 0.7
    /// 连接字节每 2 秒回填一次;超过这么久没有更新就是没在传。
    private static let connectionLifetime: TimeInterval = 3
    private static let connectionCap = 1024

    private struct Batch {
        let start: TimeInterval
        let end: TimeInterval
        let deltas: [ProcessID: FlowStatsDelta]
    }
    private struct Connection {
        var up: Int64
        var down: Int64
        var time: TimeInterval
        var rate = TrafficRate()
    }

    private var batches: [Batch] = []
    private var connections: [String: Connection] = [:]

    // MARK: 记录

    mutating func record(_ deltas: [ProcessID: FlowStatsDelta], interval: TimeInterval, now: TimeInterval) {
        batches.removeAll { $0.end < now - Self.window - Self.reportGap }
        guard !deltas.isEmpty else { return }
        batches.append(Batch(start: max(now - max(0, interval), batches.last?.end ?? -.infinity), end: now, deltas: deltas))
    }

    mutating func record(_ entries: [ConnectionLogEntry], now: TimeInterval) {
        for entry in entries {
            guard entry.isLive else {
                connections[entry.id] = nil
                continue
            }
            guard var known = connections[entry.id] else {
                connections[entry.id] = Connection(up: entry.bytesUp, down: entry.bytesDown, time: now)
                continue
            }
            let elapsed = now - known.time
            // 连着来的两条(接通、开始传输)隔得太近,等下一次再算。
            guard elapsed >= 0.2 else { continue }
            // 扩展只回填有变化的连接,所以安静很久之后的这些字节都是最近一个周期里传的。
            // 机器忙时上一条会晚到,间隔看着变短,所以至少按一个周期算,不然会虚高。
            let span = elapsed <= Self.connectionLifetime ? max(elapsed, Self.window) : Self.window
            known.rate = TrafficRate(
                up: Double(max(0, entry.bytesUp - known.up)) / span, down: Double(max(0, entry.bytesDown - known.down)) / span
            )
            (known.up, known.down, known.time) = (entry.bytesUp, entry.bytesDown, now)
            connections[entry.id] = known
        }
        guard connections.count > Self.connectionCap else { return }
        // 关闭消息丢了的连接不能一直留着。
        for stale in connections.sorted(by: { $0.value.time < $1.value.time }).prefix(connections.count - Self.connectionCap / 2) {
            connections[stale.key] = nil
        }
    }

    // MARK: 读取

    func rate(of process: ProcessID, now: TimeInterval) -> TrafficRate {
        average(now: now) { batch in batch.deltas[process].map { (Double($0.bytesUpDelta), Double($0.bytesDownDelta)) } ?? (0, 0) }
    }

    func total(now: TimeInterval) -> TrafficRate {
        average(now: now) { batch in
            batch.deltas.values.reduce(into: (0, 0)) { sum, delta in
                sum.0 += Double(delta.bytesUpDelta)
                sum.1 += Double(delta.bytesDownDelta)
            }
        }
    }

    func rate(ofConnection id: String, now: TimeInterval) -> TrafficRate {
        guard let known = connections[id], now - known.time <= Self.connectionLifetime else { return TrafficRate() }
        return known.rate
    }

    /// 还有数字没归零,界面需要继续刷新。
    func isActive(now: TimeInterval) -> Bool {
        total(now: now).total > 0 || connections.values.contains { now - $0.time <= Self.connectionLifetime && $0.rate.total > 0 }
    }

    /// 窗口的右端贴着最后一批;超过 ``reportGap`` 没有新消息才往前走,于是两批之间不会忽高忽低。
    /// 每批的字节按它自己的时间段均匀摊开,只取落在窗口里的部分。
    private func average(now: TimeInterval, _ bytes: (Batch) -> (up: Double, down: Double)) -> TrafficRate {
        guard let last = batches.last else { return TrafficRate() }
        let end = max(last.end, now - Self.reportGap), start = end - Self.window
        var sum = TrafficRate()
        for batch in batches where batch.end > start {
            let length = batch.end - batch.start
            let share = length > 0 ? (batch.end - max(batch.start, start)) / length : 1
            let part = bytes(batch)
            sum.up += part.up * share
            sum.down += part.down * share
        }
        return TrafficRate(up: sum.up / Self.window, down: sum.down / Self.window)
    }
}

extension Store {
    /// 各读数都是「现在」的值;界面在 ``traffic`` 通知里读。
    public func rate(of process: ProcessID) -> TrafficRate { rates.rate(of: process, now: clock()) }
    public func rate(ofConnection id: String) -> TrafficRate { rates.rate(ofConnection: id, now: clock()) }
    public var totalRate: TrafficRate { rates.total(now: clock()) }
}
