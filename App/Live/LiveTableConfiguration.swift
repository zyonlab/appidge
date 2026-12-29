import SwiftUI
import AppKit
import AppFeature

/// 高频数据表的一列。
struct LiveColumn<Row> {
    let id: String
    let title: String
    var width: CGFloat
    var minWidth: CGFloat
    /// 内容宽度固定的列(时间、开关、序号)设上限,窗口变宽时多出来的空间留给别的列。
    var maxWidth = CGFloat.greatestFiniteMagnitude
    /// 点列头排序用的键;nil = 不可排序。
    var sortKey: String?
    /// 内容不只取决于这一行本身(进程速率、存活时长)→ 每次刷新都要对可见行重算。
    var isVolatile = false
    let content: @MainActor (Row, Store) -> LiveCellContent
    /// 点这一格做什么(开关、行内按钮);nil = 只是选中行。内容为空的格子不响应。
    var onClick: (@MainActor (Row, Store) -> Void)?
}

/// 一张表的全部配置。闭包都在主线程、只在需要时调用。
struct LiveTableConfiguration<Row: Identifiable & Equatable> where Row.ID: Hashable {
    let columns: [LiveColumn<Row>]
    /// 按(排序列, 升序)取当前应显示的行。
    let rows: @MainActor (Store, _ sortKey: String?, _ ascending: Bool) -> [Row]
    var initialSort: (key: String, ascending: Bool)?
    var allowsMultipleSelection = true
    var showsHeader = true
    var emptyTitle = ""
    var emptyMessage = ""
    var menu: (@MainActor ([Row]) -> NSMenu?)?
    var onSelect: (@MainActor (Set<Row.ID>) -> Void)?
    /// 点一行就打开详情 → 整行显示小手。
    var opensOnSelect = false
    /// 右侧被抽屉盖住多宽:那里露不出表格,不显示小手。
    var covered: CGFloat = 0
    /// 双击或按回车。
    var onOpen: (@MainActor (Row) -> Void)?
    /// 按删除键。
    var onDelete: (@MainActor ([Row]) -> Void)?
    /// 拖动排序:把第 from 行移到第 to 行(移走后的下标)。nil = 不可拖。
    var onMove: (@MainActor (_ from: Int, _ to: Int) -> Void)?
    var rowHeight: CGFloat = 31
    /// When the table appears, its rows float in one after another instead of all together.
    var rowsRiseInTurn = false
}
