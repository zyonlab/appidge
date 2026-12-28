import Foundation
import Core

/// 日记里的一件事:只记「变化」,不记每条连接(每条连接在活动表和原始日志里)。
public struct JournalEvent: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// 这个应用第一次联网。
        case firstSeen
        /// 到某个目标的连接被拦下(按天合并计数)。
        case blocked
        /// 当天往同一个目标累计发出超过 ``TrafficJournal/largeSendThreshold``。
        case largeSend
        /// An AI tool reached main domains it never used before (merged per tool and day; `count` = how many).
        case newTarget
        /// An AI tool contacted an analytics service (merged per tool, host and day).
        case telemetry
        /// The executable at a known path is now signed by someone else.
        case signerChanged
        /// The executable has no developer signature.
        case unidentified
        /// The proxy in use stopped answering. `host` is its address, empty when it runs but nothing gets out.
        case proxyDown
    }

    public let id: Int
    public let date: Date
    public let kind: Kind
    public let processID: ProcessID
    /// 目录里查不到这个应用时的兜底名字。
    public let fallbackName: String?
    public let host: String
    public let port: UInt16
    public internal(set) var count: Int
    public internal(set) var bytes: Int64
    /// The latest target; differs from the first one only for merged events.
    public internal(set) var latestHost: String?
    /// Today's upload compared with this app's usual day. Nil until a week of history exists.
    public internal(set) var timesUsual: Double?
    /// `signerChanged`: team before and after ("" = none).
    public internal(set) var signers: [String]?
    /// The app that started this process, if another one did.
    public internal(set) var launcher: String?

    public var target: String { latestHost ?? host }
}

/// 每天的流量日记:每半小时发出多少、每条规则命中几次、发生了哪些变化。
/// 只在事件到达时做几次字典读写,没有定时器;全部字段有界。
public struct TrafficJournal: Sendable {
    public static let eventCap = 100
    public static let largeSendThreshold: Int64 = 50 << 20
    /// 装上后的头一天只认识应用,不逐个报「第一次联网」。
    static let learningPeriod: TimeInterval = 86_400
    private static let trackingCap = 5000
    /// An AI tool's usual targets are learned this long before new ones are reported.
    static let aiLearningPeriod: TimeInterval = 7 * 86_400
    private static let domainCap = 1000
    static let uploadDays = 28, uploadDaysNeeded = 7
    public static let unusualFactor = 3.0
    private static let signerCap = 2000

    private struct Target: Hashable, Sendable {
        let app: ProcessID
        let host: String
    }

    /// 存盘内容。
    private struct Snapshot: Codable {
        var startedAt: Date
        var day: Date
        var sentByHalfHour: [Int64]
        var ruleHits: [String: Int]
        var knownApps: Set<String>
        var events: [JournalEvent]
        var nextID: Int
        /// 旧版日记没有。
        var usage: UsageLedger?
        // Added later, all missing from older files.
        var aiTools: [String: KnownTargets]?
        /// Bytes sent per active day, oldest first, at most ``uploadDays``.
        var uploads: [String: [Int64]]?
        /// By executable path.
        var signers: [String: AppSigner]?
    }

    private struct KnownTargets: Codable {
        let since: Date
        var domains: Set<String> = []
    }

    private var saved: Snapshot
    private let calendar: Calendar
    /// 还开着的连接 → 已计入的发出字节;用来「同一条连接只算一次」。
    private var openConnections: [String: Int64] = [:]
    private var sentToday: [Target: Int64] = [:]
    /// 当天已有的合并事件(拦截 / 大量发送)→ 事件 id。
    private var blockedEvents: [Target: Int] = [:]
    private var largeSendEvents: [Target: Int] = [:]
    private var telemetryEvents: [Target: Int] = [:]
    private var newTargetEvents: [ProcessID: Int] = [:]
    /// Events that just became worth a reminder, until ``takeReminders()``.
    private var reminders: [Int] = []

    /// 当天每半小时发出的字节,固定 48 格。
    public var sentByHalfHour: [Int64] { saved.sentByHalfHour }
    /// 最近发生的在前。
    public var events: [JournalEvent] { saved.events }

    public init(startedAt: Date = Date(), calendar: Calendar = .current) {
        self.calendar = calendar
        saved = Snapshot(startedAt: startedAt, day: .distantPast, sentByHalfHour: Array(repeating: 0, count: 48),
                         ruleHits: [:], knownApps: [], events: [], nextID: 0, usage: UsageLedger(since: startedAt))
    }

    public func hits(of rule: RuleID) -> Int { saved.ruleHits[rule.value] ?? 0 }

    /// 头一天什么时候结束;已经结束返回 nil。
    public func learningEnds(now: Date) -> Date? {
        let end = saved.startedAt.addingTimeInterval(Self.learningPeriod)
        return now < end ? end : nil
    }

    /// Events that became worth a reminder since the last call.
    public mutating func takeReminders() -> [JournalEvent] {
        guard !reminders.isEmpty else { return [] }
        defer { reminders = [] }
        return reminders.compactMap { id in saved.events.first { $0.id == id } }
    }

    // MARK: 总量

    /// 累计从哪天开始。
    public var usageSince: Date { saved.usage?.since ?? saved.startedAt }

    public func usage(of app: ProcessID, in period: UsagePeriod, now: Date = Date()) -> TrafficUsage {
        apps(in: period, now: now)[app.value] ?? TrafficUsage()
    }

    public func usageByApp(in period: UsagePeriod, now: Date = Date()) -> [ProcessID: TrafficUsage] {
        Dictionary(uniqueKeysWithValues: apps(in: period, now: now).compactMap {
            $0.key == UsageLedger.unnamed ? nil : (ProcessID($0.key), $0.value)
        })
    }

    public func totalUsage(in period: UsagePeriod, now: Date = Date()) -> TrafficUsage {
        apps(in: period, now: now).values.reduce(into: TrafficUsage()) { $0 += $1 }
    }

    private func apps(in period: UsagePeriod, now: Date) -> [String: TrafficUsage] {
        saved.usage?.apps(in: period, day: calendar.startOfDay(for: now), month: startOfMonth(now)) ?? [:]
    }

    private func startOfMonth(_ date: Date) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    // MARK: 记录

    /// 认识一个应用(启动时回灌的历史连接),不产生事件。
    public mutating func remember(_ app: ProcessID) { saved.knownApps.insert(app.value) }

    public mutating func recordSent(_ bytes: Int64, now: Date) {
        guard bytes > 0 else { return }
        startDayIfNeeded(now)
        let time = calendar.dateComponents([.hour, .minute], from: now)
        saved.sentByHalfHour[(time.hour ?? 0) * 2 + (time.minute ?? 0) / 30] &+= bytes
    }

    public mutating func record(_ entries: [ConnectionLogEntry], rules: [ProxyMatchRule], now: Date) {
        startDayIfNeeded(now)
        let month = startOfMonth(now)
        for entry in entries where !Self.isLoopback(entry.host) {
            saved.usage?.record(entry, day: saved.day, month: month)
            record(entry, rules: rules, now: now)
        }
    }

    /// 无痕:只累加总数,不记是哪个应用、连了哪里。
    public mutating func recordTotals(_ entries: [ConnectionLogEntry], now: Date) {
        startDayIfNeeded(now)
        let month = startOfMonth(now)
        for entry in entries where !Self.isLoopback(entry.host) {
            saved.usage?.record(entry, day: saved.day, month: month, isNamed: false)
        }
    }

    /// 清掉应用、目标和事件,只留总数;重新开始认识应用。
    public mutating func forgetDetails() {
        var fresh = TrafficJournal(calendar: calendar)
        fresh.saved.day = saved.day
        fresh.saved.sentByHalfHour = saved.sentByHalfHour
        fresh.saved.nextID = saved.nextID
        fresh.saved.usage = saved.usage
        fresh.saved.usage?.forgetNames()
        self = fresh
    }

    private mutating func record(_ entry: ConnectionLogEntry, rules: [ProxyMatchRule], now: Date) {
        let counted = openConnections[entry.id]
        if entry.isLive, openConnections.count < Self.trackingCap {
            openConnections[entry.id] = entry.bytesUp
        } else {
            openConnections[entry.id] = nil
        }
        let target = Target(app: entry.processID, host: entry.host)
        if counted == nil {
            if saved.knownApps.insert(entry.processID.value).inserted,
               learningEnds(now: now) == nil {
                append(.firstSeen, entry, now: now)
            }
            if let rule = Self.hitRule(entry, rules: rules) { saved.ruleHits[rule, default: 0] += 1 }
            // 因为代理不了 UDP 而拦的不是用户要的拦截,量又大,不记进日记。
            if entry.rule == .block, entry.insight?.decision != .udpPolicy {
                if let id = blockedEvents[target] {
                    update(id) { $0.count += 1 }
                } else {
                    blockedEvents[target] = append(.blocked, entry, now: now)
                }
            }
        }
        if counted == nil, entry.rule != .block, entry.rule != .observe, AITool.isKnown(entry.processID) { recordAITarget(entry, now: now) }
        recordSentTo(target, bytes: entry.bytesUp - (counted ?? 0), entry: entry, now: now)
    }

    private mutating func recordAITarget(_ entry: ConnectionLogEntry, now: Date) {
        if TelemetryHosts.contains(entry.displayHost) {
            let target = Target(app: entry.processID, host: entry.host)
            if let id = telemetryEvents[target] {
                update(id) { $0.count += 1 }
            } else {
                // One reminder per tool and day; further services only go to the log.
                let isFirst = !telemetryEvents.keys.contains { $0.app == entry.processID }
                telemetryEvents[target] = append(.telemetry, entry, now: now, reminds: isFirst)
            }
            return
        }
        var tool = saved.aiTools?[entry.processID.value] ?? KnownTargets(since: now)
        let isNew = tool.domains.count < Self.domainCap && tool.domains.insert(HostMask.mask(entry.displayHost)).inserted
        guard isNew else { return }
        saved.aiTools = (saved.aiTools ?? [:]).merging([entry.processID.value: tool]) { $1 }
        guard now.timeIntervalSince(tool.since) >= Self.aiLearningPeriod else { return }
        if let id = newTargetEvents[entry.processID] {
            update(id) { ($0.count, $0.latestHost) = ($0.count + 1, entry.host) }
        } else {
            newTargetEvents[entry.processID] = append(.newTarget, entry, now: now)
        }
    }

    /// Notes who signed the executable behind an app. Only a change at the same path is suspicious:
    /// two copies of a tool from different vendors often share an identifier.
    public mutating func noteSigner(_ signer: AppSigner, path: String, app: ProcessID, name: String?, now: Date) {
        startDayIfNeeded(now)
        let old = saved.signers?[path]
        guard old != signer, old != nil || (saved.signers?.count ?? 0) < Self.signerCap else { return }
        saved.signers = (saved.signers ?? [:]).merging([path: signer]) { $1 }
        if let old {
            let id = append(.signerChanged, app: app, name: name, now: now)
            update(id) { $0.signers = [old, signer].map { $0.team ?? ($0 == .apple ? "Apple" : "") } }
        } else if signer == .unidentified, learningEnds(now: now) == nil {
            append(.unidentified, app: app, name: name, now: now)
        }
    }

    public mutating func noteProxyDown(_ address: String, now: Date) {
        startDayIfNeeded(now)
        append(.proxyDown, app: ProcessID(""), name: nil, host: address, now: now)
    }

    /// 扩展说了依据就照它的;旧扩展没说,按当前规则表推。自动旁路的来源排在规则表之前,不算命中。
    private static func hitRule(_ entry: ConnectionLogEntry, rules: [ProxyMatchRule]) -> String? {
        if let insight = entry.insight, insight.decision != nil { return insight.ruleID }
        guard entry.rule != .observe else { return nil }
        return RuleInspection.firstMatch(
            app: entry.processID.value, launchers: entry.launchers ?? [], host: entry.host, port: entry.port, in: rules
        ).map { rules[$0].id.value }
    }

    private mutating func recordSentTo(_ target: Target, bytes: Int64, entry: ConnectionLogEntry, now: Date) {
        guard bytes > 0, sentToday[target] != nil || sentToday.count < Self.trackingCap else { return }
        let total = (sentToday[target] ?? 0) &+ bytes
        sentToday[target] = total
        guard total > Self.largeSendThreshold else { return }
        let times = timesUsual(entry.processID, now: now), existing = largeSendEvents[target]
        let id = existing ?? append(.largeSend, entry, now: now, reminds: false)
        largeSendEvents[target] = id
        let before = existing == nil ? nil : saved.events.first { $0.id == id }?.reminder
        update(id) { ($0.bytes, $0.timesUsual) = (total, times) }
        if before == nil, saved.events.first(where: { $0.id == id })?.reminder != nil { reminders.append(id) }
    }

    private func timesUsual(_ app: ProcessID, now: Date) -> Double? {
        guard let days = saved.uploads?[app.value], days.count >= Self.uploadDaysNeeded else { return nil }
        let usual = Double(days.reduce(0, &+)) / Double(days.count)
        return Double(usage(of: app, in: .today, now: now).all.up) / max(usual, 1)
    }

    /// Files yesterday's upload per app, before the ledger starts a new day.
    private mutating func archiveUploads() {
        guard saved.day != .distantPast, let usage = saved.usage else { return }
        var uploads = saved.uploads ?? [:]
        for (app, amount) in usage.apps(in: .today, day: saved.day, month: startOfMonth(saved.day)) where app != UsageLedger.unnamed && amount.all.up > 0 {
            uploads[app] = Array(((uploads[app] ?? []) + [amount.all.up]).suffix(Self.uploadDays))
        }
        saved.uploads = uploads
    }

    @discardableResult
    private mutating func append(_ kind: JournalEvent.Kind, _ entry: ConnectionLogEntry, now: Date, reminds: Bool = true) -> Int {
        let id = append(kind, app: entry.processID, name: entry.processDisplayName, host: entry.host, port: entry.port, now: now, reminds: reminds)
        update(id) { $0.launcher = entry.launchChain.app }
        return id
    }

    @discardableResult
    private mutating func append(
        _ kind: JournalEvent.Kind, app: ProcessID, name: String?, host: String = "", port: UInt16 = 0, now: Date, reminds: Bool = true
    ) -> Int {
        let id = saved.nextID
        saved.nextID += 1
        let event = JournalEvent(
            id: id, date: now, kind: kind, processID: app, fallbackName: name, host: host, port: port, count: 1, bytes: 0
        )
        saved.events.insert(event, at: 0)
        if saved.events.count > Self.eventCap { saved.events.removeLast() }
        if reminds, event.reminder != nil { reminders.append(id) }
        return id
    }

    private mutating func update(_ id: Int, _ change: (inout JournalEvent) -> Void) {
        guard let index = saved.events.firstIndex(where: { $0.id == id }) else { return }
        change(&saved.events[index])
    }

    private mutating func startDayIfNeeded(_ now: Date) {
        let day = calendar.startOfDay(for: now)
        guard day != saved.day else { return }
        archiveUploads()
        saved.day = day
        saved.sentByHalfHour = Array(repeating: 0, count: 48)
        saved.ruleHits = [:]
        sentToday = [:]
        blockedEvents = [:]
        largeSendEvents = [:]
        telemetryEvents = [:]
        newTargetEvents = [:]
    }

    private static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

}

// MARK: - 存盘

extension TrafficJournal {
    /// 与连接日志同目录。
    public static var defaultFileURL: URL {
        ConnectionLogFileStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("journal.json")
    }

    /// 读不到或读坏了返回 nil:这是缓存,丢了就重新积累。
    public static func load(from url: URL = defaultFileURL) -> TrafficJournal? {
        guard let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
              saved.sentByHalfHour.count == 48 else { return nil }
        var journal = TrafficJournal()
        journal.saved = saved
        if saved.usage == nil { journal.saved.usage = UsageLedger(since: Date()) }
        journal.resumeToday()
        return journal
    }

    /// 同一天内重启:接着已有的合并事件累加,不再另记一条。
    private mutating func resumeToday() {
        for event in saved.events where event.date >= saved.day {
            let target = Target(app: event.processID, host: event.host)
            switch event.kind {
            case .firstSeen, .signerChanged, .unidentified, .proxyDown: break
            case .telemetry: telemetryEvents[target] = event.id
            case .newTarget: newTargetEvents[event.processID] = event.id
            case .blocked: blockedEvents[target] = event.id
            case .largeSend:
                largeSendEvents[target] = event.id
                sentToday[target] = event.bytes
            }
        }
    }

    public func save(to url: URL = defaultFileURL) {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
