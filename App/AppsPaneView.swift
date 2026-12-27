import SwiftUI
import Core
import AppFeature

/// 「应用」页(主窗口顶层分段之一)。目录扫描到的应用逐进程列出,**右键设每进程走法**
/// (走代理 / 直连 / 拦截)——这是「让某个 app 走代理」的入口。右键实际派生一条
/// 「进程 × * × *」规则置顶进规则表(见 Reducer.assignRule)。
/// 「规则」列**从规则表 + 自动旁路层推导**(EffectiveAppRule 完整推导,与扩展路由同一真相):
/// 被自动旁路的进程(回环自愈 / 本地代理发现,如 xray/yunti)显示「放行」——与活动页一致,
/// 绝不显示「代理」(它们在扩展判定里排在规则表之前,catch-all 对它们不生效);其余进程在
/// 「规则」页删掉 / 停用对应规则后,这里立刻回落显示下一条命中(或默认直连)——两页永不失联。
/// 有流量的排前面,其余按名字。
///
/// 由旧 `TrafficPane` 底部的「应用」子分段提升为顶层 tab(避免与「活动」底部重复)。
struct AppsPaneView: View {
    var store: Store

    var body: some View {
        VStack(spacing: 0) {
            table
            HStack {
                Spacer()
                Text("右键应用，设走代理、直连或拦截").foregroundStyle(.theme(Theme.muted))
            }
            .modifier(PaneToolbar())
        }
    }

    private var table: some View {
        LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: Self.columns,
            rows: { store, _, _ in Self.processes(store) },
            emptyTitle: String(localized: "还没有扫描到应用"),
            emptyMessage: String(localized: "启动时会扫描已安装的应用；右键某个应用可设它走代理 / 直连 / 拦截。"),
            menu: { [store] in Self.menu(for: $0, store: store) }
        ))
    }

    /// 进程的 app 维度有效动作(含自动旁路层:被旁路 → .observe「放行」,同活动页);
    /// nil = 没有任何 host-agnostic 规则命中 → 默认直连。
    private static func effectiveAction(_ process: MonitoredProcess, _ state: AppState) -> ProxyRule {
        EffectiveAppRule.action(
            forProcess: process.id, executablePath: process.executablePath, rules: state.rules,
            loopAutoExclusions: state.loopAutoExclusions, dynamicOriginExclusion: state.dynamicOriginExclusion
        ) ?? .direct
    }

    private static func processes(_ store: Store) -> [MonitoredProcess] {
        store.state.processes.values.sorted {
            let lhs = $0.stats.bytesUp &+ $0.stats.bytesDown
            let rhs = $1.stats.bytesUp &+ $1.stats.bytesDown
            if lhs != rhs { return lhs > rhs }
            // 名字也相同时按标识定序:次序必须完全确定,否则行会来回跳。
            let order = $0.displayName.localizedCompare($1.displayName)
            return order == .orderedSame ? $0.id.value < $1.id.value : order == .orderedAscending
        }
    }

    private static let columns: [LiveColumn<MonitoredProcess>] = [
        LiveColumn(id: "app", title: String(localized: "应用"), width: 380, minWidth: 180) { process, _ in
            LiveCellContent(process.displayName, icon: AppIconCache.iconOrPlaceholder(process.executablePath))
        },
        // 走法取决于规则表而不只是这一行,所以标成 volatile。
        LiveColumn(id: "action", title: String(localized: "走法"), width: 80, minWidth: 64, isVolatile: true) { process, store in
            let action = effectiveAction(process, store.state)
            return LiveCellContent(RuleMenuText.title(action), color: Theme.color(action))
        },
        // 实时速率(本批瞬时,上+下合计),悬停看分向。
        LiveColumn(id: "rate", title: String(localized: "速率"), width: 100, minWidth: 92) { process, _ in
            let total = process.rateDownPerSec + process.rateUpPerSec
            guard total > 0 else { return LiveCellContent("—", color: Theme.muted) }
            return LiveCellContent(
                TrafficFormat.rate(total),
                tooltip: "↓ \(TrafficFormat.rate(process.rateDownPerSec))   ↑ \(TrafficFormat.rate(process.rateUpPerSec))"
            )
        },
        LiveColumn(id: "up", title: String(localized: "累计 ↑"), width: 90, minWidth: 80) { process, _ in
            LiveCellContent(TrafficFormat.bytes(process.stats.bytesUp))
        },
        LiveColumn(id: "down", title: String(localized: "累计 ↓"), width: 90, minWidth: 80) { process, _ in
            LiveCellContent(TrafficFormat.bytes(process.stats.bytesDown))
        }
    ]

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
        let proxied = ActionMenuItem(RuleMenuText.title(.proxied)) { assign(.proxied) }
        if !servers.isEmpty {
            let choices = NSMenu()
            choices.addItem(ActionMenuItem(String(localized: "默认（跟随活动）")) { assign(.proxied) })
            choices.addItem(.separator())
            for server in servers {
                choices.addItem(ActionMenuItem("\(server.host):\(server.port)") { assign(.proxied, server.id) })
            }
            proxied.submenu = choices
        }
        menu.addItem(proxied)
        menu.addItem(ActionMenuItem(RuleMenuText.title(.direct)) { assign(.direct) })
        menu.addItem(ActionMenuItem(RuleMenuText.title(.block)) { assign(.block) })
        return menu
    }
}
