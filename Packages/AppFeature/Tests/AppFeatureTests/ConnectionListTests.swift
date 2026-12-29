import Foundation
import Testing
import Core
@testable import AppFeature

@Suite("ConnectionList — 过滤 / 排序 / 差分")
struct ConnectionListTests {
    private func entry(
        _ id: String, app: String = "com.a", host: String = "h.com", at: TimeInterval = 0,
        phase: ConnectionPhase = .opened, down: Int64 = 0
    ) -> ConnectionLogEntry {
        ConnectionLogEntry(
            id: id, processID: ProcessID(app), host: host, port: 443, rule: .direct, proxyKind: nil,
            phase: phase, bytesUp: 0, bytesDown: down, openedAt: Date(timeIntervalSince1970: at)
        )
    }

    @Test("默认按建立时间倒序,同一时刻按 id 稳定")
    func defaultOrder() {
        let rows = ConnectionListQuery().rows(from: [entry("a", at: 1), entry("c", at: 5), entry("b", at: 5)], catalog: [:])
        #expect(rows.map(\.id) == ["b", "c", "a"])
    }

    @Test("过滤命中显示名、标识、主机,大小写不敏感;只看活动剔除已关闭")
    func filtering() {
        let id = ProcessID("com.b")
        let catalog = [id: DirectoryEntry(id: id, displayName: "示例代理", executablePath: "/x")]
        let log = [entry("1", app: "com.a", host: "Alpha.com"), entry("2", app: "com.b"), entry("3", app: "com.b", phase: .closed)]
        #expect(ConnectionListQuery(filter: "alpha").rows(from: log, catalog: catalog).map(\.id) == ["1"])
        #expect(ConnectionListQuery(filter: "示例代理").rows(from: log, catalog: catalog).map(\.id) == ["2", "3"])
        #expect(ConnectionListQuery(filter: "COM.B", activeOnly: true).rows(from: log, catalog: catalog).map(\.id) == ["2"])
    }

    @Test("按列排序可升可降")
    func columnSort() {
        let log = [entry("1", host: "b", down: 5), entry("2", host: "a", down: 9)]
        #expect(ConnectionListQuery(sort: .received, ascending: false).rows(from: log, catalog: [:]).map(\.id) == ["2", "1"])
        #expect(ConnectionListQuery(sort: .host, ascending: true).rows(from: log, catalog: [:]).map(\.id) == ["2", "1"])
    }

    @Test("差分:顶部新增、尾部淘汰、原地更新")
    func diffInsertRemoveUpdate() {
        let old = [entry("c"), entry("b"), entry("a")]
        let new = [entry("d"), entry("c", down: 7), entry("b")]
        let diff = RowDiff(old: old, new: new)
        #expect(diff == .changes(removed: IndexSet(integer: 2), inserted: IndexSet(integer: 0), updated: IndexSet(integer: 1)))
    }

    @Test("完全相同 → 无变化;存活行换了相对顺序 → 要求整表重载")
    func diffEdgeCases() {
        let a = entry("a"), b = entry("b")
        #expect(RowDiff(old: [a, b], new: [a, b]) == .none)
        #expect(RowDiff(old: [a, b], new: [b, a]) == .reload)
    }

    /// 随机序列里,按差分施加删/插后必须恰好得到新列表(表格行号错位会直接崩)。
    @Test("随机差分可重放")
    func diffReplays() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let pool = (0..<12).map { entry(String($0)) }
            let old = pool.filter { _ in Bool.random(using: &generator) }
            let new = pool.filter { _ in Bool.random(using: &generator) }
            guard case .changes(let removed, let inserted, let updated) = RowDiff(old: old, new: new) else {
                #expect(old == new)
                continue
            }
            var ids = old.map(\.id)
            for index in removed.reversed() { ids.remove(at: index) }
            for index in inserted { ids.insert(new[index].id, at: index) }
            #expect(ids == new.map(\.id))
            #expect(updated.isEmpty)
        }
    }
}
