import SwiftUI
import AppKit
import AppFeature

/// 高频数据表的一列。
struct LiveColumn<Row> {
    let id: String
    let title: String
    var width: CGFloat
    var minWidth: CGFloat
    /// 点列头排序用的键;nil = 不可排序。
    var sortKey: String?
    /// 内容不只取决于这一行本身(进程速率、存活时长)→ 每次刷新都要对可见行重算。
    var isVolatile = false
    let content: @MainActor (Row, Store) -> LiveCellContent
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
        view.configuration = configuration
        view.refresh()
        if let selection { view.select(selection) }
    }
}

@MainActor
final class LiveTableView<Row: Identifiable & Equatable>: LiveView, NSTableViewDataSource, NSTableViewDelegate
where Row.ID: Hashable {
    var configuration: LiveTableConfiguration<Row>
    private var rows: [Row] = []
    private let scroll = NSScrollView()
    private let table = CopyableTableView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    /// 程序改选中 / 差分期间,屏蔽选中回调(否则会把"数据变化"误报成"用户点选")。
    private var isApplying = false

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
            if let key = column.sortKey {
                item.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: configuration.initialSort?.ascending ?? true)
            }
            table.addTableColumn(item)
        }
        table.style = .fullWidth
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsMultipleSelection = configuration.allowsMultipleSelection
        table.backgroundColor = .clear
        table.usesAutomaticRowHeights = false
        if !configuration.showsHeader { table.headerView = nil }
        if let sort = configuration.initialSort {
            table.sortDescriptors = [NSSortDescriptor(key: sort.key, ascending: sort.ascending)]
        }
        table.dataSource = self
        table.delegate = self
        table.menuProvider = { [weak self] in self?.contextMenu() }
        table.copyProvider = { [weak self] in self?.selectedText() }

        scroll.documentView = table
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

        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.isHidden = true
        addSubview(empty)
    }

    @objc private func keepOverlayScroller() { scroll.scrollerStyle = .overlay }

    override func layout() {
        super.layout()
        scroll.frame = bounds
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
            select(selected)
        case .changes(let removed, let inserted, let updated):
            apply(next, removed: removed, inserted: inserted)
            reconfigure(rows: updated, volatileOnly: false)
        }
        reconfigure(rows: IndexSet(integersIn: visibleRange), volatileOnly: true)
        updateEmptyState()
    }

    private func apply(_ next: [Row], removed: IndexSet, inserted: IndexSet) {
        // 用户往下翻看时,顶部新增的行不该把正在看的内容推走:按净增高度补偿滚动位置。
        let top = visibleRange.lowerBound
        let atTop = scroll.contentView.bounds.minY <= table.rowHeight
        let shift = inserted.count(in: 0..<min(top, next.count)) - removed.count(in: 0..<min(top, rows.count))
        rows = next
        guard !removed.isEmpty || !inserted.isEmpty else { return }
        table.beginUpdates()
        table.removeRows(at: removed)
        table.insertRows(at: inserted)
        table.endUpdates()
        if !atTop, shift != 0 {
            var origin = scroll.contentView.bounds.origin
            origin.y = max(0, origin.y + CGFloat(shift) * table.rowHeight)
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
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
                cell.show(column.content(rows[index], store))
            }
        }
    }

    private func updateEmptyState() {
        guard empty.isHidden == rows.isEmpty else { return }
        empty.isHidden = !rows.isEmpty
        if rows.isEmpty {
            let text = NSMutableAttributedString(
                string: configuration.emptyTitle + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]
            )
            text.append(NSAttributedString(
                string: configuration.emptyMessage,
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor]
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
        return configuration.menu?(targets.filter(rows.indices.contains).map { rows[$0] })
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
        // 固定注册一次、悬停时才取文案:内容再怎么变都不用重建提示区域。
        if !cell.hasTooltipArea { cell.registerTooltip() }
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) { refresh() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying else { return }
        configuration.onSelect?(selectedIDs)
    }
}

private extension Int {
    func clamped(atLeast lower: Int) -> Int { Swift.max(self, lower) }
}

/// 支持 ⌘C 与「右键先定位到行」的 `NSTableView`。
private final class CopyableTableView: NSTableView {
    var menuProvider: (() -> NSMenu?)?
    var copyProvider: (() -> String?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        _ = super.menu(for: event) // 让系统先更新 clickedRow
        return menuProvider?()
    }

    @objc func copy(_ sender: Any?) {
        guard let text = copyProvider?() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func mouseDown(with event: NSEvent) {
        // 点空白处取消选中(收起详情抽屉)。
        if row(at: convert(event.locationInWindow, from: nil)) == -1 { deselectAll(nil) }
        super.mouseDown(with: event)
    }
}

/// 闭包式菜单项,省掉每处都写 target/action。
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void
    init(_ title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func run() { handler() }
}
