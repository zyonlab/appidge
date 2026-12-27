import Foundation
import IPCContract

/// 按应用累加字节,隔一小段时间交出一批。热路径上只有一次加锁,不必每块数据都进 actor。
public final class TrafficMeter: @unchecked Sendable {
    private let interval: TimeInterval
    private let lock = NSLock()
    private var pending: [ProcessIdentifierDTO: (up: Int64, down: Int64)] = [:]
    private var lastDrain: TimeInterval = 0

    public init(interval: TimeInterval = 0.25) { self.interval = interval }

    /// 记一块;到点时返回积累的整批,由调用方上报。
    public func add(_ process: ProcessIdentifierDTO, up: Int64, down: Int64, now: TimeInterval) -> [FlowStatsEntryDTO]? {
        lock.withLock {
            let sum = pending[process] ?? (0, 0)
            pending[process] = (sum.up + up, sum.down + down)
            return now - lastDrain >= interval ? takeLocked(now) : nil
        }
    }

    /// 低频节拍调用:带走停止传输后剩下的尾巴。
    public func drain(now: TimeInterval) -> [FlowStatsEntryDTO]? {
        lock.withLock { pending.isEmpty ? nil : takeLocked(now) }
    }

    private func takeLocked(_ now: TimeInterval) -> [FlowStatsEntryDTO] {
        defer { pending.removeAll(keepingCapacity: true) }
        lastDrain = now
        return pending.map { FlowStatsEntryDTO(processID: $0.key, bytesUpDelta: $0.value.up, bytesDownDelta: $0.value.down) }
    }
}

/// app 暂时不在时留住连接的结束事件(最终字节与失败原因都在里面),有上限。
public struct EventBacklog: Sendable {
    private let capacity: Int
    private var messages: [ExtensionToAppMessage] = []

    public init(capacity: Int) { self.capacity = capacity }

    public mutating func store(_ message: ExtensionToAppMessage) {
        guard case .connectionEvent(let event) = message, event.phase == .closed || event.phase == .failed else { return }
        if messages.count >= capacity { messages.removeFirst() }
        messages.append(message)
    }

    public mutating func takeAll() -> [ExtensionToAppMessage] {
        defer { messages = [] }
        return messages
    }
}
