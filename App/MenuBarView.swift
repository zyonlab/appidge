import SwiftUI
import Core
import AppFeature
import Sparkle

/// 菜单栏下拉面板:现在在不在接管、走哪台代理、谁在往外发。只读 state、只 dispatch。
/// 面板收起时 ``LiveScope`` 与天空都不刷新。
struct MenuBarView: View {
    var store: Store
    /// 与主窗口共享的分段与过滤词:点一个应用,主窗口就只看它的连接。
    var tabSelection: MainTabSelection
    /// 「检查更新…」手动触发一次;自动检查由 Sparkle 按计划进行。
    var updater: SPUUpdater
    var agent: AgentCenter
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            SkyHeader(store: store, isCompact: true, level: TakeoverSummary(store.state).level).frame(height: 62)
            status
            line
            proxyRow
            line
            incognitoRow
            line
            if agent.pending != nil {
                Button { show(tabSelection.section) } label: {
                    Label("AI 助手建议加一条规则，点这里查看", systemImage: "sparkles").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(PanelRowStyle()).foregroundStyle(.theme(Theme.accent)).padding(.vertical, 3)
                line
            }
            LiveScope(store: store) { traffic }
            line
            footer
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .background(.theme(Theme.ground))
        .frame(width: 320)
        .onAppear { ProxyWatcher.shared.check() }
    }

    private var line: some View { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }

    // MARK: 状态

    private var status: some View {
        let summary = TakeoverSummary(store.state)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(.theme(summary.color)).frame(width: 9, height: 9)
                Text(summary.title).fontWeight(.semibold)
                Spacer(minLength: 8)
                if let remedy = summary.remedy {
                    RemedyButton(remedy: remedy).buttonStyle(SkyButtonStyle(prominent: true, height: 24)).fixedSize()
                } else if summary.canStop {
                    Button("停止接管") { TransparentProxyController.stop() }
                        .buttonStyle(SkyButtonStyle(height: 24))
                        .help("所有应用立刻恢复直连")
                }
            }
            if let detail = summary.detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: 代理

    private var proxyRow: some View {
        HStack(spacing: 8) {
            Text("代理").foregroundStyle(.theme(Theme.muted))
            Spacer(minLength: 8)
            if store.state.proxyServers.isEmpty {
                Button("添加代理…") { show(.proxies) }.buttonStyle(SkyButtonStyle(height: 24))
            } else {
                ProxyMenu(store: store, arrow: "chevron.down") { show(.proxies) }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 38)
        .disabled(!store.state.isLicenseActive)
    }

    // MARK: 无痕

    private var incognitoRow: some View {
        Toggle(isOn: IncognitoMode.binding(store)) {
            HStack(spacing: 6) {
                Image(systemName: "eye.slash").foregroundStyle(.theme(store.state.isIncognito ? Theme.accent : Theme.muted))
                Text("无痕").foregroundStyle(.theme(store.state.isIncognito ? Theme.ink : Theme.muted))
                Spacer(minLength: 8)
            }
        }
        .toggleStyle(SwitchRowStyle()).controlSize(.mini).tint(.theme(Theme.accentFill))
        .padding(.horizontal, 14)
        .frame(height: 34)
        .help("连接只显示在屏幕上，不写进磁盘")
    }

    // MARK: 流量

    /// 数字逐位滚到新值。
    private func rateText(_ arrow: String, _ value: Double, _ color: NSColor) -> some View {
        let text = TrafficFormat.rate(value)
        return HStack(spacing: 4) {
            Text(verbatim: arrow).foregroundStyle(.theme(color))
            Text(verbatim: text).contentTransition(.numericText(value: value)).animation(Motion.slide, value: text)
        }
        // 固定宽度:数字变短时旁边的箭头不跟着滑,不会和退场的旧数字叠住。
        .frame(width: 76, alignment: .leading)
    }

    private var traffic: some View {
        let rate = store.totalRate
        let today = store.journal.usageByApp(in: .today)
        let top = store.state.processes.values.compactMap { process in
            today[process.id].flatMap { $0.all.up > 0 ? (process: process, sent: $0.all.up) : nil }
        }
        .sorted { ($0.sent, $0.process.id.value) > ($1.sent, $1.process.id.value) }.prefix(5)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                rateText("↑", rate.up, Theme.observe)
                rateText("↓", rate.down, Theme.accent)
                Spacer(minLength: 0)
                Text("\(store.state.activeConnectionCount) 条连接").foregroundStyle(.theme(Theme.muted))
            }
            .monospacedDigit()
            .padding(.horizontal, 14)
            .frame(height: 36)
            UsageGrid(store.journal.totalUsage(in: .today), title: UsageText.title(.today)).padding(.horizontal, 14).padding(.bottom, 12)
            Text(store.state.isIncognito ? "今天发送最多的应用（无痕前）" : "今天发送最多的应用")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.theme(Theme.muted))
                .padding(.horizontal, 14).padding(.bottom, 4)
            if top.isEmpty {
                Text("暂无流量").foregroundStyle(.theme(Theme.muted)).padding(.horizontal, 14).frame(height: 28)
            }
            ForEach(top, id: \.process.id) { item in
                Button { show(.activity, filter: item.process.displayName) } label: { row(item.process, sent: item.sent) }.buttonStyle(PanelRowStyle())
            }
            if let event = store.journal.events.first {
                Button { show(.activity) } label: { eventRow(event) }.buttonStyle(PanelRowStyle()).padding(.top, 4)
            }
        }
        .padding(.bottom, 8)
    }

    private func row(_ process: MonitoredProcess, sent: Int64) -> some View {
        HStack(spacing: 8) {
            AppIconView(path: process.executablePath, side: 18)
            Text(verbatim: process.displayName).lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: "↑ \(TrafficFormat.bytes(sent))").monospacedDigit().foregroundStyle(.theme(Theme.muted))
        }
        .help("在活动里只看它的连接")
    }

    /// 最近一件值得知道的事:新应用联网、被拦截、往一处发了很多。
    private func eventRow(_ event: JournalEvent) -> some View {
        let text = EventText.line(event, store.state, showsTime: false).plainText
        return HStack(spacing: 8) {
            Image(systemName: EventText.isNotable(event) ? "exclamationmark.triangle" : "clock")
                .foregroundStyle(.theme(EventText.isNotable(event) ? Theme.observe : Theme.muted)).frame(width: 18)
            Text(verbatim: text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(verbatim: EventText.time(event.date)).foregroundStyle(.theme(Theme.muted))
        }
        .font(.system(size: 12))
        .help(text)
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 4) {
            Button("打开主窗口") { show(tabSelection.section) }.buttonStyle(SkyButtonStyle(height: 26))
            Spacer(minLength: 0)
            Button { openSettings(); NSApp.activate() } label: { Label("设置…", systemImage: "gearshape") }
                .buttonStyle(SkyIconButtonStyle()).help("设置…").keyboardShortcut(",")
            Menu {
                Button("重启接管") { TakeoverActions.restart() }.disabled(!store.state.isLicenseActive)
                Button("紧急恢复直连（重置接管）") { TransparentProxyController.reset() }
                Divider()
                Button("检查更新…") { updater.checkForUpdates() }
                Button("关于 Appidge…") { openWindow(id: AppWindowID.about); NSApp.activate() }
                Divider()
                Button("退出 Appidge") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Label("更多", systemImage: "ellipsis.circle")
            }
            .menuStyle(.button).buttonStyle(SkyIconButtonStyle()).menuIndicator(.hidden).help("更多")
        }
        .padding(.horizontal, 10)
        .frame(height: 42)
        .background(.theme(Theme.bar))
    }

    /// 先切分段再前置主窗口;菜单栏应用常不在前台,要主动激活。
    private func show(_ tab: MainWindow.MainTab, filter: String? = nil) {
        tabSelection.section = tab
        if let filter { tabSelection.filter = filter }
        openWindow(id: AppWindowID.main)
        NSApp.activate()
    }
}

/// 面板里可点的一行,悬停浮出浅底。
private struct PanelRowStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(isHovering ? .theme(Theme.field) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .padding(.horizontal, 6)
            .onHover { isHovering = $0 }
            .clickable()
    }
}
