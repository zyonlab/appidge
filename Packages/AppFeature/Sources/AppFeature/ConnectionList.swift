import Foundation
import Core

/// 连接列表的查询(过滤 + 排序),纯函数,界面只负责把结果画出来。
public struct ConnectionListQuery: Sendable, Equatable {
    public enum Column: String, Sendable, CaseIterable {
        case app, host, openedAt, sent, received
    }

    public var filter: String
    public var activeOnly: Bool
    public var sort: Column
    public var ascending: Bool

    public init(filter: String = "", activeOnly: Bool = false, sort: Column = .openedAt, ascending: Bool = false) {
        self.filter = filter
        self.activeOnly = activeOnly
        self.sort = sort
        self.ascending = ascending
    }

    /// 过滤范围 = 「应用」列实际展示的内容(显示名 + 标识)与目标主机,大小写不敏感子串。
    public func rows(from log: [ConnectionLogEntry], catalog: [ProcessID: DirectoryEntry]) -> [ConnectionLogEntry] {
        let key = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let kept = log.filter { entry in
            if activeOnly, !entry.isLive { return false }
            guard !key.isEmpty else { return true }
            return entry.processID.value.lowercased().contains(key)
                || entry.host.lowercased().contains(key)
                || entry.insight?.serverName?.lowercased().contains(key) == true
                || entry.appName(in: catalog).lowercased().contains(key)
                || entry.launchChain.steps.contains { $0.lowercased().contains(key) }
        }
        switch sort {
        case .app: return sorted(kept) { $0.processID.value }
        case .host: return sorted(kept) { $0.displayHost }
        case .openedAt: return sorted(kept) { $0.openedAt }
        case .sent: return sorted(kept) { $0.bytesUp }
        case .received: return sorted(kept) { $0.bytesDown }
        }
    }

    /// 只排「键 + 下标」,最后一次性取行:一条记录有七八个引用计数字段,排序时来回搬整条的成本
    /// 是比较本身的十几倍。键相等时按 id 升序打破平局——次序必须完全确定,否则同值行会来回跳。
    private func sorted<Key: Comparable>(
        _ entries: [ConnectionLogEntry], by key: (ConnectionLogEntry) -> Key
    ) -> [ConnectionLogEntry] {
        let keys = entries.map(key)
        let order = entries.indices.sorted { lhs, rhs in
            if keys[lhs] == keys[rhs] { return entries[lhs].id < entries[rhs].id }
            return ascending ? keys[lhs] < keys[rhs] : keys[lhs] > keys[rhs]
        }
        return order.map { entries[$0] }
    }
}

extension ConnectionLogEntry {
    /// 展示名优先级:目录扫描到的真实 app 名 > 扩展解出的可读进程名 > 原始标识。
    public func appName(in catalog: [ProcessID: DirectoryEntry]) -> String {
        catalog[processID]?.displayName ?? processDisplayName ?? processID.value
    }
}

/// 两次列表之间的最小改动,供表格只动变化的行。`removed` 是旧列表下标,`inserted`/`updated` 是新列表下标
/// (与 `NSTableView` 先删后插的约定一致)。
public enum RowDiff: Equatable, Sendable {
    case none
    /// 存活行的相对次序变了(换列排序、按流量排序时有行超车):逐行移动不划算,整表重载可见行即可。
    case reload
    case changes(removed: IndexSet, inserted: IndexSet, updated: IndexSet)

    public init<Row: Identifiable & Equatable>(old: [Row], new: [Row]) {
        guard old != new else { self = .none; return }
        var newIndex: [Row.ID: Int] = Dictionary(minimumCapacity: new.count)
        for (index, row) in new.enumerated() { newIndex[row.id] = index }

        var removed = IndexSet(), updated = IndexSet()
        var inserted = IndexSet(integersIn: 0..<new.count)
        var lastSurvivor = -1
        for (index, row) in old.enumerated() {
            guard let target = newIndex[row.id] else { removed.insert(index); continue }
            guard target > lastSurvivor else { self = .reload; return }
            lastSurvivor = target
            inserted.remove(target)
            if new[target] != row { updated.insert(target) }
        }
        self = .changes(removed: removed, inserted: inserted, updated: updated)
    }
}
