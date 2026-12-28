import SwiftUI
import AppKit

/// 全部交互动效。三条规矩,为了不占资源:
/// 1. 只由用户的操作触发;例外是速率(``RateBar`` 与状态栏数字),跟着每次刷新动一下;
/// 2. 播一次就停,没有循环,静止时零开销;
/// 3. 只动位移 / 缩放 / 透明度,不逐帧改布局(抽屉滑动时上面的表只在滑完后改一次高度)。
/// 系统打开「减弱动态效果」时全部关闭。
@MainActor
enum Motion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// 按下与松开。
    static var press: Animation? { isReduced ? nil : .spring(duration: 0.2, bounce: 0.45) }
    /// 选中块滑过去。
    static var slide: Animation? { isReduced ? nil : .spring(duration: 0.28, bounce: 0.22) }
    /// 东西弹出来。
    static var pop: Animation? { isReduced ? nil : .spring(duration: 0.34, bounce: 0.4) }

    /// 触控板轻轻一震:切换、拨开关时用。没有触控板或用户关了触感时系统自动忽略。
    static func tap() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default) }
}

extension View {
    /// 按下缩一点,松开弹回。
    func pressable(_ isPressed: Bool, scale: CGFloat = 0.95) -> some View {
        animation(Motion.press) { $0.scaleEffect(isPressed ? scale : 1) }
    }

    /// `value` 变一次就弹一下。
    func pop<Value: Equatable>(on value: Value) -> some View {
        phaseAnimator([1, 1.45, 1], trigger: value) { $0.scaleEffect(Motion.isReduced ? 1 : $1) } animation: { _ in .spring(duration: 0.18) }
    }
}

extension NSView {
    /// 换页时内容轻轻浮上来。交给系统合成,不触发重绘。
    func floatIn(delay: TimeInterval = 0) {
        guard !Motion.isReduced, let layer else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = layer.isGeometryFlipped || isFlipped ? 8 : -8
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        let group = CAAnimationGroup()
        group.animations = [rise, fade]
        group.duration = 0.2
        if delay > 0 { (group.beginTime, group.fillMode) = (layer.convertTime(CACurrentMediaTime(), from: nil) + delay, .backwards) }
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // 固定的键:连点时替换上一段,不会叠起来。
        layer.add(group, forKey: "floatIn")
    }

    /// 点中的格子弹一下。
    func bump() {
        guard !Motion.isReduced, let layer else { return }
        let scale = CAKeyframeAnimation(keyPath: "transform")
        let middle = CGPoint(x: min(bounds.midX, 40), y: bounds.midY)
        scale.values = [1, 0.9, 1.05, 1].map { (factor: CGFloat) in
            var transform = CATransform3DMakeTranslation(middle.x, middle.y, 0)
            transform = CATransform3DScale(transform, factor, factor, 1)
            return CATransform3DTranslate(transform, -middle.x, -middle.y, 0)
        }
        scale.keyTimes = [0, 0.3, 0.7, 1]
        scale.duration = 0.26
        layer.add(scale, forKey: "bump")
    }
}

/// 开关滑块、状态栏数字这类要重画的小动画:只重画这一个视图,到头就停掉。
@MainActor
final class Slide {
    private let duration: TimeInterval
    private let framesPerSecond: Float?
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    /// 0 = 刚起步,1 = 到位。
    private(set) var progress: CGFloat = 1

    init(_ view: NSView, duration: TimeInterval = 0.18, framesPerSecond: Float? = nil) {
        self.view = view
        self.duration = duration
        self.framesPerSecond = framesPerSecond
    }

    func run() {
        stop()
        guard !Motion.isReduced, let view, view.window != nil else { return }
        progress = 0
        start = CACurrentMediaTime()
        link = view.displayLink(target: self, selector: #selector(step))
        if let rate = framesPerSecond { link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate) }
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
        progress = 1
    }

    @objc private func step(_ link: CADisplayLink) {
        let time = min(1, (CACurrentMediaTime() - start) / duration)
        progress = 1 - pow(1 - time, 3)
        if time >= 1 { stop() }
        view?.needsDisplay = true
    }
}
