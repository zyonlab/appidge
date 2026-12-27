import AppKit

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
    /// 悬停提示;nil 时显示整格全文(列窄被截断时有用)。
    var tooltip: String?

    init(
        _ text: String, color: NSColor = .labelColor, icon: NSImage? = nil, iconTint: NSColor? = nil,
        pill: NSColor? = nil, monospaced: Bool = false, tooltip: String? = nil
    ) {
        self.init(segments: [Segment(text: text, color: color)], icon: icon, iconTint: iconTint,
                  pill: pill, monospaced: monospaced, tooltip: tooltip)
    }

    init(
        segments: [Segment], icon: NSImage? = nil, iconTint: NSColor? = nil,
        pill: NSColor? = nil, monospaced: Bool = false, tooltip: String? = nil
    ) {
        self.segments = segments
        self.icon = icon
        self.iconTint = iconTint
        self.pill = pill
        self.monospaced = monospaced
        self.tooltip = tooltip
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
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    private(set) var content = LiveCellContent("")
    private var renderer = LineRenderer()
    override var isFlipped: Bool { true }

    func show(_ new: LiveCellContent) {
        guard new != content else { return }
        if new.segments != content.segments || new.monospaced != content.monospaced { renderer.invalidate() }
        content = new
        needsDisplay = true
    }

    /// 语义色随明暗解析成 CGColor 后就固定了,外观切换要重新排版。
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderer.invalidate()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        renderer.prepare(content.segments, font: content.monospaced ? Self.mono : Self.font)
        var x: CGFloat = 4
        let iconSide: CGFloat = content.icon == nil ? 0 : (content.iconTint == nil ? 16 : 11)
        let iconSpace = content.icon == nil ? 0 : iconSide + 5
        if let pill = content.pill {
            let width = min(bounds.width - 8, ceil(renderer.width) + iconSpace + 14)
            pill.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: (bounds.height - 17) / 2, width: width, height: 17), xRadius: 8.5, yRadius: 8.5).fill()
            x += 7
        }
        if let icon = content.icon {
            Self.draw(icon, in: NSRect(x: x, y: (bounds.height - iconSide) / 2, width: iconSide, height: iconSide), tint: content.iconTint)
            x += iconSpace
        }
        renderer.draw(in: NSRect(x: x, y: 0, width: bounds.width - x - (content.pill == nil ? 2 : 10), height: bounds.height))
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

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { content.plainText }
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
