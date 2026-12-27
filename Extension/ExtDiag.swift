import Foundation

/// 扩展侧**诊断日志**。排查"会话 connected 但流量不进 provider"/"配置没生效还是没拦截到"时,
/// os_log 在 appidge 身上被系统当作 `<private>` 隐藏、系统拉起的扩展进程 stderr 又抓不到——
/// 唯一能被开发者从终端读到的诊断通道。
///
/// **v2:改用 App Group `UserDefaults`(同 `AppGroupAppSideTransport` 那套已验证能跨
/// app↔扩展工作的机制),不再用 `containerURL` 写文件**——旧版一直写不出东西
/// (`containerURL(forSecurityApplicationGroupIdentifier:)` 在这台机器的沙盒扩展里返回 nil 或
/// 写入静默失败,`ext-diag.log` 从未真正出现过)。
///
/// **v3:内存缓冲 + 节流落盘**。每条 flow 都要记一笔,`log()` 只进内存(纳秒级),定时合并落盘。
///
/// **v4:整份日志常驻内存,最多每 10 秒落盘一次**。v3 有流量时每秒都把 2000 行读出来再写回去。
/// 停止接管和退出前立即落盘;进程崩溃最多丢最后 10 秒。
///
/// **v5:不记目的地**。域名、IP 一律不写进来:这份日志在磁盘上,用户清不掉。要看目的地去看活动页。
///
/// 滚动缓冲(超过 `maxLines` 丢最旧),避免无限增长。终端读取(最多晚 10 秒):
/// `defaults read group.com.appidge ExtDiag.v5`
enum ExtDiag {
    private static let lock = NSLock()
    private static let appGroup = "group.com.appidge"
    /// 旧键里的日志带着用户访问过的域名和 IP,启动后第一次落盘时删掉。
    private static let legacyKey = "ExtDiag.log"
    private static let key = "ExtDiag.v5"
    private static let maxLines = 2000
    private static let persistInterval: TimeInterval = 10

    // 全部经 `lock` 访问,`nonisolated(unsafe)` 显式承担这份线程安全
    // ——同 `ProxyExtensionProvider.configLock` 一贯的"锁 + 手动担保"写法。
    nonisolated(unsafe) private static var lines: [String] = []
    nonisolated(unsafe) private static var restored = false
    nonisolated(unsafe) private static var persistScheduled = false
    private static let pausedKey = "ExtDiag.paused"
    /// 无痕:什么都不记。存进设置里,扩展比 app 先启动时也算数。
    nonisolated(unsafe) private static var paused = UserDefaults(suiteName: appGroup)?.bool(forKey: pausedKey) ?? false
    static var isPaused: Bool { lock.withLock { paused } }
    private static let queue = DispatchQueue(label: "com.appidge.extdiag.flush", qos: .utility)

    static func log(_ message: String) {
        let line = "\(String(format: "%.3f", Date().timeIntervalSince1970)) \(message)"
        let shouldSchedule: Bool = lock.withLock {
            guard !paused else { return false }
            lines.append(line)
            // 攒一小段再裁,免得满了以后每行都搬一遍数组。
            if lines.count > maxLines + 200 { lines.removeFirst(lines.count - maxLines) }
            defer { persistScheduled = true }
            return !persistScheduled
        }
        if shouldSchedule { queue.asyncAfter(deadline: .now() + persistInterval) { write() } }
    }

    static func setPaused(_ isPaused: Bool) {
        guard isPaused != self.isPaused else { return }
        // 之前的日志先存好,之后的一行不留。
        if isPaused { persist() }
        lock.withLock { paused = isPaused }
        UserDefaults(suiteName: appGroup)?.set(isPaused, forKey: pausedKey)
    }

    static func clear() {
        queue.sync {
            lock.withLock { (lines, restored) = ([], true) }
            UserDefaults(suiteName: appGroup)?.removeObject(forKey: key)
        }
    }

    /// 立即落盘(停止接管、退出前)。
    static func persist() { queue.sync { write() } }

    /// 只在 `queue` 上执行。
    private static func write() {
        guard let defaults = UserDefaults(suiteName: appGroup) else { return }
        defaults.removeObject(forKey: legacyKey)
        // 上一个进程留下的日志只读一次,接在前面。
        let previous = lock.withLock { restored } ? [] : defaults.stringArray(forKey: key) ?? []
        let snapshot: [String] = lock.withLock {
            persistScheduled = false
            restored = true
            lines = Array((previous + lines).suffix(maxLines))
            return lines
        }
        defaults.set(snapshot, forKey: key)
    }
}
