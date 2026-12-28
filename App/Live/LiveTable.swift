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

/// 承载高频数据的表格:`NSTableView` + 单元复用 + 差分更新。流量变化不经过 SwiftUI,
/// 只有可见且内容真正变了的格子会重绘(取代 SwiftUI `Table`,原因见 ``TrafficFeed``)。
struct LiveTable<Row: Identifiable & Equatable>: NSViewRepresentable where Row.ID: Hashable {
    let store: Store
    let configuration: LiveTableConfiguration<Row>
    /// 外部选中态;nil = 表格自管。
    var selection: Set<Row.ID>?

    func makeNSView(context: Context) -> LiveTableView<Row> {
        LiveTableView(store: store, configuration: configuration)
    }

    /// 永远吃满给定空间。不实现它,SwiftUI 会在表格每次增删行后重新测量整条布局链。
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveTableView<Row>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 200))
    }

    func updateNSView(_ view: LiveTableView<Row>, context: Context) {
        let wasCovered = view.configuration.covered
        view.configuration = configuration
        view.refresh()
        if configuration.covered != wasCovered { view.updateCursors() }
        if let selection { view.select(selection) }
    }
}

@MainActor
final class LiveTableView<Row: Identifiable & Equatable>: LiveView, NSTableViewDataSource, NSTableViewDelegate
where Row.ID: Hashable {
    var configuration: LiveTableConfiguration<Row>
    private var rows: [Row] = []
    private let scroll = FloatingScrollView()
    private let table = CopyableTableView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    /// 程序改选中 / 差分期间,屏蔽选中回调(否则会把"数据变化"误报成"用户点选")。
    private var isApplying = false
    private lazy var fitter = ColumnFitter(table)

    init(store: Store, configuration: LiveTableConfiguration<Row>) {
        self.configuration = configuration
        super.init(store: store)
        buildTable()
    }

    private func buildTable() {
        for column in configuration.columns {
            let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.id))
            item.title = column.title
            item.width = column.width
            item.minWidth = column.minWidth
            item.maxWidth = column.maxWidth
            if let key = column.sortKey {
                item.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: configuration.initialSort?.ascending ?? true)
            }
            item.headerCell = SkyHeaderCell(textCell: column.title)
            table.addTableColumn(item)
        }
        table.style = .fullWidth
        table.rowHeight = configuration.rowHeight
        table.intercellSpacing = NSSize(width: 10, height: 0)
        table.allowsMultipleSelection = configuration.allowsMultipleSelection
        table.backgroundColor = .clear
        table.usesAutomaticRowHeights = false
        table.gridStyleMask = []
        table.headerView = configuration.showsHeader ? SkyHeaderView(frame: table.headerView?.frame ?? .zero) : nil
        if configuration.onMove != nil {
            table.registerForDraggedTypes([Self.rowType])
            table.draggingDestinationFeedbackStyle = .gap
        }
        if let sort = configuration.initialSort {
            table.sortDescriptors = [NSSortDescriptor(key: sort.key, ascending: sort.ascending)]
        }
        _ = fitter
        wireTable()
        buildScroll()
        empty.alignment = .center
        empty.textColor = Theme.muted
        empty.isHidden = true
        addSubview(empty)
    }

    private func wireTable() {
        table.dataSource = self
        table.delegate = self
        table.menuProvider = { [weak self] in self?.contextMenu() }
        table.copyProvider = { [weak self] in self?.selectedText() }
        table.clickHandler = { [weak self] row, column in self?.click(row: row, column: column) ?? false }
        table.openHandler = { [weak self] row in
            guard let self, rows.indices.contains(row) else { return }
            configuration.onOpen?(rows[row])
        }
        table.clickableRects = { [weak self] in self?.clickableRects() ?? [] }
        table.deleteHandler = { [weak self] in
            guard let self, let onDelete = configuration.onDelete else { return false }
            let targets = table.selectedRowIndexes.filter(rows.indices.contains).map { rows[$0] }
            if !targets.isEmpty { onDelete(targets) }
            return true
        }
    }

    private func buildScroll() {
        scroll.documentView = table
        scroll.rowsRiseInTurn = configuration.rowsRiseInTurn
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        // 覆盖式滚动条不占宽度:出现 / 消失都不会挤动列(系统设成「始终显示」时也保持)。
        scroll.scrollerStyle = .overlay
        NotificationCenter.default.addObserver(
            self, selector: #selector(keepOverlayScroller),
            name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil
        )
        addSubview(scroll)
    }

    private static var rowType: NSPasteboard.PasteboardType { .init("com.appidge.table-row") }

    /// 返回 true = 这一下被格子里的开关 / 按钮吃掉,不改变选中。
    private func click(row: Int, column position: Int) -> Bool {
        guard rows.indices.contains(row), table.tableColumns.indices.contains(position),
              let column = column(table.tableColumns[position]), let onClick = column.onClick else { return false }
        let content = column.content(rows[row], store)
        guard content.isPressable else { return false }
        (table.view(atColumn: position, row: row, makeIfNecessary: false) as? LiveCell)?.willPress()
        onClick(rows[row], store)
        return true
    }

    @objc private func keepOverlayScroller() { scroll.scrollerStyle = .overlay }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        fitter.fit(to: bounds.width)
        let width = min(bounds.width - 40, 420)
        let height = empty.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height
        empty.frame = NSRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
    }

    // MARK: 刷新

    override func refresh() {
        let sort = table.sortDescriptors.first
        let next = configuration.rows(store, sort?.key, sort?.ascending ?? true)
        let diff = RowDiff(old: rows, new: next)
        isApplying = true
        defer { isApplying = false }
        switch diff {
        case .none:
            break
        case .reload:
            let selected = selectedIDs
            rows = next
            table.reloadData()
            updateCursors()
            select(selected)
        case .changes(let removed, let inserted, let updated):
            apply(next, removed: removed, inserted: inserted)
            reconfigure(rows: updated, volatileOnly: false)
        }
        reconfigure(rows: IndexSet(integersIn: visibleRange), volatileOnly: true)
        updateEmptyState()
    }

    /// 增删行时视图留在原位、只换内容,不用 `insertRows/removeRows`:
    /// 后者每次都要挪动行视图,AppKit 会为此留下不释放的 KVO 记录,长时间开着窗口内存只涨不跌。
    private func apply(_ next: [Row], removed: IndexSet, inserted: IndexSet) {
        guard !removed.isEmpty || !inserted.isEmpty else {
            rows = next
            return
        }
        // 用户往下翻看时,顶部新增的行不该把正在看的内容推走:按净增高度补偿滚动位置。
        let top = visibleRange.lowerBound
        let atTop = scroll.contentView.bounds.minY <= table.rowHeight
        let shift = inserted.count(in: 0..<min(top, next.count)) - removed.count(in: 0..<min(top, rows.count))
        let selected = selectedIDs
        let countChanged = next.count != rows.count
        rows = next
        if countChanged {
            table.noteNumberOfRowsChanged()
            updateCursors()
        }
        select(selected)
        if !atTop, shift != 0 {
            var origin = scroll.contentView.bounds.origin
            origin.y = max(0, origin.y + CGFloat(shift) * table.rowHeight)
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        // 屏幕外预备好的行视图也要换,否则滚过去会看到旧内容。
        var available = IndexSet()
        table.enumerateAvailableRowViews { _, row in available.insert(row) }
        reconfigure(rows: available, volatileOnly: false)
    }

    private var visibleRange: Range<Int> {
        let range = table.rows(in: table.visibleRect)
        let lower = min(max(range.location, 0), rows.count)
        return lower..<min(max(range.location, 0) + range.length, rows.count).clamped(atLeast: lower)
    }

    /// 只给已经在屏幕上的格子换内容;没有视图的行等滚到时自然取新值。
    private func reconfigure(rows indexes: IndexSet, volatileOnly: Bool) {
        for (position, item) in table.tableColumns.enumerated() {
            guard let column = column(item), !volatileOnly || column.isVolatile else { continue }
            for index in indexes where index < rows.count {
                guard let cell = table.view(atColumn: position, row: index, makeIfNecessary: false) as? LiveCell else { continue }
                let content = column.content(rows[index], store)
                if column.onClick != nil, content.isPressable != cell.content.isPressable { updateCursors() }
                cell.show(content)
            }
        }
    }

    private func updateEmptyState() {
        guard empty.isHidden == rows.isEmpty else { return }
        empty.isHidden = !rows.isEmpty
        if rows.isEmpty {
            let text = NSMutableAttributedString(
                string: configuration.emptyTitle + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: Theme.muted]
            )
            text.append(NSAttributedString(
                string: configuration.emptyMessage,
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Theme.muted]
            ))
            empty.attributedStringValue = text
            empty.alignment = .center
            needsLayout = true
        }
    }

    // MARK: 选中 / 菜单 / 拷贝

    private var selectedIDs: Set<Row.ID> {
        Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
    }

    func select(_ ids: Set<Row.ID>) {
        guard ids != selectedIDs else { return }
        let wasApplying = isApplying
        isApplying = true
        table.selectRowIndexes(IndexSet(rows.indices.filter { ids.contains(rows[$0].id) }), byExtendingSelection: false)
        isApplying = wasApplying
    }

    /// 右键在选区内 → 作用于整个选区;在选区外 → 只作用于点中的那行(与系统表格一致)。
    private func contextMenu() -> NSMenu? {
        let clicked = table.clickedRow
        guard rows.indices.contains(clicked) else { return nil }
        let targets = table.selectedRowIndexes.contains(clicked) ? table.selectedRowIndexes : IndexSet(integer: clicked)
        let picked = targets.filter(rows.indices.contains).map { rows[$0] }, ids = Set(picked.map(\.id))
        let menu = configuration.menu?(picked)
        menu?.onRun { [weak self] in self?.acknowledge(ids) }
        return menu
    }

    private func selectedText() -> String? {
        let lines = table.selectedRowIndexes.filter(rows.indices.contains).map { index in
            configuration.columns.map { $0.content(rows[index], store).plainText }.joined(separator: "\t")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: NSTableView

    private func column(_ item: NSTableColumn) -> LiveColumn<Row>? {
        configuration.columns.first { $0.id == item.identifier.rawValue }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = column(tableColumn), rows.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? LiveCell ?? {
            let cell = LiveCell()
            cell.identifier = tableColumn.identifier
            return cell
        }()
        cell.show(column.content(rows[row], store))
        if column.onClick != nil {
            // 视图会原地换行内容,触发时再查它现在是哪一行。
            cell.onPress = { [weak self, weak cell] in
                guard let self, let cell else { return }
                _ = click(row: table.row(for: cell), column: table.column(for: cell))
            }
        }
        // 固定注册一次、悬停时才取文案:内容再怎么变都不用重建提示区域。
        if !cell.hasTooltipArea { cell.registerTooltip() }
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) { return reused as? NSTableRowView }
        let view = SkyRowView()
        view.identifier = id
        return view
    }

    // MARK: 拖动排序

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard configuration.onMove != nil else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.rowType)
        return item
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let from = info.draggingPasteboard.string(forType: Self.rowType).flatMap(Int.init) else { return false }
        let target = from < row ? row - 1 : row
        if target != from { configuration.onMove?(from, target) }
        return true
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { refresh() }

    func tableViewColumnDidResize(_ notification: Notification) { fitter.columnDidResize() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying else { return }
        configuration.onSelect?(selectedIDs)
    }
}

extension LiveTableView {
    /// 小手的区域变了(行数、能不能点、抽屉开合),让系统重新来要。
    func updateCursors() {
        guard let window else { return }
        window.invalidateCursorRects(for: table)
        if let header = table.headerView as? SkyHeaderView {
            header.covered = configuration.covered
            window.invalidateCursorRects(for: header)
        }
    }
}

private extension LiveTableView {
    /// 整行可点时给所有行,否则只给点了有用的格子;都不超出看得见的范围。
    func clickableRects() -> [NSRect] {
        var visible = table.visibleRect
        visible.size.width -= configuration.covered
        let shown = visibleRange
        guard let first = shown.first, let last = shown.last else { return [] }
        if configuration.opensOnSelect { return [table.rect(ofRow: first).union(table.rect(ofRow: last)).intersection(visible)] }
        return table.tableColumns.enumerated().flatMap { position, item -> [NSRect] in
            guard let column = column(item), column.onClick != nil else { return [] }
            return shown.filter { column.content(rows[$0], store).isPressable }
                .map { table.frameOfCell(atColumn: position, row: $0).intersection(visible) }
        }
    }

    /// 右键改完,改到的行里那枚胶囊弹一下:看得见改的是谁。
    func acknowledge(_ ids: Set<Row.ID>) {
        Motion.tap()
        for index in visibleRange where ids.contains(rows[index].id) {
            for column in table.tableColumns.indices {
                guard let cell = table.view(atColumn: column, row: index, makeIfNecessary: false) as? LiveCell else { continue }
                if cell.content.pill != nil || cell.content.toggle != nil { cell.bump() }
            }
        }
    }
}

private extension Int {
    func clamped(atLeast lower: Int) -> Int { Swift.max(self, lower) }
}
