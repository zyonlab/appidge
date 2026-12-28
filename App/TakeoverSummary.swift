import SwiftUI
import AppKit
import Core
import AppFeature

/// 接管状态的唯一口径:菜单栏图标、下拉面板、主窗口状态栏都读这里,不会各说各话。
/// 先看有没有授权、是不是手动停了、扩展装没装,最后才看引擎——前面没过就说"引擎正常"是误导。
@MainActor
struct TakeoverSummary {
    /// `attention` = 等用户处理;`failed` = 坏了,连接可能受影响。
    enum Level { case working, starting, off, attention, failed }
    /// 这种状态下最该做的一件事。
    enum Remedy { case manageLicense, resume, enableExtension, moveToApplications, openSystemSettings, restart }

    let level: Level
    /// 已经是当前语言的文字,SwiftUI 和 AppKit 菜单都能用。
    let title: String
    var detail: LocalizedStringKey?
    var color: NSColor = Theme.observe
    var remedy: Remedy?

    /// 正在接管、又没有更该先做的事:给出「停止接管」。代理断了时尤其需要,停了才能恢复上网。
    var canStop: Bool { remedy == nil && (level == .working || level == .failed || level == .attention) }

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
            self.init(.failed, "连不上网络扩展", "规则送不到扩展，活动列表也收不到连接。重启接管通常能修好。",
                      color: Theme.block, remedy: .restart)
        case .active where !state.isEngineHealthy:
            self.init(.failed, "引擎异常", "规则仍然有效，不会改成直连，所以部分应用可能连不上。", color: Theme.block, remedy: .restart)
        case .active where state.isProxyMissing:
            self.init(.failed, "没有可用代理", "按规则要走代理的连接都会断开，不会改成直连。请在「代理」页添加或选中一台。", color: Theme.block)
        case .active:
            self.init(proxy: ProxyWatcher.shared.verdict)
        case .activePendingReboot:
            self.init(.working, "新版本待重启生效 · 仍在接管",
                      "已装新版本，但系统要重启电脑后才会换到它；当前仍由旧版本扩展接管流量，功能不受影响。")
        case .activating:
            self.init(.starting, "扩展安装中…")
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
            self.init(failure: reason)
        }
    }

    private init(proxy verdict: ProxyWatch.Verdict) {
        switch verdict {
        case .working:
            self.init(.working, "引擎正常", color: Theme.ok)
        case .down(let servers):
            let address = servers.map { "\($0.host):\($0.port)" }.joined(separator: "、")
            self.init(.failed, "代理连不上", "\(address) 没有回应。走代理的连接都会断开，不会改成直连。代理恢复后这里会自动变回正常。", color: Theme.block)
        case .noWayOut:
            self.init(.attention, "代理没有回应", "代理连得上，但最近经它出去的连接都没有收到回应，可能是它的节点断了。")
        }
    }

    private init(failure reason: String) {
        if AppRelocation.isNeeded {
            self.init(.failed, "扩展装不上", "系统只允许「应用程序」文件夹里的应用安装网络扩展。在这里打开，无法接管流量。",
                      color: Theme.block, remedy: .moveToApplications)
        } else {
            self.init(.failed, "扩展未安装", "\(reason)", color: Theme.block, remedy: .enableExtension)
        }
    }

    private init(
        _ level: Level, _ title: String.LocalizationValue, _ detail: LocalizedStringKey? = nil,
        color: NSColor = Theme.observe, remedy: Remedy? = nil
    ) {
        self.level = level
        self.title = String(localized: title)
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
        Button(title) { run() }.clickable()
    }

    private var title: LocalizedStringKey {
        switch remedy {
        case .manageLicense: "输入许可证…"
        case .resume: "恢复接管"
        case .enableExtension: "启用扩展"
        case .moveToApplications: "移到应用程序"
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
        case .moveToApplications: AppRelocation.run()
        case .openSystemSettings: SystemSettingsOpener.openExtensionsPane()
        case .restart: TakeoverActions.restart()
        }
    }
}
