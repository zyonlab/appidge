import SwiftUI
import AppKit
import AppFeature

/// 主窗口顶部的天空:从左到右是今天的 0 点到 24 点,太阳停在此刻,地平线的起伏是每半小时
/// 发出的流量。没人操作时凌晨隆起一座山,一眼就知道夜里有东西在往外发。
/// 画一次就缓存成图层内容,只有数据、尺寸或外观变了才重画,没有动画。
struct SkyHeader: NSViewRepresentable {
    static let height: CGFloat = 104
    let store: Store
    /// 菜单栏面板与引导里的矮版本:不负责拖动窗口。
    var isCompact = false
    /// 没在正常接管时天色变暗;恢复时一道光扫过去。
    var level = TakeoverSummary.Level.working

    func makeNSView(context: Context) -> SkyView {
        let view = SkyView(store: store)
        view.isCompact = isCompact
        view.level = level
        return view
    }
    func updateNSView(_ view: SkyView, context: Context) { view.level = level }
}

@MainActor
final class SkyView: LiveView {
    private struct Star {
        let x, y, size, alpha: CGFloat
    }

    /// 位置固定的几颗星,只撒在夜晚那两头。
    private static let stars: [Star] = (0..<30).compactMap { index in
        let size: CGFloat = index % 5 == 0 ? 2.5 : 1.5
        let y = CGFloat(6 + index * 37 % 66)
        let x = index < 20 ? CGFloat(index * 47 % 228) / 1000 : 0.86 + CGFloat(index * 29 % 135) / 1000
        // 左上角留给窗口按钮和标题。
        if index < 20, x < 0.13, y < 46 { return nil }
        return Star(x: x, y: y, size: size, alpha: 0.35 + CGFloat(index % 3) * 0.22)
    }
    private static let readoutFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    private var sent: [Int64] = Array(repeating: 0, count: 48)
    private var minute = 0
    private var hoveredSlot: Int?
    var level = TakeoverSummary.Level.working {
        didSet {
            guard level != oldValue else { return }
            needsDisplay = true
            if level == .working, window != nil { sweep() }
        }
    }
    var isCompact = false
    /// 太阳与读数条的顶:离底边固定,矮版本也不会出界。
    private var sunTop: CGFloat { bounds.height - 46 }
    override var isFlipped: Bool { true }

    // MARK: 数据

    override func refresh() {
        let time = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let now = (time.hour ?? 0) * 60 + (time.minute ?? 0)
        let sent = store.journal.sentByHalfHour
        // 太阳一分钟才挪不到一个点,五分钟画一次足够。
        guard sent != self.sent || abs(now - minute) >= 5 else { return }
        self.sent = sent
        minute = now
        needsDisplay = true
    }

    private var currentSlot: Int { min(47, minute / 30) }

    // MARK: 绘制

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isNight = Theme.isNight(effectiveAppearance)
        let stops = Theme.sky(isNight: isNight)
        NSGradient(colors: stops.map(\.color), atLocations: stops.map(\.at), colorSpace: .sRGB)?.draw(in: bounds, angle: 0)
        if isNight {
            // 矮版本放不下靠下的星星,不然会画到外面。
            for star in Self.stars where star.y < bounds.height - 8 {
                NSColor.white.withAlphaComponent(star.alpha).setFill()
                NSBezierPath(ovalIn: NSRect(x: star.x * bounds.width, y: star.y, width: star.size, height: star.size)).fill()
            }
        }
        NSColor(srgbRed: 1, green: 0.953, blue: 0.812, alpha: 1).setFill()
        let sunX = CGFloat(minute) / 1440 * bounds.width
        NSBezierPath(ovalIn: NSRect(x: sunX - 13, y: sunTop, width: 26, height: 26)).fill()
        if level != .working {
            Theme.ground.withAlphaComponent(0.55).setFill()
            bounds.fill()
            if level == .failed || level == .attention {
                (level == .failed ? Theme.blockFill : Theme.observeFill).setFill()
                bounds.fill()
            }
        }
        Theme.ground.setFill()
        ridge().fill()
        if let slot = hoveredSlot { drawReadout(slot) }
    }

    /// 开始接管的那一刻,一道光从午夜扫到午夜。播一次就移除。
    private func sweep() {
        guard !Motion.isReduced, let layer else { return }
        let beam = CAGradientLayer(), width: CGFloat = 260
        beam.frame = CGRect(x: -width, y: 0, width: width, height: bounds.height)
        beam.startPoint = CGPoint(x: 0, y: 0.5)
        beam.endPoint = CGPoint(x: 1, y: 0.5)
        beam.colors = [NSColor.white.withAlphaComponent(0), .white.withAlphaComponent(0.55), .white.withAlphaComponent(0)].map(\.cgColor)
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.toValue = bounds.width + width
        move.duration = 0.9
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { beam.removeFromSuperlayer() }
        layer.addSublayer(beam)
        beam.add(move, forKey: "sweep")
        CATransaction.commit()
    }

    private func ridge() -> NSBezierPath {
        let peak = max(sent.max() ?? 0, 1 << 20)
        let points = (0...currentSlot).map { slot in
            NSPoint(x: slotX(slot), y: bounds.height - 4 - 34 * sqrt(CGFloat(sent[slot]) / CGFloat(peak)))
        }
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: bounds.height))
        path.line(to: NSPoint(x: 0, y: points[0].y))
        path.line(to: points[0])
        for (from, target) in zip(points, points.dropFirst()) { path.ease(from: from, to: target) }
        let last = points[points.count - 1]
        let rest = NSPoint(x: min(bounds.width, last.x + bounds.width / 40), y: bounds.height - 2)
        path.ease(from: last, to: rest)
        path.line(to: NSPoint(x: bounds.width, y: rest.y))
        path.line(to: NSPoint(x: bounds.width, y: bounds.height))
        path.close()
        return path
    }

    private func slotX(_ slot: Int) -> CGFloat { (CGFloat(slot) + 0.5) / 48 * bounds.width }

    private func drawReadout(_ slot: Int) {
        let x = slotX(slot)
        Theme.ink.setFill()
        NSRect(x: x, y: sunTop - 6, width: 1, height: bounds.height - sunTop + 6).fill()
        let text = NSAttributedString(string: describe(slot), attributes: [.font: Self.readoutFont, .foregroundColor: Theme.ink])
        let size = text.size()
        let box = NSRect(x: slot > 30 ? x - size.width - 25 : x + 7, y: sunTop - 6, width: size.width + 18, height: 22)
        Theme.drawer.setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        text.draw(at: NSPoint(x: box.minX + 9, y: box.midY - size.height / 2))
    }

    private func describe(_ slot: Int) -> String {
        let time = String(format: "%d:%02d", slot / 2, slot % 2 * 30)
        return String(localized: "\(time) 发出 \(TrafficFormat.bytes(sent[slot]))")
    }

    // MARK: 悬停 / 拖动窗口

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let slot = Int(point.x / max(bounds.width, 1) * 48)
        setHovered(point.y >= sunTop - 8 && (0...currentSlot).contains(slot) ? slot : nil)
    }

    override func mouseExited(with event: NSEvent) { setHovered(nil) }

    private func setHovered(_ slot: Int?) {
        guard slot != hoveredSlot else { return }
        hoveredSlot = slot
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard !isCompact else { return super.mouseDown(with: event) }
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? {
        let peak = sent.indices.max { sent[$0] < sent[$1] } ?? 0
        return String(localized: "今天每半小时发出的流量，最高：\(describe(peak))")
    }
}

private extension NSBezierPath {
    /// 两点间水平起止的平滑曲线。
    func ease(from start: NSPoint, to end: NSPoint) {
        let middle = (start.x + end.x) / 2
        curve(to: end, controlPoint1: NSPoint(x: middle, y: start.y), controlPoint2: NSPoint(x: middle, y: end.y))
    }
}
