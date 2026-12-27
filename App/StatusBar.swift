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
    /// 结束记录后去看这个应用的结果。
    let onShowCheck: (ProcessID) -> Void
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private var status: TakeoverSummary { TakeoverSummary(store.state) }

    var body: some View {
        HStack(spacing: 8) {
            checkIndicator
            takeoverMenu
            if TakeoverStatus.shared.isStopped {
                Button("恢复接管") { TransparentProxyController.start() }.buttonStyle(SkyButtonStyle(prominent: true, height: 24))
            }
            if store.state.isIncognito {
                separator
                BarMenu(help: "连接只显示在屏幕上，不写进磁盘") {
                    Image(systemName: "eye.slash").imageScale(.small)
                    Text("无痕")
                } items: {
                    Button("关闭无痕") { IncognitoMode.turnOff(store) }
                }
                .foregroundStyle(.theme(Theme.accent))
            }
            separator
            ProxyMenu(store: store, health: health, onManage: onManageProxies)
            Spacer(minLength: 0)
            // 窗口窄时先让出这一格。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    LiveText(store: store, alignment: .right, color: Theme.muted) { UsageText.brief($0.journal.totalUsage(in: .today)) }
                        .frame(width: 190, height: 16)
                        .help("今天经 appidge 转发的上传加下载，明细在「应用」页")
                    separator
                }
                Color.clear.frame(width: 0, height: 0)
            }
            LiveText(store: store, alignment: .right) { String(localized: "\($0.state.activeConnectionCount) 条连接") }
                .frame(width: 76, height: 16)
            separator
            LiveRate(store: store).frame(width: 144, height: 22)
            .help("当前速率：↑ 发出，↓ 收到")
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
        // 旧扩展不认识对比请求,不会回应:等一会儿就收场。
        .task(id: comparingSince) {
            guard let start = comparingSince, (try? await Task.sleep(for: .seconds(60))) != nil else { return }
            store.dispatch(.appCheckTimedOut(startedAt: start))
        }
    }

    private var comparingSince: Date? {
        store.state.appCheck.flatMap { $0.phase == .comparing ? $0.startedAt : nil }
    }

    /// 「正在记录 CrossOver 0:12 [结束]」。只在记录时出现。
    @ViewBuilder private var checkIndicator: some View {
        if let check = store.state.appCheck, check.phase == .recording {
            HStack(spacing: 6) {
                Circle().fill(.theme(Theme.block)).frame(width: 8, height: 8)
                Text("正在记录 \(store.state.processes[check.processID]?.displayName ?? check.processID.value)").lineLimit(1)
                Text(check.startedAt, style: .timer).monospacedDigit().foregroundStyle(.theme(Theme.muted))
            }
            .padding(.leading, 8)
            Button("结束") {
                store.dispatch(.finishAppCheck)
                onShowCheck(check.processID)
            }
            .buttonStyle(SkyButtonStyle(prominent: true, height: 24))
            separator
        }
    }

    private var separator: some View { Rectangle().fill(.theme(Theme.line)).frame(width: 1, height: 12) }

    private var takeoverMenu: some View {
        BarMenu(help: status.detail) {
            Circle().fill(.theme(status.color)).frame(width: 8, height: 8).pop(on: status.color)
            Text(status.title).foregroundStyle(.theme(status.level == .working ? Theme.ink : status.color))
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

/// 「现在走哪台代理」的菜单:状态栏和菜单栏面板共用。
struct ProxyMenu: View {
    var store: Store
    /// 有探测结果时顺带显示延迟;面板里不探测。
    var health: ProxyHealth?
    var arrow = "chevron.up"
    let onManage: () -> Void

    var body: some View {
        let state = store.state, kind = RoutingModeKind(state.proxyRoutingMode)
        let servers = state.orderedProxyServers
        return BarMenu(arrow: arrow) {
            Image(systemName: "arrow.triangle.branch").imageScale(.small).foregroundStyle(.theme(Theme.muted))
            if kind != .single {
                Text(verbatim: kind.name)
                Text("\(state.proxyRoutingMode.orderedServerIDs.count) 台").foregroundStyle(.theme(Theme.muted))
            } else if let active = state.activeProxyServerID.flatMap({ state.proxyServers[$0] }) {
                Text(verbatim: "\(active.host):\(active.port)")
                if let latency = health?.latencyText(active.id) {
                    Text(verbatim: latency).monospacedDigit()
                        .foregroundStyle(.theme(health?.latency[active.id] == .unreachable ? Theme.block : Theme.muted))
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
                        Text(verbatim: ["\(server.host):\(server.port)", health?.latencyText(server.id)].compactMap(\.self).joined(separator: "   "))
                    }
                }
            }
            Divider()
            Button("管理代理…", action: onManage)
        }
    }
}

/// 状态栏里的一格菜单:文字 + 小箭头,悬停浮出浅底。
private struct BarMenu<Title: View, Items: View>: View {
    var help: LocalizedStringKey?
    var arrow = "chevron.up"
    @ViewBuilder let title: () -> Title
    @ViewBuilder let items: () -> Items
    @State private var isHovering = false

    var body: some View {
        Menu(content: items) {
            HStack(spacing: 6) {
                title()
                Image(systemName: arrow).font(.system(size: 8, weight: .semibold)).foregroundStyle(.theme(Theme.muted))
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
    var activeConnectionCount: Int { connectionLog.count(where: \.isLive) }
}
