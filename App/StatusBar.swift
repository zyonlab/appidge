import SwiftUI
import Core
import AppFeature

/// 主窗口底部状态栏:接管状态 · 代理 · 连接数 · 速率 · 试用。每一格都是菜单,就地能处理。
/// 实时数字用 ``LiveText`` 自己重绘,不让整条状态栏重算。
/// ⚠️ 状态灯**不做**常驻动画:SF Symbol 连续动画曾让 app 常驻 100%+ CPU。状态靠颜色 + 文案表达。
struct StatusBar: View {
    var store: Store
    var health: ProxyHealth
    /// 切到代理页。
    let onManageProxies: () -> Void
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// 状态栏那一格的呈现要素。`emphasized` = 是否给文字上色(否则用 primary)。
    private struct StatusInfo {
        let color: NSColor
        let text: LocalizedStringKey
        let emphasized: Bool
        let tooltip: LocalizedStringKey?
    }

    /// 状态先看扩展装没装(没装/待批准/失败都得先说清,否则"正在接管"会误导);装上了再看引擎健康度。
    private var status: StatusInfo {
        if TakeoverStatus.shared.isStopped {
            return StatusInfo(color: Theme.observe, text: "已停止接管，应用全部直连", emphasized: true, tooltip: nil)
        }
        switch store.state.extensionActivation {
        case .activePendingReboot:
            // 如实告知：接管在跑，但跑的是旧版本扩展，新版本要重启电脑才生效。
            return StatusInfo(color: Theme.observe, text: "新版本待重启生效 · 仍在接管", emphasized: true,
                              tooltip: "已装新版本，但系统要重启电脑后才会换到它；当前仍由旧版本扩展接管流量，功能不受影响。")
        case .active:
            return store.state.isEngineHealthy
                ? StatusInfo(color: Theme.ok, text: "引擎正常", emphasized: false, tooltip: nil)
                : StatusInfo(color: Theme.block, text: "引擎异常 · 已回退直连", emphasized: true, tooltip: nil)
        case .inactive:
            return StatusInfo(color: Theme.muted, text: "扩展未接入", emphasized: true,
                              tooltip: "系统扩展还没装上/批准——去设置里点「启用」并在系统设置里允许后,才会接管流量。")
        case .activating:
            return StatusInfo(color: Theme.observe, text: "扩展安装中…", emphasized: false, tooltip: nil)
        case .needsApproval:
            return StatusInfo(color: Theme.observe, text: "扩展待批准 · 系统设置里点允许", emphasized: true,
                              tooltip: "打开「系统设置 → 隐私与安全性」,点「允许」加载 appidge 的系统扩展。")
        case .disabled:
            return StatusInfo(color: Theme.observe, text: "扩展已停用 · 系统设置里开启", emphasized: true,
                              tooltip: "appidge 的网络扩展在「系统设置 → 通用 → 登录项与扩展」里被停用了,重新打开后即恢复接管(最多 30 秒自动重连,无需重启 app)。")
        case .failed(let reason):
            return StatusInfo(color: Theme.block, text: "扩展未安装", emphasized: true, tooltip: "\(reason)")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            takeoverMenu
            if TakeoverStatus.shared.isStopped {
                Button("恢复接管") { TransparentProxyController.start() }.buttonStyle(SkyButtonStyle(prominent: true, height: 24))
            }
            separator
            proxyMenu
            Spacer(minLength: 0)
            LiveText(store: store, alignment: .right) { String(localized: "\($0.state.activeConnectionCount) 条连接") }
                .frame(width: 96, height: 16)
            separator
            LiveText(store: store, alignment: .right, color: Theme.muted) {
                let rate = $0.state.trafficRate
                return "↑ \(TrafficFormat.rate(rate.up))   ↓ \(TrafficFormat.rate(rate.down))"
            }
            .frame(width: 190, height: 16)
            .help("当前速率")
            // 到期时主窗口走授权门,本状态栏不构建。
            if case .trial(let days) = TrialState.from(store.state.licensePhase) {
                separator
                trialMenu(days)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(.theme(Theme.bar))
        .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    private var separator: some View { Rectangle().fill(.theme(Theme.line)).frame(width: 1, height: 12) }

    private var takeoverMenu: some View {
        BarMenu(help: status.tooltip) {
            Circle().fill(.theme(status.color)).frame(width: 8, height: 8)
            Text(status.text).foregroundStyle(.theme(status.emphasized ? status.color : Theme.ink))
        } items: {
            if TakeoverStatus.shared.isStopped {
                Button("恢复接管") { TransparentProxyController.start() }
            } else {
                Button("重启接管") { TakeoverActions.restart() }
                Button("停止接管") { TransparentProxyController.stop() }
            }
            Divider()
            if !store.state.extensionActivation.isRunning {
                Button("打开系统设置") { SystemSettingsOpener.openExtensionsPane() }
            }
            Button("打开诊断…") { SettingsPage.diagnostics.select(); openSettings() }
        }
    }

    private var proxyMenu: some View {
        let state = store.state, kind = RoutingModeKind(state.proxyRoutingMode)
        let servers = state.orderedProxyServers
        return BarMenu {
            Image(systemName: "arrow.triangle.branch").imageScale(.small).foregroundStyle(.theme(Theme.muted))
            if kind != .single {
                Text(verbatim: kind.name)
                Text("\(state.proxyRoutingMode.orderedServerIDs.count) 台").foregroundStyle(.theme(Theme.muted))
            } else if let active = state.activeProxyServerID.flatMap({ state.proxyServers[$0] }) {
                Text(verbatim: "\(active.host):\(active.port)")
                if let latency = health.latencyText(active.id) {
                    Text(verbatim: latency).monospacedDigit()
                        .foregroundStyle(.theme(health.latency[active.id] == .unreachable ? Theme.block : Theme.muted))
                }
            } else {
                Text("没有代理")
            }
        } items: {
            Section(kind == .single ? "没有指定代理的规则走它" : "选一台会切回单台") {
                ForEach(servers) { server in
                    Button {
                        if kind != .single { store.dispatch(.setProxyRoutingMode(.single)) }
                        store.dispatch(.setActiveProxyServer(server.id))
                    } label: {
                        if kind == .single, state.activeProxyServerID == server.id { Image(systemName: "checkmark") }
                        Text(verbatim: ["\(server.host):\(server.port)", health.latencyText(server.id)].compactMap(\.self).joined(separator: "   "))
                    }
                }
            }
            Divider()
            Button("管理代理…", action: onManageProxies)
        }
    }

    private func trialMenu(_ days: Int) -> some View {
        BarMenu {
            Text("试用剩 \(days) 天")
        } items: {
            if !LicenseBuildConfig.checkoutURL.isEmpty {
                Button("购买许可证") {
                    store.dispatch(.licensePurchaseRequested(checkoutURL: LicenseBuildConfig.checkoutURL))
                }
            }
            Button("输入许可证…") { openWindow(id: AppWindowID.manageLicense) }
        }
    }
}

/// 状态栏里的一格菜单:文字 + 小箭头,悬停浮出浅底。
private struct BarMenu<Title: View, Items: View>: View {
    var help: LocalizedStringKey?
    @ViewBuilder let title: () -> Title
    @ViewBuilder let items: () -> Items
    @State private var isHovering = false

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 6) {
                title()
                Image(systemName: "chevron.up").font(.system(size: 8, weight: .semibold)).foregroundStyle(.theme(Theme.muted))
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(isHovering ? .theme(Theme.field) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .help(help ?? "")
    }
}

/// 接管的恢复动作。
@MainActor
enum TakeoverActions {
    /// activate 幂等重提交:覆盖「升级替换悬挂」(激活请求从未提交,旧扩展监听旧版本号 mach 名),
    /// 只重启会话修不了那种断法。
    static func restart() {
        SystemExtensionActivator.shared.activate()
        TransparentProxyController.restart()
    }
}

extension AppState {
    var activeConnectionCount: Int { connectionLog.count { $0.phase == .opened } }
    var trafficTotals: (up: Int64, down: Int64) { TrafficStatsAggregator.totals(Array(processes.values)) }
    var trafficRate: (up: Double, down: Double) {
        processes.values.reduce(into: (0, 0)) { total, process in
            total.0 += process.rateUpPerSec
            total.1 += process.rateDownPerSec
        }
    }
}
