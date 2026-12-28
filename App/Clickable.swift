import SwiftUI

extension View {
    /// 能点的地方鼠标变小手;禁用时不变。
    func clickable() -> some View { modifier(Clickable()) }
}

private struct Clickable: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View { content.pointerStyle(isEnabled ? .link : nil) }
}

/// 文字在左、开关在右的一行。系统样式里点文字没有反应,所以小手只给开关。
struct SwitchRowStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.label
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch).clickable()
        }
    }
}

/// 设置窗口顶部的分页标签由系统画在工具栏里,`pointerStyle` 管不到,在 AppKit 层补上小手。
/// 只加鼠标区域,不改标签本身;系统换了实现、找不到标签时就保持箭头。
struct ToolbarTabPointer: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.attach() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        /// 标签在窗口出现后才建好,所以推到下一轮;切换分页时会再来一次,已经加过的跳过。
        func attach() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let frame = window?.contentView?.superview else { return }
                for tab in Self.tabs(in: frame) where !tab.trackingAreas.contains(where: { $0.owner === self }) {
                    let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self)
                    tab.addTrackingArea(area)
                }
            }
        }

        override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }

        private static func tabs(in view: NSView) -> [NSView] {
            if view.className.hasSuffix("ToolbarItemViewer") { return [view] }
            return view.subviews.flatMap(tabs)
        }
    }
}
