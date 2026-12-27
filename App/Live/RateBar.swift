import SwiftUI
import AppKit
import AppFeature

/// 速率下面那条细线:长度 = 快慢(每长五分之一约快 10 倍),琥珀色 = 发出,蓝色 = 收到。
/// 伸缩交给系统合成,不触发重绘;停在原处时零开销。
@MainActor
final class RateBar: NSView {
    static let height: CGFloat = 3
    private let up = CALayer()
    private let down = CALayer()
    private var shown = TrafficRate()
    private var width: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in [up, down] {
            bar.anchorPoint = .zero
            bar.cornerRadius = Self.height / 2
            bar.frame = CGRect(x: 0, y: 0, width: 0, height: Self.height)
            layer?.addSublayer(bar)
        }
        recolor()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    private func recolor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            up.backgroundColor = Theme.observe.cgColor
            down.backgroundColor = Theme.accent.cgColor
        }
    }

    /// 1 KB/s 起步,100 MB/s 满格。
    static func fraction(_ rate: Double) -> CGFloat { CGFloat(min(1, max(0, log10(rate / 1024 + 1) / 5))) }

    /// `isAnimated` = 还是同一个应用 / 连接在变;换了一行就直接到位。
    func show(_ rate: TrafficRate, isAnimated: Bool) {
        guard rate != shown || bounds.width != width else { return }
        let old = Self.fraction(shown.total), new = Self.fraction(rate.total)
        let animates = isAnimated && !Motion.isReduced && window != nil
        shown = rate
        width = bounds.width
        let length = width * new, sent = rate.total > 0 ? length * rate.up / rate.total : 0
        // 两段都看得见时中间留一点缝。
        let gap: CGFloat = sent >= 2 && length - sent >= 3 ? 1 : 0
        CATransaction.begin()
        CATransaction.setDisableActions(!animates)
        CATransaction.setAnimationDuration(0.35)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        up.bounds.size.width = sent
        // 宽度为 0 的圆角仍会留下一个小点。
        for bar in [up, down] { bar.opacity = length > 0 ? 1 : 0 }
        down.position.x = sent + gap
        down.bounds.size.width = max(0, length - sent - gap)
        CATransaction.commit()
        // 一下子快了约 10 倍以上:跳一下,余光就能看到是谁。
        if animates, new - old >= 0.2 { surge() }
    }

    private func surge() {
        for bar in [up, down] {
            let swell = CAKeyframeAnimation(keyPath: "transform.scale.y")
            swell.values = [1, 2.4, 1]
            swell.duration = 0.4
            bar.add(swell, forKey: "surge")
        }
    }
}

/// 状态栏的总速率:数字滚到新值,下面一条细线。看不见时不刷新。
struct LiveRate: NSViewRepresentable {
    let store: Store

    func makeNSView(context: Context) -> LiveRateView { LiveRateView(store: store) }
    func updateNSView(_ view: LiveRateView, context: Context) {}
}

@MainActor
final class LiveRateView: LiveView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private let bar = RateBar()
    private var renderers = [LineRenderer(), LineRenderer()]
    private var from = TrafficRate()
    private var target = TrafficRate()
    private lazy var slide = Slide(self, duration: 0.4, framesPerSecond: 20)
    override var isFlipped: Bool { true }

    override init(store: Store) {
        super.init(store: store)
        addSubview(bar)
    }

    override func layout() {
        super.layout()
        bar.frame = NSRect(x: 0, y: bounds.height - RateBar.height, width: bounds.width, height: RateBar.height)
        bar.show(target, isAnimated: false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { slide.stop() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func refresh() {
        let new = store.totalRate
        guard new != target else { return }
        from = current
        target = new
        bar.show(new, isAnimated: true)
        slide.run()
        needsDisplay = true
    }

    private var current: TrafficRate {
        let progress = Double(slide.progress)
        return TrafficRate(up: from.up + (target.up - from.up) * progress, down: from.down + (target.down - from.down) * progress)
    }

    /// 发出、收到各占一半,数字变长变短都不会推动另一个。
    override func draw(_ dirtyRect: NSRect) {
        let rate = current, half = bounds.width / 2
        for (index, part) in [("↑", rate.up, Theme.observe), ("↓", rate.down, Theme.accent)].enumerated() {
            renderers[index].invalidate()
            renderers[index].prepare([
                .init(text: part.0 + " ", color: part.2), .init(text: TrafficFormat.rate(part.1), color: Theme.ink)
            ], font: Self.font)
            renderers[index].draw(in: NSRect(x: half * CGFloat(index), y: 0, width: half - 4, height: bounds.height - RateBar.height - 1))
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { "↑ \(TrafficFormat.rate(target.up))  ↓ \(TrafficFormat.rate(target.down))" }
}
