import AppKit
import AppFeature

/// 让表格的列始终铺满可见宽度。系统的自动调整只跟随窗口变化,首选宽放不下时会把右边的列留在窗口外。
@MainActor
final class ColumnFitter {
    private let table: NSTableView
    /// 各列的首选宽度;用户拖过列宽后以拖出来的为准。
    private var preferred: [NSUserInterfaceItemIdentifier: CGFloat]
    private var fittedWidth: CGFloat = 0
    private var isFitting = false

    /// 列加完之后再建。
    init(_ table: NSTableView) {
        self.table = table
        table.columnAutoresizingStyle = .noColumnAutoresizing
        preferred = Dictionary(uniqueKeysWithValues: table.tableColumns.map { ($0.identifier, $0.width) })
    }

    func fit(to width: CGFloat) {
        let columns = table.tableColumns
        guard width > 0, width != fittedWidth, !columns.isEmpty else { return }
        fittedWidth = width
        // 列间距和边距与列宽无关,从现状里减出来。
        let spacing = table.rect(ofColumn: columns.count - 1).maxX - columns.reduce(0) { $0 + $1.width }
        let widths = ColumnFit.widths(
            columns.map { ColumnFit.Column(preferred: preferred[$0.identifier] ?? $0.width, min: $0.minWidth, max: $0.maxWidth) },
            available: width - spacing
        )
        isFitting = true
        for (column, width) in zip(columns, widths) { column.width = width.rounded(.down) }
        isFitting = false
    }

    func columnDidResize() {
        guard !isFitting else { return }
        for column in table.tableColumns { preferred[column.identifier] = column.width }
    }
}
