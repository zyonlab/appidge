import AppKit
import AppFeature

/// 表格一格要画的内容。`Equatable` 是省 CPU 的关键:内容没变就完全不碰这一格。
struct LiveCellContent: Equatable {
    struct Segment: Equatable {
        var text: String
        var color: NSColor
    }

    var icon: NSImage?
    /// 图标着色(SF Symbol);应用图标为 nil。
    var iconTint: NSColor?
    var segments: [Segment]
    /// 非 nil 时整段文字套一枚胶囊底色。
    var pill: NSColor?
    var monospaced = false
    /// 非 nil 时画一个开关。
    var toggle: Bool?
    /// 非 nil 时在文字下面画速率条。
    var meter: Meter?
    /// `id` = 这是谁的速率。格子会原地换行,只有同一个在变时才播动画。
    struct Meter: Equatable {
        let id: String
        let rate: TrafficRate
    }
    /// 悬停提示;nil 时显示整格全文(列窄被截断时有用)。
    var tooltip: String?
    /// 列可点、但这一格眼下点了没用(已经拦截)时设为 false。
    var isClickable = true
    var isPressable: Bool { isClickable && (toggle != nil || !plainText.isEmpty) }

    init(
        _ text: String, color: NSColor = Theme.ink, icon: NSImage? = nil, iconTint: NSColor? = nil,
        pill: NSColor? = nil, monospaced: Bool = false, toggle: Bool? = nil, tooltip: String? = nil
    ) {
        self.init(segments: [Segment(text: text, color: color)], icon: icon, iconTint: iconTint,
                  pill: pill, monospaced: monospaced, toggle: toggle, tooltip: tooltip)
    }

    init(
        segments: [Segment], icon: NSImage? = nil, iconTint: NSColor? = nil,
        pill: NSColor? = nil, monospaced: Bool = false, toggle: Bool? = nil, tooltip: String? = nil
    ) {
        self.toggle = toggle
        self.segments = segments
        self.icon = icon
        self.iconTint = iconTint
        self.pill = pill
        self.monospaced = monospaced
        self.tooltip = tooltip
    }

    /// 某个应用 / 某条连接的速率;没在传就是「—」。
    @MainActor static func rate(_ rate: TrafficRate, id: String, color: NSColor = Theme.ink) -> LiveCellContent {
        let isIdle = rate.total < 52 // 不到 0.05K/s,写出来也是 0
        var content = LiveCellContent(
            isIdle ? "—" : TrafficFormat.rate(rate.total), color: isIdle ? Theme.muted : color,
            tooltip: isIdle ? nil : "↑ \(TrafficFormat.rate(rate.up))   ↓ \(TrafficFormat.rate(rate.down))"
        )
        content.meter = Meter(id: id, rate: isIdle ? TrafficRate() : rate)
        return content
    }

    var plainText: String { segments.map(\.text).joined() }
}

/// 单行文字的快速绘制:排版结果(`CTLine`)缓存到内容或宽度变化为止,重绘只剩贴字形。
/// `NSAttributedString.draw` 每次都重新排版,一格约 0.3 ms;这里约十分之一。
@MainActor
struct LineRenderer {
    private var line: CTLine?
    private var fitted: CTLine?
    private var fittedWidth: CGFloat = -1
    private(set) var width: CGFloat = 0
    private var ascent: CGFloat = 0
    private var descent: CGFloat = 0

    mutating func invalidate() {
        line = nil
        fitted = nil
    }

    mutating func prepare(_ segments: [LiveCellContent.Segment], font: NSFont) {
        guard line == nil else { return }
        let text = NSMutableAttributedString()
        for segment in segments {
            text.append(NSAttributedString(string: segment.text, attributes: [
                .font: font, .foregroundColor: segment.color.cgColor
            ]))
        }
        let new = CTLineCreateWithAttributedString(text)
        width = CGFloat(CTLineGetTypographicBounds(new, &ascent, &descent, nil))
        line = new
        fitted = nil
    }

    /// 在(翻转坐标的)`rect` 里垂直居中画一行,放不下就尾部截断。
    mutating func draw(in rect: NSRect, alignment: NSTextAlignment = .left) {
        guard let line, let context = NSGraphicsContext.current?.cgContext, rect.width > 0 else { return }
        if fitted == nil || fittedWidth != rect.width {
            fittedWidth = rect.width
            fitted = width <= rect.width ? line : Self.truncate(line, to: rect.width)
        }
        guard let fitted else { return }
        let x = alignment == .right ? rect.maxX - min(width, rect.width) : rect.minX
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: rect.midY + (ascent - descent) / 2)
        CTLineDraw(fitted, context)
        context.restoreGState()
    }

    private static func truncate(_ line: CTLine, to width: CGFloat) -> CTLine? {
        guard let run = (CTLineGetGlyphRuns(line) as? [CTRun])?.last else { return line }
        let token = CTLineCreateWithAttributedString(
            NSAttributedString(string: "…", attributes: CTRunGetAttributes(run) as? [NSAttributedString.Key: Any])
        )
        return CTLineCreateTruncatedLine(line, Double(width), .end, token) ?? token
    }
}

/// 复用的表格单元:直接画一行文字 + 可选图标 / 胶囊,没有子视图、没有 Auto Layout。
@MainActor
final class LiveCell: NSView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let chip = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let toggleSize = NSSize(width: 32, height: 18)

    private(set) var content = LiveCellContent("")
    private var renderer = LineRenderer()
    /// 只有拨过的开关才建。
    private var slide: Slide?
    /// 只有速率列才建。
    private var bar: RateBar?
    /// 用户刚点了这一格,下一次内容变化要播动画;滚动复用和流量刷新不播。
    private var isPressed = false
    override var isFlipped: Bool { true }

    func willPress() {
        Motion.tap()
        if content.toggle == nil { bump() } else { isPressed = true }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isPressed = false
        slide?.stop()
    }

    /// 离开窗口后系统会停发刷新信号,滑到一半的动画等不到结束,必须在这里收掉,否则永远不释放。
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { slide?.stop() }
    }

    func show(_ new: LiveCellContent) {
        guard new != content else { return }
        if isPressed, let old = content.toggle, let isOn = new.toggle, old != isOn {
            let slide = slide ?? Slide(self)
            self.slide = slide
            slide.run()
        }
        isPressed = false
        if new.segments != content.segments || new.monospaced != content.monospaced { renderer.invalidate() }
        let isSame = new.meter?.id == content.meter?.id
        content = new
        needsDisplay = true
        showMeter(isAnimated: isSame)
    }

    private func showMeter(isAnimated: Bool) {
        guard let meter = content.meter else {
            bar?.isHidden = true
            return
        }
        let bar = bar ?? {
            let new = RateBar()
            addSubview(new)
            self.bar = new
            return new
        }()
        bar.isHidden = false
        bar.frame = NSRect(x: 4, y: bounds.height - RateBar.height - 4, width: max(0, bounds.width - 8), height: RateBar.height)
        bar.show(meter.rate, isAnimated: isAnimated)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if bar != nil { showMeter(isAnimated: false) }
    }

    /// 语义色随明暗解析成 CGColor 后就固定了,外观切换要重新排版。
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderer.invalidate()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        renderer.prepare(content.segments, font: content.monospaced ? Self.mono : (content.pill == nil ? Self.font : Self.chip))
        var x: CGFloat = 4
        var right = bounds.width - 2
        if let isOn = content.toggle {
            // 只有开关的格子靠左,与列头对齐;带文字时开关在右。
            let toggleX = content.segments.allSatisfy(\.text.isEmpty) ? x : right - Self.toggleSize.width
            right = toggleX - 4
            let origin = NSPoint(x: toggleX, y: (bounds.height - Self.toggleSize.height) / 2)
            Self.drawToggle(isOn, progress: slide?.progress ?? 1, in: NSRect(origin: origin, size: Self.toggleSize))
        }
        let iconSide: CGFloat = content.icon == nil ? 0 : (content.iconTint == nil ? 20 : 12)
        let iconSpace = content.icon == nil ? 0 : iconSide + (content.iconTint == nil ? 8 : 5)
        if let pill = content.pill, !content.plainText.isEmpty {
            let width = min(right - x, ceil(renderer.width) + iconSpace + 16)
            pill.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: (bounds.height - 21) / 2, width: width, height: 21), xRadius: 10.5, yRadius: 10.5).fill()
            x += 8
            right -= 8
        }
        if let icon = content.icon {
            Self.draw(icon, in: NSRect(x: x, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide), tint: content.iconTint)
            x += iconSpace
        }
        let height = bounds.height - (content.meter == nil ? 0 : RateBar.height + 2)
        renderer.draw(in: NSRect(x: x, y: 0, width: right - x, height: height))
    }

    private static func drawToggle(_ isOn: Bool, progress: CGFloat, in rect: NSRect) {
        (isOn ? Theme.accentFill : Theme.toggleOff).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        NSColor.white.setFill()
        let side = rect.height - 4
        let position = isOn ? progress : 1 - progress
        NSBezierPath(ovalIn: NSRect(x: rect.minX + 2 + (rect.width - side - 4) * position, y: rect.minY + 2, width: side, height: side)).fill()
    }

    private static func draw(_ icon: NSImage, in rect: NSRect, tint: NSColor?) {
        let image = tint.flatMap { SymbolCache.tinted(icon, $0) } ?? icon
        let scale = min(rect.width / max(image.size.width, 1), rect.height / max(image.size.height, 1))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: 悬停提示 / 无障碍

    private(set) var hasTooltipArea = false

    func registerTooltip() {
        hasTooltipArea = true
        addToolTip(NSRect(x: 0, y: 0, width: 4000, height: 40), owner: self, userData: nil)
    }

    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        content.tooltip ?? content.plainText
    }

    /// 可点的格子(开关 / 行内按钮)由表格填上,供 VoiceOver 触发。
    var onPress: (() -> Void)?

    override func isAccessibilityElement() -> Bool { true }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? {
        if content.toggle != nil { return .checkBox }
        return onPress == nil || content.plainText.isEmpty ? .staticText : .button
    }
    override func accessibilityLabel() -> String? { content.toggle == nil && onPress == nil ? nil : content.tooltip ?? content.plainText }
    override func accessibilityValue() -> Any? { content.toggle ?? content.plainText }
    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}

/// SF Symbol 按名缓存(每次 `NSImage(systemSymbolName:)` 都要查目录)。
@MainActor
enum SymbolCache {
    private struct TintKey: Hashable {
        let image: ObjectIdentifier
        let color: NSColor
    }
    private static var cache: [String: NSImage] = [:]
    private static var tints: [TintKey: NSImage] = [:]

    static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage? {
        let key = TintKey(image: ObjectIdentifier(image), color: color)
        if let hit = tints[key] { return hit }
        let tinted = image.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [color]))
        tints[key] = tinted
        return tinted
    }

    static func image(_ name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        cache[name] = image
        return image
    }
}
