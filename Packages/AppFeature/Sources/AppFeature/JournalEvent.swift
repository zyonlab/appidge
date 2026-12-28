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
        /// Something appidge itself or its settings did; see ``Note``.
        case note
    }

    public enum Note: String, Sendable, Codable {
        case takeoverOn, takeoverOff, takeoverBroken
        /// `host` is the proxy.
        case proxyBack, proxyChanged
        /// A single rule: `host` is its app pattern, `latestHost` its target pattern. Several: `count`.
        case rulesAdded, rulesRemoved, rulesChanged
    }

    public let id: Int
    public let date: Date
    public let kind: Kind
    public let processID: ProcessID
    /// 目录里查不到这个应用时的兜底名字。
    public let fallbackName: String?
    public internal(set) var host: String
    public internal(set) var port: UInt16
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
    /// `note` only.
    public internal(set) var note: Note?

    public var target: String { latestHost ?? host }
}
