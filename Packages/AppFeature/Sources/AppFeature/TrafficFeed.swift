import Foundation

/// 流量数据通向界面的**唯一**通道:把每秒若干条的 state 变化压成「最多每几秒一次」的通知,
/// 没有订阅者(窗口关闭 / 最小化 / 被完全遮住)时连定时任务都不排——界面看不见就零开销。
///
/// 为什么不走 `@Observable`:SwiftUI 的失效粒度是整个 `body`,一条流量事件会让整张 `Table` 重算;
/// 真机上这是 30% CPU 的来源,而且每次重算都会遗留一批 AppKit KVO 对象,内存只涨不降。
/// 订阅方(AppKit 视图)收到通知后自己从 `store.state` 拉最新值、只改变化的格子。
@MainActor
public final class TrafficFeed {
    public struct Token: Hashable, Sendable { fileprivate let id: UInt64 }

    private let foregroundInterval: Duration
    private let backgroundInterval: Duration
    private var subscribers: [Token: @MainActor () -> Void] = [:]
    private var nextID: UInt64 = 0
    private var flushTask: Task<Void, Never>?

    /// 速率还没归零:流量停了就不再有消息,得自己再通知几次,让数字落回「—」。
    var isSettling: @MainActor () -> Bool = { false }

    /// 是否有一次待发通知(测试与诊断用)。
    var isFlushScheduled: Bool { flushTask != nil }

    init(foreground: Duration, background: Duration) {
        foregroundInterval = foreground
        backgroundInterval = background
    }

    /// app 是否在前台。窗口常年摊在一边、人在用别的应用时放慢刷新;切回来立即补上积压的变化。
    public var isForeground = true {
        didSet {
            guard isForeground, !oldValue, flushTask != nil else { return }
            flushTask?.cancel()
            flush()
        }
    }

    /// 订阅变化通知。订阅方应在界面可见时订阅、不可见时退订,并在订阅后自行拉一次当前值。
    public func subscribe(_ handler: @escaping @MainActor () -> Void) -> Token {
        nextID += 1
        let token = Token(id: nextID)
        subscribers[token] = handler
        if isSettling() { noteChange() }
        return token
    }

    public func unsubscribe(_ token: Token) {
        subscribers[token] = nil
        if subscribers.isEmpty {
            flushTask?.cancel()
            flushTask = nil
        }
    }

    /// state 有变化。首个变化起算一个窗口,窗口内的后续变化并入同一次通知。
    func noteChange() {
        guard flushTask == nil, !subscribers.isEmpty else { return }
        let interval = isForeground ? foregroundInterval : backgroundInterval
        flushTask = Task { [weak self] in
            // 留 20% 容差,让系统把唤醒与其它定时器合并。
            try? await Task.sleep(for: interval, tolerance: interval / 5)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        flushTask = nil
        // 先问再通知:最后一次看到的才是归零后的值。
        let isSettling = isSettling()
        for handler in Array(subscribers.values) { handler() }
        if isSettling { noteChange() }
    }
}
