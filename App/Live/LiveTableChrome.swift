import AppKit
import Core

/// 支持 ⌘C、右键定位到行、行内按钮、回车 / 删除键和悬停高亮的 `NSTableView`。
final class CopyableTableView: NSTableView {
    var menuProvider: (() -> NSMenu?)?
    var copyProvider: (() -> String?)?
    var clickHandler: ((_ row: Int, _ column: Int) -> Bool)?
    var openHandler: ((Int) -> Void)?
    /// 返回 false = 这张表不支持删除,交还系统处理。
    var deleteHandler: (() -> Bool)?
    private var hoveredRow = -1
    /// 鼠标要变小手的区域。
    var clickableRects: (() -> [NSRect])?

    override func resetCursorRects() {
        super.resetCursorRects()
        for rect in clickableRects?() ?? [] where !rect.isEmpty { addCursorRect(rect, cursor: .pointingHand) }
    }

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
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        // 点空白处取消选中(收起详情抽屉)。
        if row == -1 { deselectAll(nil) }
        if clickHandler?(row, column(at: point)) == true { return }
        if event.clickCount == 2, row >= 0 { openHandler?(row) }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .carriageReturn, .enter: if selectedRow >= 0 { openHandler?(selectedRow) }
        case .delete, .deleteForward: if deleteHandler?() != true { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hover(-1)
    }

    private func hover(_ row: Int) {
        guard row != hoveredRow else { return }
        hoveredRow = row
        enumerateAvailableRowViews { view, index in (view as? SkyRowView)?.isHovered = index == row }
    }
}

/// 换到这一页时轻轻浮上来的滚动区。
final class FloatingScrollView: NSScrollView {
    var rowsRiseInTurn = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // 图层要先在,动画才有东西可加。
        wantsLayer = true
        guard rowsRiseInTurn, let table = documentView as? NSTableView else { return floatIn() }
        // Rows exist only after the first layout.
        DispatchQueue.main.async {
            let first = table.rows(in: table.visibleRect).location
            table.enumerateAvailableRowViews { view, row in view.floatIn(delay: Double(min(max(row - first, 0), 8)) * 0.03) }
        }
    }
}

/// 天色的行底:隔行 / 悬停 / 选中三种纯色。
final class SkyRowView: NSTableRowView {
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let index = (superview as? NSTableView)?.row(for: self) ?? 0
        guard isHovered || index % 2 == 1 else { return }
        (isHovered ? Theme.hover : Theme.stripe).setFill()
        bounds.fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        Theme.selected.setFill()
        bounds.fill()
    }
}

/// 可排序的列头显示小手;两端留给系统的调列宽光标。
final class SkyHeaderView: NSTableHeaderView {
    var covered: CGFloat = 0

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let table = tableView else { return }
        var visible = visibleRect
        visible.size.width -= covered
        for (index, column) in table.tableColumns.enumerated() where column.sortDescriptorPrototype != nil {
            let rect = headerRect(ofColumn: index).insetBy(dx: 6, dy: 0).intersection(visible)
            if !rect.isEmpty { addCursorRect(rect, cursor: .pointingHand) }
        }
    }
}

/// 天色的表头:纯底色 + 文字 + 排序箭头。
final class SkyHeaderCell: NSTableHeaderCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        fill(cellFrame)
        drawInterior(withFrame: cellFrame, in: controlView)
        guard let header = controlView as? NSTableHeaderView, let table = header.tableView, let sort = table.sortDescriptors.first,
              let column = table.tableColumns.first(where: { $0.headerCell === self }),
              column.sortDescriptorPrototype?.key == sort.key else { return }
        let x = cellFrame.minX + 9 + titleSize.width + 6
        styled(sort.ascending ? "↑" : "↓").draw(at: NSPoint(x: x, y: cellFrame.midY - titleSize.height / 2))
    }

    override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) { draw(withFrame: cellFrame, in: controlView) }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let height = titleSize.height
        styled(stringValue).draw(in: NSRect(
            x: cellFrame.minX + 9, y: cellFrame.midY - height / 2, width: cellFrame.width - 12, height: height
        ))
    }

    private var titleSize: NSSize { styled(stringValue).size() }

    private func styled(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: Theme.muted, .paragraphStyle: style
        ])
    }

    private func fill(_ rect: NSRect) {
        Theme.header.setFill()
        rect.fill()
        Theme.line.setFill()
        NSRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1).fill()
    }
}

/// 闭包式菜单项,省掉每处都写 target/action。
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void
    /// 选中之后再做的事(表格用它让改到的行弹一下)。
    var didRun: (@MainActor () -> Void)?

    init(_ title: String, symbol: String? = nil, color: NSColor = Theme.muted, isOn: Bool = false, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        image = symbol.flatMap { Self.icon($0, color) }
        state = isOn ? .on : .off
    }

    /// 一种走法:图标和颜色与表格里的胶囊一致。
    convenience init(route rule: ProxyRule, isOn: Bool = false, handler: @escaping @MainActor () -> Void) {
        self.init(RuleMenuText.title(rule), symbol: RouteText.symbol(rule), color: Theme.color(rule), isOn: isOn, handler: handler)
    }

    static func icon(_ symbol: String, _ color: NSColor) -> NSImage? { SymbolCache.image(symbol).flatMap { SymbolCache.tinted($0, color) } }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    @objc private func run() {
        handler()
        didRun?()
    }
}

@MainActor
extension NSMenu {
    /// 给所有菜单项(含子菜单)挂上同一个「选中之后」。
    func onRun(_ action: @escaping @MainActor () -> Void) {
        for item in items {
            (item as? ActionMenuItem)?.didRun = action
            item.submenu?.onRun(action)
        }
    }
}
