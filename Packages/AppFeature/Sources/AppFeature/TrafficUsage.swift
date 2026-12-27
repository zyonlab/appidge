import Foundation
import Core

/// 一段时间内的字节数。
public struct TrafficAmount: Sendable, Equatable, Codable {
    public var up: Int64
    public var down: Int64
    public var total: Int64 { up &+ down }

    public init(up: Int64 = 0, down: Int64 = 0) {
        self.up = up
        self.down = down
    }

    static func += (lhs: inout Self, rhs: Self) {
        lhs.up &+= rhs.up
        lhs.down &+= rhs.down
    }
}

/// 总量,以及其中走代理的部分。
public struct TrafficUsage: Sendable, Equatable, Codable {
    public var all = TrafficAmount()
    public var proxied = TrafficAmount()

    public init() {}

    static func += (lhs: inout Self, rhs: Self) {
        lhs.all += rhs.all
        lhs.proxied += rhs.proxied
    }
}

public enum UsagePeriod: String, CaseIterable, Sendable { case today, month, all }

/// 每个应用用了多少流量,跟着 ``TrafficJournal`` 存盘。
/// 来源是连接事件(只有它知道这条连接走不走代理),按连接去重,只加增量。
struct UsageLedger: Sendable, Codable {
    /// 不记名的总数放在这个键下。
    static let unnamed = ""
    private static let connectionCap = 5000
    private static let closedCap = 512

    /// 从什么时候开始记。更早就开着的连接只算之后新增的。
    let since: Date
    private var day = Date.distantPast
    private var month = Date.distantPast
    private var today: [String: TrafficUsage] = [:]
    private var thisMonth: [String: TrafficUsage] = [:]
    private var all: [String: TrafficUsage] = [:]
    /// 还开着的连接 → 已计入的字节。一起存盘,重启后接着算。
    private var counted: [String: TrafficAmount] = [:]
    /// 刚关闭的连接:消息可能乱序,晚到的旧更新要忽略。
    private var closed: Set<String> = []
    private var closedEarlier: Set<String> = []

    init(since: Date) { self.since = since }

    mutating func record(_ entry: ConnectionLogEntry, day newDay: Date, month newMonth: Date, isNamed: Bool = true) {
        // 没经 appidge 转发的没有字节数,编号里还带着目标地址,不进账本。
        guard entry.rule != .observe else { return }
        if newDay != day { (day, today) = (newDay, [:]) }
        if newMonth != month { (month, thisMonth) = (newMonth, [:]) }
        guard !closed.contains(entry.id), !closedEarlier.contains(entry.id) else { return }
        let bytes = TrafficAmount(up: entry.bytesUp, down: entry.bytesDown), known = counted[entry.id]
        if entry.isLive {
            guard known != nil || counted.count < Self.connectionCap else { return }
            counted[entry.id] = bytes
        } else {
            counted[entry.id] = nil
            closed.insert(entry.id)
            if closed.count >= Self.closedCap { (closedEarlier, closed) = (closed, []) }
        }
        guard let base = known ?? (entry.openedAt < since ? nil : TrafficAmount()) else { return }
        let added = TrafficAmount(up: max(0, bytes.up - base.up), down: max(0, bytes.down - base.down))
        guard added.total > 0 else { return }
        var usage = TrafficUsage()
        usage.all = added
        if entry.rule == .proxied { usage.proxied = added }
        let app = isNamed ? entry.processID.value : Self.unnamed
        today[app, default: TrafficUsage()] += usage
        thisMonth[app, default: TrafficUsage()] += usage
        all[app, default: TrafficUsage()] += usage
    }

    mutating func forgetNames() {
        func merged(_ apps: [String: TrafficUsage]) -> [String: TrafficUsage] {
            [Self.unnamed: apps.values.reduce(into: TrafficUsage()) { $0 += $1 }]
        }
        (today, thisMonth, all) = (merged(today), merged(thisMonth), merged(all))
    }

    /// 过了零点 / 月初但还没有新流量时,旧数不能当成今天 / 本月的。
    func apps(in period: UsagePeriod, day now: Date, month nowMonth: Date) -> [String: TrafficUsage] {
        switch period {
        case .today: day == now ? today : [:]
        case .month: month == nowMonth ? thisMonth : [:]
        case .all: all
        }
    }
}
