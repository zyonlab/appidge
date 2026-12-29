import SwiftUI
import Core
import AppFeature

/// 「应用」页(主窗口顶层分段之一)。目录扫描到的应用逐进程列出,**右键设每进程走法**
/// (走代理 / 直连 / 拦截)——这是「让某个 app 走代理」的入口。右键实际派生一条
/// 「进程 × * × *」规则置顶进规则表(见 Reducer.assignRule)。
/// 「规则」列**从规则表 + 自动旁路层推导**(EffectiveAppRule 完整推导,与扩展路由同一真相):
/// 被自动旁路的进程(回环自愈 / 本地代理发现,如 xray/myproxy)显示「放行」——与活动页一致,
/// 绝不显示「代理」(它们在扩展判定里排在规则表之前,catch-all 对它们不生效);其余进程在
/// 「规则」页删掉 / 停用对应规则后,这里立刻回落显示下一条命中(或默认直连)——两页永不失联。
/// 有目标没连成的排最前,其次按流量,其余按名字。点一个应用,右侧抽屉看它连了哪里、为什么失败。
///
/// 由旧 `TrafficPane` 底部的「应用」子分段提升为顶层 tab(避免与「活动」底部重复)。
struct AppsPaneView: View {
    var store: Store
    let agent: AgentCenter
    @Binding var selection: ProcessID?
    let onShowConnection: (ConnectionLogEntry) -> Void
    let onManageProxies: () -> Void
    /// 流量看哪一段时间。
    @AppStorage("usagePeriod") private var period = UsagePeriod.today
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 只看最近一天,上次启动留下的旧失败不算数。
    static var problemWindowStart: Date { Date().addingTimeInterval(-24 * 60 * 60) }

    /// 表格的一行。问题数和走法取决于日志与规则,一次算好放进行里,没变就不重绘。
    struct Row: Identifiable, Equatable {
        let process: MonitoredProcess
        let usage: TrafficUsage
        let action: ProxyRule
        let problems: Int
        var id: ProcessID { process.id }
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            content
            if let selection {
                SideDrawer { self.selection = nil } content: {
                    LiveScope(store: store) {
                        AppDetail(store: store, agent: agent, processID: selection, onShowConnection: onShowConnection, onManageProxies: onManageProxies)
                            .id(selection)
                    }
                }
            }
        }
        .clipped()
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection == nil)
    }

    private var content: some View {
        VStack(spacing: 0) {
            table
            HStack(spacing: 14) {
                SkySegments(options: UsagePeriod.allCases, title: UsageText.title, selection: period) { period = $0 }
                Spacer(minLength: 0)
                total(String(localized: "总计"), color: Theme.ink) { $0.all }
                total(String(localized: "其中走代理"), color: Theme.proxy) { $0.proxied }
            }
            .modifier(PaneToolbar())
        }
    }

    private func total(_ title: String, color: NSColor, _ part: @escaping (TrafficUsage) -> TrafficAmount) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: title).foregroundStyle(.theme(Theme.muted)).fixedSize()
            LiveText(store: store, color: color) { [period] in UsageText.amount(part($0.journal.totalUsage(in: period))) }
                .frame(width: 178, height: 16)
        }
        .help(period == .all
            ? Text("从 \(store.journal.usageSince.formatted(date: .abbreviated, time: .omitted)) 开始记录")
            : Text("appidge 转发的流量；放行的本地代理进程不统计"))
    }

    private var table: some View {
        LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: Self.columns,
            rows: { [period] store, _, _ in Self.rows(store, period) },
            emptyTitle: String(localized: "还没有扫描到应用"),
            emptyMessage: String(localized: "启动时会扫描已安装的应用；右键一个应用，可以让它走代理、直连或拦截。"),
            menu: { [store] in Self.menu(for: $0.map(\.process), store: store) },
            onSelect: { [$selection] in $selection.wrappedValue = $0.count == 1 ? $0.first : nil },
            opensOnSelect: true,
            covered: selection == nil ? 0 : SideDrawerMetrics.width
        ), selection: selection.map { [$0] } ?? [])
    }

    /// 进程的 app 维度有效动作(含自动旁路层:被旁路 → .observe「放行」,同活动页);
    /// nil = 没有任何 host-agnostic 规则命中 → 默认直连。
    private static func effectiveAction(_ process: MonitoredProcess, _ state: AppState, ruled: Set<ProcessID>) -> ProxyRule {
        EffectiveAppRule.action(
            forProcess: process.id, executablePath: process.executablePath, rules: state.rules,
            dynamicOriginExclusion: state.dynamicOriginExclusion, runsOtherWork: ruled.contains(process.id)
        ) ?? .direct
    }

    private static func rows(_ store: Store, _ period: UsagePeriod) -> [Row] {
        let state = store.state, usage = store.journal.usageByApp(in: period)
        let problems = AppDestination.problemCounts(in: state.connectionLog, since: problemWindowStart)
        let ruled = EffectiveAppRule.programsFollowingRules(in: state.connectionLog)
        return state.processes.values.map {
            Row(
                process: $0, usage: usage[$0.id] ?? TrafficUsage(),
                action: effectiveAction($0, state, ruled: ruled), problems: problems[$0.id] ?? 0
            )
        }
        .sorted { lhs, rhs in
            if (lhs.problems > 0) != (rhs.problems > 0) { return lhs.problems > 0 }
            if lhs.usage.all.total != rhs.usage.all.total { return lhs.usage.all.total > rhs.usage.all.total }
            // 名字也相同时按标识定序:次序必须完全确定,否则行会来回跳。
            let order = lhs.process.displayName.localizedCompare(rhs.process.displayName)
            return order == .orderedSame ? lhs.id.value < rhs.id.value : order == .orderedAscending
        }
    }

    private static let columns: [LiveColumn<Row>] = [
        LiveColumn(id: "app", title: String(localized: "应用"), width: 300, minWidth: 160) { row, _ in
            LiveCellContent(
                row.process.displayName, icon: AppIconCache.iconOrPlaceholder(row.process.executablePath),
                tooltip: String(localized: "点一个应用看它连了哪里，右键改走法")
            )
        },
        LiveColumn(id: "problems", title: String(localized: "问题"), width: 140, minWidth: 100) { row, _ in
            guard row.problems > 0 else { return LiveCellContent("—", color: Theme.muted) }
            return LiveCellContent(
                String(localized: "\(row.problems) 个目标有问题"), color: Theme.block,
                icon: SymbolCache.image("exclamationmark.triangle"), iconTint: Theme.block
            )
        },
        LiveColumn(id: "action", title: String(localized: "走法"), width: 96, minWidth: 88) { row, _ in
            let color = Theme.color(row.action)
            return LiveCellContent(
                RuleMenuText.title(row.action), color: color, icon: SymbolCache.image(RouteText.symbol(row.action)),
                iconTint: color, pill: Theme.fill(row.action)
            )
        },
        // 上 + 下合计,悬停看分向。
        LiveColumn(id: "rate", title: String(localized: "速率"), width: 100, minWidth: 92, isVolatile: true) { row, store in
            .rate(store.rate(of: row.process.id), id: row.process.id.value)
        },
        LiveColumn(id: "up", title: String(localized: "上传"), width: 90, minWidth: 76) { row, _ in bytes(row.usage.all.up) },
        LiveColumn(id: "down", title: String(localized: "下载"), width: 90, minWidth: 76) { row, _ in bytes(row.usage.all.down) },
        LiveColumn(id: "proxied", title: String(localized: "其中走代理"), width: 100, minWidth: 84) { row, _ in
            bytes(row.usage.proxied.total, color: Theme.proxy, tooltip: UsageText.amount(row.usage.proxied))
        }
    ]

    private static func bytes(_ count: Int64, color: NSColor = Theme.ink, tooltip: String? = nil) -> LiveCellContent {
        count == 0 ? LiveCellContent("—", color: Theme.muted) : LiveCellContent(TrafficFormat.bytes(count), color: color, tooltip: tooltip)
    }

    private static func menu(for processes: [MonitoredProcess], store: Store) -> NSMenu? {
        guard !processes.isEmpty else { return nil }
        func assign(_ rule: ProxyRule, _ server: ProxyServerID? = nil) {
            for process in processes {
                store.dispatch(.assignRule(processID: process.id, rule: rule, proxyServerID: server))
            }
        }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: String(localized: "此应用（\(processes.count) 个）")))
        // 配了代理时「走代理」展开成子菜单选具体上游。
        let servers = store.state.proxyServers.values.sorted { $0.host.localizedCompare($1.host) == .orderedAscending }
        // 选中的应用现在都是同一种走法时打勾。
        let ruled = EffectiveAppRule.programsFollowingRules(in: store.state.connectionLog)
        let actions = Set(processes.map { effectiveAction($0, store.state, ruled: ruled) }), current = actions.count == 1 ? actions.first : nil
        let proxied = ActionMenuItem(route: .proxied, isOn: current == .proxied) { assign(.proxied) }
        if !servers.isEmpty {
            let choices = NSMenu()
            choices.addItem(ActionMenuItem(String(localized: "默认（跟随使用中）")) { assign(.proxied) })
            choices.addItem(.separator())
            for server in servers {
                choices.addItem(ActionMenuItem("\(server.host):\(server.port)") { assign(.proxied, server.id) })
            }
            proxied.submenu = choices
        }
        menu.addItem(proxied)
        menu.addItem(ActionMenuItem(route: .direct, isOn: current == .direct) { assign(.direct) })
        menu.addItem(ActionMenuItem(route: .block, isOn: current == .block) { assign(.block) })
        return menu
    }
}
