import SwiftUI
import AppKit
import Core

/// 「天色」配色:夜空(深)/ 白昼(浅)两套,全部是随外观自动切换的动态色。
/// 只在这里写颜色值;界面一律引用语义名。纯色、无模糊、无动画——静止时零开销。
enum Theme {
    /// 内容区底色 / 表头与次级条 / 状态栏与日志 / 抽屉与弹层。
    static let ground = dynamic(night: 0x10183F, day: 0xFAFCFE)
    static let header = dynamic(night: 0x151E4B, day: 0xEEF4FA)
    static let bar = dynamic(night: 0x0C1333, day: 0xE4EDF6)
    static let drawer = dynamic(night: 0x1A2456, day: 0xFFFFFF)
    /// 表格隔行 / 悬停 / 选中。
    static let stripe = dynamic(night: 0x131C46, day: 0xF3F8FC)
    static let hover = dynamic(night: 0x1A2454, day: 0xEDF4FB)
    static let selected = dynamic(night: 0x2D3C82, day: 0xCDE2F6)

    static let ink = dynamic(night: 0xEEF1FF, day: 0x14204E)
    static let muted = dynamic(night: 0xA9B4DE, day: 0x54618B)
    static let line = dynamic(night: 0xFFFFFF, day: 0x14204E, nightAlpha: 0.09, dayAlpha: 0.11)
    static let field = dynamic(night: 0xFFFFFF, day: 0x14204E, nightAlpha: 0.08, dayAlpha: 0.06)

    static let accent = dynamic(night: 0x8FCDF5, day: 0x1F6FB8)
    /// 实心按钮 / 开关打开 / 分段选中的底色,配白字。
    static let accentFill = dynamic(night: 0x2F7FC4, day: 0x1F6FB8)
    static let toggleOff = dynamic(night: 0xA9B4DE, day: 0x54618B, nightAlpha: 0.45, dayAlpha: 0.45)

    /// 走法语义色:直连与正常 / 代理 / 拦截与失败 / 放行与提醒。
    static let ok = dynamic(night: 0x8DDCB4, day: 0x14784F)
    static let proxy = dynamic(night: 0x8FCDF5, day: 0x1A66AB)
    static let block = dynamic(night: 0xFF9AA8, day: 0xBD2F4C)
    static let observe = dynamic(night: 0xF6C08F, day: 0x9A5410)
    /// 上面四色的胶囊底。单独定义:对动态色取 `withAlphaComponent` 会把它钉死在当前外观。
    static let okFill = dynamic(night: 0x8DDCB4, day: 0x14784F, nightAlpha: 0.15, dayAlpha: 0.12)
    static let proxyFill = dynamic(night: 0x8FCDF5, day: 0x1A66AB, nightAlpha: 0.15, dayAlpha: 0.12)
    static let blockFill = dynamic(night: 0xFF9AA8, day: 0xBD2F4C, nightAlpha: 0.15, dayAlpha: 0.12)
    static let observeFill = dynamic(night: 0xF6C08F, day: 0x9A5410, nightAlpha: 0.15, dayAlpha: 0.12)

    /// 天空上分段控件的底与选中块。
    static let tabs = dynamic(night: 0x0D143C, day: 0xFFFFFF, nightAlpha: 0.77, dayAlpha: 0.72)
    static let tabSelected = dynamic(night: 0xFFFFFF, day: 0xFFFFFF, nightAlpha: 0.23)

    static func color(_ rule: ProxyRule) -> NSColor {
        switch rule {
        case .direct: ok
        case .proxied: proxy
        case .block: block
        case .observe: observe
        }
    }

    static func fill(_ rule: ProxyRule) -> NSColor {
        switch rule {
        case .direct: okFill
        case .proxied: proxyFill
        case .block: blockFill
        case .observe: observeFill
        }
    }

    // MARK: 天空

    /// 从左到右是 0 点到 24 点的天色。
    static func sky(isNight: Bool) -> [(color: NSColor, at: CGFloat)] {
        let stops: [(UInt32, CGFloat)] = isNight
            ? [(0x0D1646, 0), (0x1A2663, 0.13), (0x4A4A8D, 0.22), (0xA98AAD, 0.28), (0xECC4B0, 0.33), (0xCFE3EE, 0.41),
               (0x9FD0F0, 0.54), (0xB4D8EE, 0.65), (0xF0D0B4, 0.74), (0xCF8F9D, 0.81), (0x5D4A8A, 0.89), (0x121C52, 1)]
            : [(0xC3CDEC, 0), (0xD3CFEA, 0.14), (0xEFD0D4, 0.25), (0xFBDCC4, 0.33), (0xDCEDF6, 0.42), (0xB3DCF5, 0.54),
               (0xC6E5F6, 0.65), (0xFBE2C2, 0.75), (0xF6CDC6, 0.83), (0xD5C9E6, 1)]
        return stops.map { (rgb($0.0, 1), $0.1) }
    }

    static func isNight(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func dynamic(night: UInt32, day: UInt32, nightAlpha: CGFloat = 1, dayAlpha: CGFloat = 1) -> NSColor {
        let nightColor = rgb(night, nightAlpha), dayColor = rgb(day, dayAlpha)
        return NSColor(name: nil) { isNight($0) ? nightColor : dayColor }
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension ShapeStyle where Self == Color {
    /// `.foregroundStyle(.theme(Theme.muted))`
    static func theme(_ color: NSColor) -> Color { Color(nsColor: color) }
}

/// 用户选择的外观。落到 `NSApp.appearance`,所有窗口、菜单、弹窗一起变。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, night, day

    static let storageKey = "appearance"
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .night: "夜空"
        case .day: "白昼"
        }
    }

    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .night: NSAppearance(named: .darkAqua)
        case .day: NSAppearance(named: .aqua)
        }
    }

    @MainActor static func applyStored() {
        UserDefaults.standard.string(forKey: storageKey).flatMap(AppAppearance.init)?.apply()
    }
}

// MARK: - 控件样式

/// 天色里的小按钮:浅底 / 实心强调两档。
struct SkyButtonStyle: ButtonStyle {
    var prominent = false
    var height: CGFloat = 26
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: height)
            .foregroundStyle(prominent ? Color.white : .theme(Theme.ink))
            .background(.theme(prominent ? Theme.accentFill : Theme.field), in: RoundedRectangle(cornerRadius: 8))
            .overlay(.theme(isHovering && isEnabled ? Theme.field : .clear), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .pressable(configuration.isPressed)
            .onHover { isHovering = $0 }
    }
}

/// 只有图标的工具按钮,悬停时浮出浅底。
struct SkyIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .frame(width: 28, height: 26)
            .background(isHovering && isEnabled ? .theme(Theme.field) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
            .pressable(configuration.isPressed, scale: 0.86)
            .onHover { isHovering = $0 }
    }
}

/// 分段选择(路由模式 / 协议 / 动作)。
struct SkySegments<Value: Hashable>: View {
    let options: [Value]
    let title: (Value) -> String
    let selection: Value
    let onSelect: (Value) -> Void
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button { Motion.tap(); onSelect(option) } label: {
                    Text(verbatim: title(option))
                        .fixedSize()
                        .fontWeight(isSelected ? .semibold : .regular)
                        .padding(.horizontal, 14)
                        .frame(height: 25)
                        .foregroundStyle(isSelected ? Color.white : .theme(Theme.ink))
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 7).fill(.theme(Theme.accentFill)).matchedGeometryEffect(id: "selected", in: namespace)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 9))
        .geometryGroup()
        .animation(Motion.slide, value: selection)
    }
}

/// 走法胶囊(SwiftUI 版,与表格里 ``RouteText/cell(rule:kind:isBypassed:)`` 同一外观)。
struct RouteChip: View {
    let rule: ProxyRule
    var kind: ProxyKind?
    /// 不带协议的短文案(规则、试算)。
    var isShort = false
    /// 标着这么走,实际没有生效。
    var isBypassed = false

    var body: some View {
        Label(title, systemImage: isBypassed ? RouteText.bypassedSymbol : RouteText.symbol(rule))
            .font(.system(size: 12))
            .labelStyle(TightLabelStyle())
            .lineLimit(1)
            .foregroundStyle(.theme(isBypassed ? Theme.block : Theme.color(rule)))
            .padding(.horizontal, 8)
            .frame(height: 21)
            .background(.theme(isBypassed ? Theme.blockFill : Theme.fill(rule)), in: Capsule())
    }

    private var title: String {
        if isBypassed { return RouteText.bypassed(rule) }
        return isShort ? RuleMenuText.shortTitle(rule) : RouteText.text(rule: rule, kind: kind)
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon.imageScale(.small); configuration.title }
    }
}
