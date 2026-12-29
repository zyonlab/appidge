import SwiftUI
import Core
import AppFeature

/// 连接监视表 —— 主窗口的主体,对齐 Proxifier 的 Connections 表。应用 | 目标 | 时长/状态 |
/// 规则·代理 | 发送 | 接收 | 速率。右键 → 从这条连接现拼一条精确规则(进程 × 主机 × 端口)。
/// 数据每秒都在变,所以走 ``LiveTable``(AppKit 差分更新)而不是 SwiftUI `Table`。
struct ConnectionsTable: View {
    var store: Store
    let filter: String
    /// 只看仍在活动的连接(对齐 Proxifier:上表只有活跃连接,历史沉到日志)。
    let showActiveOnly: Bool
    /// 右侧被详情抽屉盖住多宽。
    let covered: CGFloat
    @Binding var selection: Set<ConnectionLogEntry.ID>
    /// Opens the rule form with this filled in; nothing is added until it is confirmed there.
    let onDraft: (ProxyMatchRule) -> Void

    var body: some View {
        LiveTable(store: store, configuration: configuration, selection: selection)
    }

    private var configuration: LiveTableConfiguration<ConnectionLogEntry> {
        let filter = filter, activeOnly = showActiveOnly, store = store, selection = $selection
        return LiveTableConfiguration(
            columns: Self.columns,
            rows: { store, key, ascending in
                ConnectionListQuery(
                    filter: filter, activeOnly: activeOnly,
                    sort: key.flatMap(ConnectionListQuery.Column.init) ?? .openedAt, ascending: ascending
                ).rows(from: store.state.connectionLog, catalog: store.state.catalog)
            },
            initialSort: (ConnectionListQuery.Column.openedAt.rawValue, false),
            emptyTitle: String(localized: "还没有连接"),
            emptyMessage: String(localized: "扩展被批准并有流量后，每条连接会实时出现在这里。"),
            menu: { [onDraft] in Self.menu(for: $0, store: store, onDraft: onDraft) },
            onSelect: { selection.wrappedValue = $0 },
            opensOnSelect: true,
            covered: covered
        )
    }

    private static let columns: [LiveColumn<ConnectionLogEntry>] = [
        LiveColumn(id: "app", title: String(localized: "应用"), width: 246, minWidth: 150, sortKey: "app") { entry, store in
            let name = entry.appName(in: store.state.catalog)
            let color = textColor(entry)
            var segments = [LiveCellContent.Segment(text: name, color: color)]
            let chain = entry.launchChain
            if let launcher = chain.app {
                segments.insert(.init(text: "\(launcher) › ", color: Theme.muted), at: 0)
            } else if name != entry.processID.value {
                segments.append(.init(text: "（\(entry.processID.value)）", color: Theme.muted))
            }
            return LiveCellContent(
                segments: segments, icon: AppIconCache.iconOrPlaceholder(store.state.catalog[entry.processID]?.executablePath),
                tooltip: chain.app == nil ? nil : chain.steps.joined(separator: " › ")
            )
        },
        LiveColumn(id: "host", title: String(localized: "目标"), width: 230, minWidth: 150, sortKey: "host") { entry, _ in
            LiveCellContent("\(entry.displayHost):\(entry.port)", color: textColor(entry), monospaced: true,
                            tooltip: entry.insight?.serverName == nil ? nil : "\(entry.host):\(entry.port)")
        },
        LiveColumn(id: "status", title: String(localized: "时长 / 状态"), width: 120, minWidth: 96,
                   sortKey: "openedAt", isVolatile: true) { entry, _ in status(entry) },
        LiveColumn(id: "route", title: String(localized: "规则 · 代理"), width: 160, minWidth: 126) { entry, _ in
            RouteText.cell(rule: entry.rule, kind: entry.proxyKind, isBypassed: entry.insight?.detour != nil)
        },
        // 观测行不接管数据通路,字节数本来就测不到——显示「—」,不显示误导性的 0。
        LiveColumn(id: "sent", title: String(localized: "发送"), width: 84, minWidth: 72, sortKey: "sent") { entry, _ in
            bytes(entry, entry.bytesUp)
        },
        LiveColumn(id: "received", title: String(localized: "接收"), width: 84, minWidth: 72, sortKey: "received") { entry, _ in
            bytes(entry, entry.bytesDown)
        },
        // 这一条连接自己的速率;观测行不经过我们,测不到。
        LiveColumn(id: "rate", title: String(localized: "速率"), width: 96, minWidth: 84, isVolatile: true) { entry, store in
            .rate(store.rate(ofConnection: entry.id), id: entry.id, color: textColor(entry))
        }
    ]

    private static func bytes(_ entry: ConnectionLogEntry, _ count: Int64) -> LiveCellContent {
        entry.rule == .observe
            ? LiveCellContent("—", color: Theme.muted)
            : LiveCellContent(TrafficFormat.bytes(count), color: textColor(entry))
    }

    /// 已关闭 → 整行次要灰淡出;观测行显示「已放行」,不算关闭。
    private static func textColor(_ entry: ConnectionLogEntry) -> NSColor {
        entry.rule != .observe && entry.phase == .closed ? Theme.muted : Theme.ink
    }

    /// 图标 + 语义色 + 文案一起呈现(不靠颜色单独区分)。存活时长按分钟粒度,不逐秒跳动。
    private static func status(_ entry: ConnectionLogEntry) -> LiveCellContent {
        let outcome = ConnectionOutcome(entry)
        let isOpen = entry.phase == .opened && entry.rule != .observe
        let time = TrafficFormat.time(entry.openedAt)
        return LiveCellContent(
            isOpen ? TrafficFormat.age(Date().timeIntervalSince(entry.openedAt)) : outcome.title,
            color: outcome.color, icon: SymbolCache.image(outcome.symbol), iconTint: outcome.color,
            tooltip: [outcome.explanation ?? outcome.title, String(localized: "开始于 \(time)")].joined(separator: "\n")
        )
    }

    private static func menu(for entries: [ConnectionLogEntry], store: Store, onDraft: @escaping (ProxyMatchRule) -> Void) -> NSMenu? {
        guard let first = entries.first else { return nil }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: String(localized: "为 \(first.host):\(first.port) 建规则")))
        for action in [ProxyRule.proxied, .direct, .block] {
            menu.addItem(ActionMenuItem(route: action) {
                for entry in entries { store.dispatch(.addMatchRule(entry.exactRule(action))) }
            })
        }
        if let draft = first.launcherRule, let launcher = first.launchChain.app {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(String(localized: "为 \(launcher) 启动的所有程序建规则…")) { onDraft(draft) })
        }
        return menu
    }
}

/// 右键菜单里三种走法的文案(与规则页同一组本地化键)。
enum RuleMenuText {
    static func title(_ rule: ProxyRule) -> String {
        switch rule {
        case .proxied: String(localized: "走代理")
        case .direct: String(localized: "直连")
        case .block: String(localized: "拦截")
        case .observe: String(localized: "放行")
        }
    }

    /// 胶囊里的短文案。
    static func shortTitle(_ rule: ProxyRule) -> String {
        rule == .proxied ? String(localized: "代理") : title(rule)
    }
}

extension ConnectionLogEntry {
    /// A rule for everything started by the app that started this process; a draft, because it covers far more than this connection.
    var launcherRule: ProxyMatchRule? {
        launchChain.appIdentifier.map {
            ProxyMatchRule(id: RuleID("draft"), appPattern: $0, hostPattern: "*", portRange: nil, action: .proxied, includesLaunched: true)
        }
    }

    /// 从这条连接现拼的精确规则:进程 × 主机 × 端口。
    func exactRule(_ action: ProxyRule) -> ProxyMatchRule {
        ProxyMatchRule(
            id: RuleID(UUID().uuidString), appPattern: processID.value, hostPattern: host,
            portRange: port...port, action: action
        )
    }
}

/// 上游标签的本地化拼接:内容(host:port / `A → B`,语言中立)由扩展给,模式前缀在此按当前语言拼。
/// 单台 / 直连无前缀;链 / 故障转移 / 负载均衡带本地化前缀。日志行与详情面板共用一处。
enum UpstreamLabelFormat {
    static func display(label: String?, kind: UpstreamKind?) -> String? {
        guard let label else { return nil }
        switch kind {
        case .chain: return String(localized: "链 · \(label)")
        case .failover: return String(localized: "故障转移 · \(label)")
        case .loadBalance: return String(localized: "负载均衡 · \(label)")
        case .single, .none: return label
        }
    }
}

/// 「规则·代理」列的文案与颜色,单处共用(直连/拦截/代理·协议)。
enum RouteText {
    /// 形状也编码语义(直行箭头 / 分支 / 禁止手势 / 眼睛),不只靠颜色区分。
    static func symbol(_ rule: ProxyRule) -> String {
        switch rule {
        case .direct: "arrow.right"
        case .proxied: "arrow.triangle.branch"
        case .block: "nosign"
        case .observe: "eye"
        }
    }

    /// `.observe` 只由本地代理来源(xray/示例代理自身流量)内部产生——记录后放行、不接管数据通路。
    static func text(rule: ProxyRule, kind: ProxyKind?) -> String {
        switch (rule, kind) {
        case (.direct, _): String(localized: "直连")
        case (.block, _): String(localized: "拦截")
        case (.observe, _): String(localized: "放行")
        case (.proxied, .some(.socks5)): String(localized: "代理 · SOCKS5")
        case (.proxied, .some(.httpConnect)): String(localized: "代理 · HTTP")
        case (.proxied, .none): String(localized: "代理")
        }
    }

    /// 实际经过了别的代理,标着的走法没有生效。
    static let bypassedSymbol = "exclamationmark.triangle"
    static func bypassed(_ rule: ProxyRule) -> String {
        rule == .direct ? String(localized: "直连未生效") : String(localized: "走错代理")
    }

    /// 表格里的走法胶囊。
    @MainActor static func cell(rule: ProxyRule, kind: ProxyKind?, isBypassed: Bool = false) -> LiveCellContent {
        if isBypassed {
            return LiveCellContent(bypassed(rule), color: Theme.block, icon: SymbolCache.image(bypassedSymbol),
                                   iconTint: Theme.block, pill: Theme.blockFill)
        }
        let color = Theme.color(rule)
        return LiveCellContent(text(rule: rule, kind: kind), color: color, icon: SymbolCache.image(symbol(rule)),
                               iconTint: color, pill: Theme.fill(rule))
    }
}
