import SwiftUI
import Core
import AppFeature

/// 主窗口:天空页头(分段 活动 · 应用 · 规则 · 代理)+ 当前分段 + 底部状态栏。
/// 「活动」是连接表 + 底部事件日志,选中一条时右侧滑出详情、可就地建规则。档案与设置在右上角。
struct MainWindow: View {
    var store: Store
    var agent: AgentCenter
    var profiles: ProfilesModel
    /// 选中的顶层分段提升为跨窗口共享状态(见 MainTabSelection):菜单栏「打开入口」也改它,
    /// 所以主窗口在(可能已开着的)时也会跟着切 tab。`@Bindable` 让 Picker 能双向绑定其属性。
    @Bindable var tabSelection: MainTabSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 试用细横幅点按时打开「管理许可证」窗口。
    @Environment(\.openWindow) private var openWindow

    @State private var selection: Set<ConnectionLogEntry.ID> = []
    /// 「应用」页选中的应用,决定右侧抽屉。
    @State private var selectedApp: ProcessID?
    /// 详情抽屉默认收起——它是覆盖式的,盖住表右侧;需要时用工具栏「详情」或选中连接后打开。
    @State private var showInspector = false
    @State private var health = ProxyHealth()
    @State private var showingClearConfirmation = false
    @State private var showingProfiles = false
    @State private var showingExtensionGuide = false
    /// 每次打开应用只自动弹一次,关掉后靠横幅再打开。
    @State private var hasOfferedExtensionGuide: Bool
    /// A rule started from an event, waiting to be confirmed.
    @State private var ruleDraft: ProxyMatchRule?
    /// 连接表只看活动连接(对齐 Proxifier:上表活跃、历史沉底)。默认关(全部可见)。
    @State private var showActiveOnly = false
    @Namespace private var tabNamespace

    /// `hasSeenExtensionSteps`:刚在首次引导里看过同样的步骤,这次就不再自动弹。
    init(store: Store, agent: AgentCenter, profiles: ProfilesModel, tabSelection: MainTabSelection, hasSeenExtensionSteps: Bool = false) {
        self.store = store
        self.agent = agent
        self.profiles = profiles
        self.tabSelection = tabSelection
        _hasOfferedExtensionGuide = State(initialValue: hasSeenExtensionSteps)
    }

    var body: some View {
        VStack(spacing: 0) {
            SkyHeader(store: store, level: TakeoverSummary(store.state).level).frame(height: SkyHeader.height)
            banner
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            StatusBar(store: store, health: health, onManageProxies: showProxies) { processID in
                selectedApp = processID
                tabSelection.section = .apps
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .tint(.theme(Theme.accentFill))
        .background(.theme(Theme.ground))
        // 天空铺到窗口最顶,标题与分段是真正的系统工具栏,浮在天空上。
        .ignoresSafeArea(.container, edges: .top)
        .navigationTitle(tabSelection.section.windowTitle)
        .toolbar { mainToolbar }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .confirmationDialog(
            "清除全部连接记录？", isPresented: $showingClearConfirmation, titleVisibility: .visible
        ) {
            Button("清除", role: .destructive) { store.dispatch(.clearConnectionLog) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空「活动」页显示的连接记录，不影响已生效的规则或累计流量统计。")
        }
        .frame(minWidth: 900, minHeight: 520)
        .sheet(isPresented: $showingProfiles) { ProfilesPaneView(model: profiles) { showingProfiles = false } }
        .sheet(item: $ruleDraft) { MatchRuleSheet(store: store, editing: nil, draft: $0) }
        .sheet(isPresented: $showingExtensionGuide) { ExtensionGuideSheet(store: store) }
        // 用过 appidge 的人不会再看到首次引导,扩展却可能要重新允许(卸载过、换了电脑)。
        .onChange(of: store.state.extensionActivation, initial: true) { _, activation in
            guard Self.offersExtensionGuide(activation, hasSeenSteps: hasOfferedExtensionGuide) else { return }
            hasOfferedExtensionGuide = true
            showingExtensionGuide = true
        }
        .task { health.check(store.state.orderedProxyServers) }
    }

    static func offersExtensionGuide(_ activation: ExtensionActivation, hasSeenSteps: Bool) -> Bool {
        activation == .needsApproval && !hasSeenSteps
    }

    /// 只留真正需要打断用户的告警(环 / XPC 通道断 / TUN 冲突 / 待批准)。
    @ViewBuilder private var banner: some View {
        if let warning = store.state.loopWarning {
            LoopWarningBanner(signature: warning) { store.dispatch(.dismissLoopWarning) }
        } else if store.state.isXPCChannelBroken {
            // 活动页空白的根因显形:扩展在跑、通道却断着(升级竞态的监听器注册失败),
            // 之前用户只能看着空列表猜。自愈已自动重启过一次;横幅提供手动兜底。
            // activate 幂等重提交:通道断的另一实锤成因是升级替换悬挂(激活请求从未
            // 提交、旧扩展监听旧版本号 mach 名),只重启会话修不了——见 restartFor-
            // UnreachableChannel 的同款处置。
            XPCChannelBrokenBanner {
                TakeoverActions.restart()
            }
        } else if let proposal = agent.pending {
            AgentProposalBanner(proposal: proposal, state: store.state) { agent.resolve(proposal, accept: $0) }
        } else if !store.state.tunnelConflictInterfaces.isEmpty {
            // 第三方 TUN 与 appidge 双接管并存的断网预警(fake-ip DNS 黑洞)。
            // 排在环/通道故障之后:那两个是已发生的故障,这个是风险提示。
            TunnelConflictBanner(interfaces: store.state.tunnelConflictInterfaces) {
                store.dispatch(.dismissTunnelConflictWarning)
            }
        } else if let prompt = approvalPrompt {
            ExtensionApprovalBanner(text: prompt, onShowSteps: store.state.extensionActivation.isRunning ? nil : { showingExtensionGuide = true })
        }
    }

    @ViewBuilder private var detail: some View {
        switch tabSelection.section {
        case .activity: activity
        case .apps: AppsPaneView(store: store, agent: agent, selection: $selectedApp, onShowConnection: showConnection, onManageProxies: showProxies)
        case .rules: RulesEditorPaneView(store: store)
        case .proxies: ProxyServersPaneView(store: store, health: health)
        }
    }

    private func showProxies() { tabSelection.section = .proxies }

    /// 从应用详情跳到活动页里的那一条连接。
    private func showConnection(_ entry: ConnectionLogEntry) {
        tabSelection.filter = ""
        showActiveOnly = false
        selection = [entry.id]
        showInspector = true
        tabSelection.section = .activity
    }

    /// 连接表占满,底部事件日志,右侧详情抽屉盖在表上(不改表宽,开合不触发整表列重排)。
    private var activity: some View {
        let covered = showInspector ? SideDrawerMetrics.width : 0
        return ZStack(alignment: .trailing) {
            VStack(spacing: 0) {
                activityFilterBar
                ConnectionsTable(store: store, filter: tabSelection.filter, showActiveOnly: showActiveOnly, covered: covered, selection: $selection) {
                    ruleDraft = $0
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                EventLogPane(store: store, covered: covered, draft: $ruleDraft) { tabSelection.filter = $0 }
            }
            if showInspector {
                SideDrawer { selection.removeAll() } content: {
                    LiveScope(store: store) {
                        if let entry = selectedConnection {
                            ConnectionDetail(store: store, agent: agent, entry: entry, onDraft: { ruleDraft = $0 }, onManageProxies: showProxies)
                        }
                    }
                }
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: showInspector)
        .onChange(of: selection) { _, newSelection in
            showInspector = newSelection.count == 1
        }
    }

    /// 活动专属的过滤条:搜索 + 仅活动 + 清除记录。
    private var activityFilterBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.theme(Theme.muted))
            TextField("按应用或主机过滤", text: $tabSelection.filter).textFieldStyle(.plain)
            if !tabSelection.filter.isEmpty {
                Button { tabSelection.filter = "" } label: { Label("清空过滤", systemImage: "xmark.circle.fill") }
                    .buttonStyle(SkyIconButtonStyle())
                    .foregroundStyle(.theme(Theme.muted))
                    .help("清空过滤")
            }
            Button { showActiveOnly.toggle() } label: {
                HStack(spacing: 6) {
                    Circle().fill(.theme(Theme.ok)).frame(width: 7, height: 7)
                    Text("仅活动")
                }
            }
            .buttonStyle(SkyButtonStyle(prominent: showActiveOnly))
            .accessibilityAddTraits(showActiveOnly ? .isSelected : [])
            .help("只显示还在进行的连接，隐藏已关闭和失败的")
            Button { showingClearConfirmation = true } label: { Label("清除记录", systemImage: "trash") }
                .buttonStyle(SkyIconButtonStyle())
                .help("清空这里显示的连接记录，不影响规则和流量统计")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 38)
    }

    private var tabPicker: some View {
        HStack(spacing: 2) {
            ForEach(MainTab.allCases) { tab in
                let isSelected = tabSelection.section == tab
                Button { Motion.tap(); tabSelection.section = tab } label: {
                    Text(tab.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : .theme(Theme.ink))
                        .padding(.horizontal, 17)
                        .frame(height: 27)
                        .background {
                            if isSelected {
                                Capsule().fill(.theme(Theme.accentFill)).matchedGeometryEffect(id: "tab", in: tabNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).clickable()
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(.theme(Theme.tabs), in: Capsule())
        .geometryGroup()
        .animation(Motion.slide, value: tabSelection.section)
    }

    /// 主窗口工具栏:分段切换(自定义无 hover)+ 「档案」+「设置」,跨分段**恒定**(无条件增删)=
    /// 切换时无 reconcile 抖动。活动专属的搜索 / 仅活动 / 清除记录都已移进活动表头过滤条(见 activityFilterBar)。
    @ToolbarContentBuilder private var mainToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            tabPicker
        }
        // 「无痕」:带文字,开着时高亮,任何分段都能看到、一点就切换。
        ToolbarItem(placement: .automatic) {
            Toggle(isOn: IncognitoMode.binding(store)) {
                Label("无痕", systemImage: "eye.slash").labelStyle(.titleAndIcon)
            }
            .toggleStyle(.button).clickable()
            .help(store.state.isIncognito ? "无痕已开启：连接只显示在屏幕上，不写进磁盘。点一下关闭。" : "开启无痕：连接只显示在屏幕上，不写进磁盘")
        }
        // 「档案」:弹 sheet,4 个分段不含它但功能保留,任何分段都可见。
        ToolbarItem(placement: .automatic) {
            Button { showingProfiles = true } label: {
                Label("配置档案", systemImage: "square.stack.3d.up")
            }
            .clickable()
            .help("把现在的代理、规则和出口存成档案，随时切换。")
        }
        // 「设置」:紧挨档案,打开设置窗口(⌘, 场景),与菜单栏的 SettingsLink 同一入口。
        ToolbarItem(placement: .automatic) {
            SettingsLink { Label("设置", systemImage: "gearshape") }.clickable()
                .help("打开设置")
        }
    }

    /// 扩展没在跑且需要用户去系统设置操作时,顶部给一条带直达按钮的横幅(对齐 Proxifier 的
    /// 引导顺滑度:批准是 Apple 强制的一次性步骤,能做的是把人直接带到那个面板)。
    private var approvalPrompt: LocalizedStringKey? {
        switch store.state.extensionActivation {
        case .needsApproval:
            "系统扩展等你允许。在「登录项与扩展 → 网络扩展」里打开 appidge，就会开始接管。"
        case .disabled:
            "网络扩展已停用。在「登录项与扩展 → 网络扩展」里重新打开，会自动恢复接管。"
        case .activePendingReboot:
            "新版本扩展要重启电脑才生效。现在仍由旧版本接管，可以继续用。"
        case .active, .inactive, .activating, .failed:
            nil
        }
    }

    /// 恰好选中一条时给出该连接;多选或空选时为 nil(Inspector 显示空态)。
    private var selectedConnection: ConnectionLogEntry? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return store.state.connectionLog.first { $0.id == id }
    }

    /// 主窗口顶层分段 tab(旧版是侧栏)。顺序:活动 · 应用 · 规则 · 代理。
    enum MainTab: String, Identifiable, CaseIterable {
        case activity, apps, rules, proxies
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .activity: "活动"
            case .apps: "tab.apps"
            case .rules: "规则"
            case .proxies: "tab.proxies"
            }
        }
        var windowTitle: LocalizedStringKey { self == .proxies ? "window.proxies" : title }
    }
}
