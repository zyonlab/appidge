import SwiftUI
import AppKit
import Core
import AppFeature

/// 接管状态的唯一口径:菜单栏图标、下拉面板、主窗口状态栏都读这里,不会各说各话。
/// 先看有没有授权、是不是手动停了、扩展装没装,最后才看引擎——前面没过就说"引擎正常"是误导。
@MainActor
struct TakeoverSummary {
    enum Level { case working, off, attention }
    /// 这种状态下最该做的一件事。
    enum Remedy { case manageLicense, resume, enableExtension, openSystemSettings, restart }

    let level: Level
    let title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var color: NSColor = Theme.observe
    var remedy: Remedy?

    init(_ state: AppState) {
        guard state.isLicenseActive else {
            self.init(.attention, "未授权 · 接管已停止", "激活许可证后才会启动网络接管与开放规则编辑。", remedy: .manageLicense)
            return
        }
        if TakeoverStatus.shared.isStopped {
            self.init(.off, "已停止接管，应用全部直连", remedy: .resume)
            return
        }
        self.init(extensionState: state)
    }

    private init(extensionState state: AppState) {
        switch state.extensionActivation {
        case .active where state.isXPCChannelBroken:
            self.init(.attention, "连不上网络扩展", "规则送不到扩展，活动列表也收不到连接。重启接管通常能修好。",
                      color: Theme.block, remedy: .restart)
        case .active where !state.isEngineHealthy:
            self.init(.attention, "引擎异常", "规则仍然有效，不会改成直连，所以部分应用可能连不上。", color: Theme.block, remedy: .restart)
        case .active where state.isProxyMissing:
            self.init(.attention, "没有可用代理", "按规则要走代理的连接都会断开，不会改成直连。请在「代理」页添加或选中一台。", color: Theme.block)
        case .active:
            self.init(.working, "引擎正常", color: Theme.ok)
        case .activePendingReboot:
            self.init(.working, "新版本待重启生效 · 仍在接管",
                      "已装新版本，但系统要重启电脑后才会换到它；当前仍由旧版本扩展接管流量，功能不受影响。")
        case .activating:
            self.init(.off, "扩展安装中…")
        case .inactive:
            self.init(.off, "扩展未接入", "启用网络扩展后才会接管流量。", color: Theme.muted, remedy: .enableExtension)
        case .needsApproval:
            self.init(.attention, "扩展待批准",
                      "在「登录项与扩展 → 网络扩展」里打开 appidge，就会开始接管。", remedy: .openSystemSettings)
        case .disabled:
            self.init(.attention, "扩展已停用",
                      "在「登录项与扩展 → 网络扩展」里重新打开 appidge，最多 30 秒后自动恢复。",
                      remedy: .openSystemSettings)
        case .failed(let reason):
            self.init(.attention, "扩展未安装", "\(reason)", color: Theme.block, remedy: .enableExtension)
        }
    }

    private init(
        _ level: Level, _ title: LocalizedStringKey, _ detail: LocalizedStringKey? = nil,
        color: NSColor = Theme.observe, remedy: Remedy? = nil
    ) {
        self.level = level
        self.title = title
        self.detail = detail
        self.color = color
        self.remedy = remedy
    }
}

/// 执行 ``TakeoverSummary/Remedy`` 的按钮;许可证要开窗口,所以是 View。
struct RemedyButton: View {
    let remedy: TakeoverSummary.Remedy
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title) { run() }
    }

    private var title: LocalizedStringKey {
        switch remedy {
        case .manageLicense: "输入许可证…"
        case .resume: "恢复接管"
        case .enableExtension: "启用扩展"
        case .openSystemSettings: "打开系统设置"
        case .restart: "重启接管"
        }
    }

    private func run() {
        switch remedy {
        case .manageLicense:
            openWindow(id: AppWindowID.manageLicense)
            NSApp.activate()
        case .resume: TransparentProxyController.start()
        case .enableExtension: SystemExtensionActivator.shared.activate()
        case .openSystemSettings: SystemSettingsOpener.openExtensionsPane()
        case .restart: TakeoverActions.restart()
        }
    }
}

/// 菜单栏图标:实心鸽子 = 正在接管;空心 = 没在接管;带「!」= 需要你处理。
/// 菜单栏只认单色模板图,所以靠形状区分而不是颜色。
struct MenuBarIcon: View {
    let store: Store

    var body: some View {
        let summary = TakeoverSummary(store.state)
        Image(nsImage: Self.images[summary.level] ?? NSImage())
            .accessibilityLabel(Text(verbatim: "appidge ") + Text(summary.title))
    }

    private static let images: [TakeoverSummary.Level: NSImage] = [
        .working: symbol("bird.fill"), .off: symbol("bird"), .attention: badged(symbol("bird.fill"))
    ]

    private static func symbol(_ name: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)) ?? NSImage()
        image.isTemplate = true
        return image
    }

    private static func badged(_ base: NSImage) -> NSImage {
        let mark = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold)) ?? NSImage()
        let size = NSSize(width: base.size.width + 5, height: base.size.height)
        let image = NSImage(size: size, flipped: false) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size))
            let badge = NSRect(x: size.width - mark.size.width, y: 0, width: mark.size.width, height: mark.size.height)
            // 先挖掉一圈,徽标才不会和鸽子糊在一起。
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: badge.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            mark.draw(in: badge)
            return true
        }
        image.isTemplate = true
        return image
    }
}
