import SwiftUI
import AppKit
import Core
import AppFeature

/// 菜单栏图标:不用点开就知道现在怎么样。形状、底色、动静三样都不同,不只靠颜色。
/// 运行中 = 霓虹光环绕着鸽子跑;启动中 = 琥珀色光环在跑;已停止 = 灰色空心加斜杠;
/// 等你处理 = 整块琥珀色;失败 = 整块红色,刚出现时闪三下。
struct MenuBarIcon: View {
    let store: Store
    let tabSelection: MainTabSelection
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let summary = TakeoverSummary(store.state)
        Image(nsImage: Self.images[summary.level] ?? NSImage())
            .accessibilityLabel(Text(verbatim: "appidge \(summary.title)"))
            .onChange(of: ActivityNotes.takeover(store.state), initial: true) { _, note in
                if let note { ActivityNotes.record(note, in: store) }
            }
            .onChange(of: summary.level, initial: true) { _, level in
                Reminders.shared.onOpen = { [tabSelection, openWindow] app in
                    tabSelection.section = .activity
                    tabSelection.filter = app
                    openWindow(id: AppWindowID.main)
                    NSApp.activate()
                }
                MenuBarStatusItem.shared.menu = { [store, openWindow, openSettings] in
                    QuickMenu.make(store: store, openMain: { openWindow(id: AppWindowID.main) }, openSettings: { openSettings() })
                }
                MenuBarStatusItem.shared.show(level)
            }
    }

    static let size = NSSize(width: 30, height: 18)

    private static let images: [TakeoverSummary.Level: NSImage] = [
        .working: plain("bird.fill"), .starting: plain("bird"), .off: stopped(),
        .attention: filled(NSColor(srgbRed: 1, green: 0.72, blue: 0.2, alpha: 1), ink: .black),
        .failed: filled(NSColor(srgbRed: 0.93, green: 0.18, blue: 0.27, alpha: 1), ink: .white)
    ]

    /// 单色模板图,随菜单栏深浅自动变色;光环由 ``MenuBarStatusItem`` 叠上去。
    private static func plain(_ name: String) -> NSImage {
        let image = draw { draw(name, .black, centerX: 15, pointSize: 11.5) }
        image.isTemplate = true
        return image
    }

    private static func stopped() -> NSImage {
        let image = draw {
            draw("bird", .black.withAlphaComponent(0.55), centerX: 15, pointSize: 11.5)
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 7.5, y: 2))
            slash.line(to: NSPoint(x: 22.5, y: 16))
            slash.lineCapStyle = .round
            // 先擦出一道缝,斜杠才不会和鸽子糊在一起。
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            slash.lineWidth = 4
            slash.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.withAlphaComponent(0.8).setStroke()
            slash.lineWidth = 1.6
            slash.stroke()
        }
        image.isTemplate = true
        return image
    }

    private static func filled(_ color: NSColor, ink: NSColor) -> NSImage {
        draw {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 6, yRadius: 6).fill()
            draw("bird.fill", ink, centerX: 11.5, pointSize: 10.5)
            draw("exclamationmark", ink, centerX: 23.5, pointSize: 10.5)
        }
    }

    private static func draw(_ body: @escaping () -> Void) -> NSImage {
        NSImage(size: size, flipped: false) { _ in
            body()
            return true
        }
    }

    private static func draw(_ name: String, _ color: NSColor, centerX: CGFloat, pointSize: CGFloat) {
        let style = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold).applying(.init(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return }
        symbol.draw(in: NSRect(
            x: centerX - symbol.size.width / 2, y: (size.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height
        ))
    }
}

/// 给系统的菜单栏按钮叠一层光环,并接上右键菜单。
///
/// 光环是全应用唯一的常驻动画,所以做成一格一格跳的跑马灯(每秒 10 格),整段交给系统合成:
/// 实测应用自身 CPU 为 0,比平滑旋转省。低电量模式或「减弱动态效果」时停住不转,颜色照样认得出。
@MainActor
final class MenuBarStatusItem {
    static let shared = MenuBarStatusItem()
    var menu: (() -> NSMenu)?

    private let ring = RingView(frame: NSRect(origin: .zero, size: MenuBarIcon.size))
    private var level = TakeoverSummary.Level.off
    private var clickMonitor: Any?

    private init() {
        for (center, name) in [
            (NotificationCenter.default, Notification.Name.NSProcessInfoPowerStateDidChange),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MenuBarStatusItem.shared.refresh() }
            }
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            MainActor.assumeIsolated { MenuBarStatusItem.shared.opensMenu(for: event) } ? nil : event
        }
    }

    func show(_ level: TakeoverSummary.Level) {
        self.level = level
        // 图标刚建时按钮可能还没进窗口,隔一会儿再找,最多找 5 秒。
        Task {
            for _ in 0..<20 where !attach() { try? await Task.sleep(for: .milliseconds(250)) }
            refresh()
        }
    }

    private var button: NSStatusBarButton? {
        NSApp.windows.lazy.compactMap { $0.contentView.flatMap(Self.findButton) }.first
    }

    private static func findButton(in view: NSView) -> NSStatusBarButton? {
        (view as? NSStatusBarButton) ?? view.subviews.lazy.compactMap(findButton).first
    }

    @discardableResult private func attach() -> Bool {
        guard let button else { return false }
        if ring.superview !== button { button.addSubview(ring) }
        ring.setFrameOrigin(NSPoint(x: (button.bounds.width - ring.frame.width) / 2, y: (button.bounds.height - ring.frame.height) / 2))
        ring.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        return true
    }

    private func refresh() { ring.show(level, isMoving: !Motion.isReduced && !ProcessInfo.processInfo.isLowPowerModeEnabled) }

    // MARK: 右键菜单

    /// 右键或按住 Control 点图标 → 快捷菜单;左键照旧打开面板。
    private func opensMenu(for event: NSEvent) -> Bool {
        guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
              let button, event.window === button.window, let menu = menu?() else { return false }
        button.highlight(true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 5 : -5), in: button)
        button.highlight(false)
        return true
    }
}

/// 绕着图标走的一圈光。
private final class RingView: NSView {
    private static let steps = 24
    private let colors = CAGradientLayer()
    private var shown: (level: TakeoverSummary.Level, isMoving: Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let holder = CALayer(), outline = CAShapeLayer()
        holder.frame = bounds
        outline.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 8, cornerHeight: 8, transform: nil)
        outline.fillColor = nil
        outline.strokeColor = .white
        outline.lineWidth = 2
        colors.type = .conic
        colors.startPoint = CGPoint(x: 0.5, y: 0.5)
        colors.endPoint = CGPoint(x: 0.5, y: 0)
        // 正方形且盖得住对角线,转到哪个角度都不露边。
        let side = ceil(hypot(bounds.width, bounds.height))
        colors.frame = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        holder.addSublayer(colors)
        holder.mask = outline
        layer?.addSublayer(holder)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 点击要落到下面的系统按钮上。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ level: TakeoverSummary.Level, isMoving: Bool) {
        guard shown?.level != level || shown?.isMoving != isMoving else { return }
        let isNew = shown?.level != level
        shown = (level, isMoving)
        colors.removeAnimation(forKey: "run")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        colors.isHidden = level != .working && level != .starting
        colors.colors = (level == .starting ? Self.amber : Self.neon).map(\.cgColor)
        CATransaction.commit()
        if !colors.isHidden, isMoving { run() }
        if level == .failed, isNew, isMoving { blink() }
    }

    /// 青 → 蓝 → 紫,尾巴渐隐;不用红色,红色只表示失败。
    private static let neon: [NSColor] = [
        .init(srgbRed: 0.25, green: 1, blue: 0.78, alpha: 1), .init(srgbRed: 0.1, green: 0.72, blue: 1, alpha: 1),
        .init(srgbRed: 0.45, green: 0.4, blue: 1, alpha: 1), .init(srgbRed: 0.85, green: 0.35, blue: 1, alpha: 1),
        .init(srgbRed: 0.85, green: 0.35, blue: 1, alpha: 0.15), .init(srgbRed: 0.25, green: 1, blue: 0.78, alpha: 1)
    ]
    private static let amber: [NSColor] = [
        .init(srgbRed: 1, green: 0.72, blue: 0.2, alpha: 1), .init(srgbRed: 1, green: 0.72, blue: 0.2, alpha: 0.1),
        .init(srgbRed: 1, green: 0.72, blue: 0.2, alpha: 0.1), .init(srgbRed: 1, green: 0.72, blue: 0.2, alpha: 1)
    ]

    private func run() {
        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = (0..<Self.steps).map { -Double($0) / Double(Self.steps) * 2 * .pi }
        turn.keyTimes = (0...Self.steps).map { NSNumber(value: Double($0) / Double(Self.steps)) }
        turn.calculationMode = .discrete
        turn.duration = 2.4
        turn.repeatCount = .infinity
        // 切换空间、窗口暂时移出时系统会清掉动画,要求保留。
        turn.isRemovedOnCompletion = false
        colors.add(turn, forKey: "run")
    }

    private func blink() {
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 0.15, 1]
        blink.duration = 0.4
        blink.repeatCount = 3
        superview?.layer?.add(blink, forKey: "blink")
    }
}

/// 右键菜单栏图标:最常用的几件事,不用等面板。
@MainActor
enum QuickMenu {
    static func make(store: Store, openMain: @escaping () -> Void, openSettings: @escaping () -> Void) -> NSMenu {
        let summary = TakeoverSummary(store.state), menu = NSMenu()
        menu.addItem(.sectionHeader(title: summary.title))
        if TakeoverStatus.shared.isStopped {
            menu.addItem(ActionMenuItem(String(localized: "恢复接管"), symbol: "play.fill", color: Theme.ok) { TransparentProxyController.start() })
        } else if summary.canStop {
            menu.addItem(ActionMenuItem(String(localized: "停止接管"), symbol: "stop.fill", color: Theme.block) { TransparentProxyController.stop() })
        }
        let restart = ActionMenuItem(String(localized: "重启接管"), symbol: "arrow.clockwise") { TakeoverActions.restart() }
        menu.addItem(restart)
        if store.state.isLicenseActive, let proxies = proxies(store) { menu.addItem(proxies) }
        if !store.state.isLicenseActive { menu.removeItem(restart) }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "打开主窗口"), symbol: "macwindow") { openMain(); NSApp.activate() })
        menu.addItem(ActionMenuItem(String(localized: "设置…"), symbol: "gearshape") { openSettings(); NSApp.activate() })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "退出 Appidge"), symbol: "power") { NSApp.terminate(nil) })
        return menu
    }

    private static func proxies(_ store: Store) -> NSMenuItem? {
        let state = store.state, servers = state.orderedProxyServers
        guard !servers.isEmpty else { return nil }
        let isSingle = RoutingModeKind(state.proxyRoutingMode) == .single, choices = NSMenu()
        for server in servers {
            choices.addItem(ActionMenuItem("\(server.host):\(server.port)", isOn: isSingle && state.activeProxyServerID == server.id) {
                if !isSingle { store.dispatch(.setProxyRoutingMode(.single)) }
                store.dispatch(.setActiveProxyServer(server.id))
            })
        }
        let item = NSMenuItem(title: String(localized: "代理"), action: nil, keyEquivalent: "")
        item.image = ActionMenuItem.icon(RouteText.symbol(.proxied), Theme.proxy)
        item.submenu = choices
        return item
    }
}
