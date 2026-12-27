import SwiftUI
import AppKit
import AppFeature

/// 跟着流量刷新的 AppKit 视图基类:**只在真的看得见时**订阅 ``TrafficFeed``。
/// 窗口关闭、最小化、切走空间、被完全遮住 → 立即退订(零定时器、零重绘);重新可见时先补一次刷新。
@MainActor
class LiveView: NSView {
    let store: Store
    private var token: TrafficFeed.Token?

    init(store: Store) {
        self.store = store
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 子类在这里从 `store.state` 拉最新值,只改变化的部分。
    func refresh() {}

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let window {
            NotificationCenter.default.removeObserver(
                self, name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
        }
        if newWindow == nil { setLive(false) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(occlusionChanged),
            name: NSWindow.didChangeOcclusionStateNotification, object: window
        )
        refresh()
        occlusionChanged()
    }

    @objc private func occlusionChanged() {
        setLive(window?.occlusionState.contains(.visible) == true)
    }

    private func setLive(_ live: Bool) {
        if live, token == nil {
            token = store.traffic.subscribe { [weak self] in self?.refresh() }
            refresh()
        } else if !live, let current = token {
            store.traffic.unsubscribe(current)
            token = nil
        }
    }
}

/// 一小段跟着流量变的文字(状态栏的连接数 / 累计流量)。固定尺寸、自己重绘,不惊动 SwiftUI 布局。
struct LiveText: NSViewRepresentable {
    let store: Store
    var alignment: NSTextAlignment = .left
    var color: NSColor = Theme.ink
    /// 从当前 state 算出要显示的文字;只在流量通知到达时调用。
    let text: @MainActor (Store) -> String

    func makeNSView(context: Context) -> LiveTextView {
        LiveTextView(store: store, alignment: alignment, color: color, text: text)
    }

    func updateNSView(_ view: LiveTextView, context: Context) {
        view.color = color
        view.text = text
        view.refresh()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveTextView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 100, height: 14))
    }
}

@MainActor
final class LiveTextView: LiveView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private let alignment: NSTextAlignment
    private var renderer = LineRenderer()
    private var value = ""
    var text: @MainActor (Store) -> String
    var color: NSColor { didSet { if color != oldValue { redraw() } } }
    override var isFlipped: Bool { true }

    init(store: Store, alignment: NSTextAlignment, color: NSColor, text: @escaping @MainActor (Store) -> String) {
        self.alignment = alignment
        self.text = text
        self.color = color
        super.init(store: store)
    }

    private func redraw() {
        renderer.invalidate()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    override func refresh() {
        let new = text(store)
        guard new != value else { return }
        value = new
        redraw()
    }

    override func draw(_ dirtyRect: NSRect) {
        renderer.prepare([.init(text: value, color: color)], font: Self.font)
        renderer.draw(in: bounds, alignment: alignment)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { value }
}

/// 一行「图标 + 文字」(收起的事件日志)。画法与表格单元相同,内容没变就不重绘。
struct LiveLine: NSViewRepresentable {
    let store: Store
    let content: @MainActor (Store) -> LiveCellContent

    func makeNSView(context: Context) -> LiveLineView { LiveLineView(store: store, content: content) }

    func updateNSView(_ view: LiveLineView, context: Context) {
        view.content = content
        view.refresh()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveLineView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 200, height: 24))
    }
}

@MainActor
final class LiveLineView: LiveView {
    private let cell = LiveCell()
    var content: @MainActor (Store) -> LiveCellContent

    init(store: Store, content: @escaping @MainActor (Store) -> LiveCellContent) {
        self.content = content
        super.init(store: store)
        addSubview(cell)
    }

    override func layout() {
        super.layout()
        cell.frame = bounds
    }

    override func refresh() { cell.show(content(store)) }
}

/// 少数仍用 SwiftUI 画、又要展示实时流量的小面板(连接详情、菜单栏下拉)的刷新范围:
/// 只有 `content` 随流量重算,且只在它看得见时。列表这类大视图不要用它,用 ``LiveTable``。
struct LiveScope<Content: View>: View {
    let store: Store
    @ViewBuilder let content: () -> Content
    @State private var ticker = Ticker()

    var body: some View {
        _ = ticker.revision
        return content().background(Probe(store: store, ticker: ticker))
    }

    @MainActor @Observable final class Ticker { var revision = 0 }

    private struct Probe: NSViewRepresentable {
        let store: Store
        let ticker: Ticker
        func makeNSView(context: Context) -> ProbeView { ProbeView(store: store, ticker: ticker) }
        func updateNSView(_ view: ProbeView, context: Context) {}
    }

    private final class ProbeView: LiveView {
        private let ticker: Ticker
        init(store: Store, ticker: Ticker) {
            self.ticker = ticker
            super.init(store: store)
        }
        /// 推迟到下一拍:`refresh` 可能在 SwiftUI 更新过程中被调用,不能当场改 @Observable。
        override func refresh() {
            let ticker = ticker
            Task { @MainActor in ticker.revision &+= 1 }
        }
    }
}
