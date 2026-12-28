import SwiftUI
import AppKit

/// 启动瞬间的占位页:授权/试用状态还没从钥匙串读回来时显示(``Core/AppState/isLicensePhaseResolved``)。
/// 它存在是为了不让授权门在读完之前闪一下。整窗是一片黎明,颜色取自主窗口页头的天色,读完后淡出。
/// 鸽子扇着翅膀,底下山浪滚动。全部交给系统图层播放,应用自己不逐帧画;读完就整个移除,不留常驻动画。
struct LaunchSky: View {
    /// 至少露面这么久,不然读得太快,动画还没看清就没了。点一下可以跳过。
    static let minimumDuration = Duration.milliseconds(1600)

    @Environment(\.colorScheme) private var colorScheme
    @State private var hasLanded = Motion.isReduced

    var body: some View {
        ZStack {
            sky
            VStack(spacing: 20) {
                dove
                Text(verbatim: "Appidge").font(.system(size: 28, weight: .semibold)).kerning(0.4).foregroundStyle(.theme(Theme.ink))
            }
            .offset(y: -44)
            .opacity(hasLanded ? 1 : 0)
        }
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear { withAnimation(.easeOut(duration: 0.7)) { hasLanded = true } }
    }

    /// 图标里的那只鸽子,从左下方飞进来。
    private var dove: some View {
        DoveFlight().frame(width: DoveFlight.side, height: DoveFlight.side)
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 22, y: 16)
            // 画面上方给翅膀留了空,往回收一点,视觉才居中。
            .padding(.top, -24)
            .offset(x: hasLanded ? 0 : -60, y: hasLanded ? 0 : 44)
    }

    /// 从上到下:高空、天际、日出那一线。
    private var sky: some View {
        let isNight = colorScheme == .dark
        let colors: [UInt32] = isNight
            ? [0x0B1338, 0x1A2663, 0x4A4A8D, 0xA98AAD, 0xECC4B0]
            : [0x9FD0F0, 0xC6E5F6, 0xEAF1F6, 0xFBE6D6, 0xF9D3C0]
        let stops = zip(colors, [0, 0.34, 0.62, 0.82, 0.96]).map { Gradient.Stop(color: Self.rgb($0), location: $1) }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .overlay { if isNight { stars } }
            .overlay(alignment: .bottom) { sun.offset(x: 150, y: 400) }
            .overlay(alignment: .bottom) { hills }
    }

    /// 刚从山后露头的太阳和它的光。
    private var sun: some View {
        let isNight = colorScheme == .dark
        let glow = Self.rgb(isNight ? 0xF0A98F : 0xFFE3B8)
        return ZStack {
            Circle().fill(RadialGradient(stops: [
                .init(color: glow.opacity(isNight ? 0.6 : 0.9), location: 0.1), .init(color: glow.opacity(isNight ? 0.24 : 0.4), location: 0.42),
                .init(color: glow.opacity(isNight ? 0.06 : 0.1), location: 0.75), .init(color: glow.opacity(0), location: 1)
            ], center: .center, startRadius: 0, endRadius: 480))
            Circle().fill(Self.rgb(isNight ? 0xFFF3CF : 0xFFFDF4)).frame(width: 104, height: 104)
        }
        .frame(width: 960, height: 960)
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// 位置固定,越往下越淡。
    private var stars: some View {
        Canvas { context, size in
            for index in 0..<54 {
                let x = CGFloat(index * 137 % 997) / 997 * size.width, y = CGFloat(index * 89 % 503) / 503 * size.height * 0.62
                let side: CGFloat = index % 7 == 0 ? 2.5 : 1.5
                let alpha = (0.25 + Double(index % 3) * 0.2) * (1 - y / size.height)
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: side, height: side)), with: .color(.white.opacity(alpha)))
            }
        }
    }

    /// 与页头的流量地平线呼应的三层山浪:越近滚得越快。
    private var hills: some View {
        let colors: [UInt32] = colorScheme == .dark ? [0x5D5590, 0x2C3272, 0x10183F] : [0xC9D3EA, 0xA9BEE0, 0x86A5D2]
        return ZStack(alignment: .bottom) {
            RollingHills(heights: [0.5, 0.95, 0.55, 0.62, 0.4, 0.8], color: colors[0], secondsPerScreen: 22).frame(height: 128)
            RollingHills(heights: [0.85, 0.45, 0.8, 0.4, 0.9, 0.6], color: colors[1], secondsPerScreen: 13).frame(height: 84)
            RollingHills(heights: [0.3, 0.75, 0.35, 0.9, 0.45, 0.7], color: colors[2], secondsPerScreen: 8).frame(height: 46)
        }
    }
}

/// 扇翅膀:一张图里排着一轮 24 个姿势,系统图层只换显示哪一格。
private struct DoveFlight: NSViewRepresentable {
    static let side: CGFloat = 250

    func makeNSView(context: Context) -> DoveView { DoveView() }
    func updateNSView(_ view: DoveView, context: Context) {}

    final class DoveView: NSView {
        private static let columns = 6, rows = 4, wingbeat = 0.95
        private let dove = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            dove.contents = Self.loadSheet()
            let frames = (0..<Self.columns * Self.rows).map { index in
                // 图层坐标从下往上数,图是从上往下排的。
                CGRect(x: CGFloat(index % Self.columns) / CGFloat(Self.columns), y: 1 - CGFloat(index / Self.columns + 1) / CGFloat(Self.rows),
                       width: 1 / CGFloat(Self.columns), height: 1 / CGFloat(Self.rows))
            }
            dove.contentsRect = frames[0]
            layer?.addSublayer(dove)
            guard !Motion.isReduced else { return }

            let flap = CAKeyframeAnimation(keyPath: "contentsRect")
            flap.values = frames.map { NSValue(rect: $0) }
            flap.calculationMode = .discrete
            flap.duration = Self.wingbeat
            // 翅膀往下压时身子抬起来,收翅时落回去。
            let bob = CABasicAnimation(keyPath: "transform.translation.y")
            bob.fromValue = -5
            bob.toValue = 6
            bob.duration = Self.wingbeat / 2
            bob.autoreverses = true
            bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for (key, animation) in ["flap": flap, "bob": bob] as [String: CAAnimation] {
                animation.repeatCount = .infinity
                dove.add(animation, forKey: key)
            }
        }

        /// 解开后有 23 MB,所以不走 NSImage 的资源缓存:那样播完了也不释放。
        private static func loadSheet() -> CGImage? {
            guard let url = Bundle.main.url(forResource: "dove-flight", withExtension: "heic"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("不从 xib 创建") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dove.frame = bounds
            CATransaction.commit()
        }
    }
}

/// 一层山浪:画两遍首尾相接,匀速左移一屏再从头来,看不出接缝。
private struct RollingHills: NSViewRepresentable {
    let heights: [CGFloat]
    let color: UInt32
    let secondsPerScreen: Double

    func makeNSView(context: Context) -> HillsView { HillsView(heights: heights, secondsPerScreen: secondsPerScreen) }
    func updateNSView(_ view: HillsView, context: Context) {
        view.hills.fillColor = CGColor(
            srgbRed: CGFloat(color >> 16 & 0xFF) / 255, green: CGFloat(color >> 8 & 0xFF) / 255, blue: CGFloat(color & 0xFF) / 255, alpha: 1
        )
    }

    final class HillsView: NSView {
        let hills = CAShapeLayer()
        private let heights: [CGFloat], secondsPerScreen: Double

        init(heights: [CGFloat], secondsPerScreen: Double) {
            self.heights = heights
            self.secondsPerScreen = secondsPerScreen
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(hills)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("不从 xib 创建") }

        override func layout() {
            super.layout()
            guard bounds.width > 0, hills.path?.boundingBox.width != bounds.width * 2 else { return }
            hills.path = path()
            guard !Motion.isReduced else { return }
            let roll = CABasicAnimation(keyPath: "transform.translation.x")
            roll.toValue = -bounds.width
            roll.duration = secondsPerScreen
            roll.repeatCount = .infinity
            hills.add(roll, forKey: "roll")
        }

        private func path() -> CGPath {
            let step = bounds.width / CGFloat(heights.count), path = CGMutablePath()
            let points = (0...heights.count * 2).map { CGPoint(x: CGFloat($0) * step, y: heights[$0 % heights.count] * bounds.height) }
            path.move(to: .zero)
            path.addLine(to: points[0])
            for (from, target) in zip(points, points.dropFirst()) {
                let middle = (from.x + target.x) / 2
                path.addCurve(to: target, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: target.y))
            }
            path.addLine(to: CGPoint(x: bounds.width * 2, y: 0))
            path.closeSubpath()
            return path
        }
    }
}

extension AnyTransition {
    /// 离开时整片天空微微放大,淡出。
    @MainActor static var skyLift: AnyTransition {
        .asymmetric(insertion: .identity, removal: Motion.isReduced ? .identity : .opacity.combined(with: .scale(scale: 1.06)))
    }
}
