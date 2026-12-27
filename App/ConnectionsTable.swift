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
    @Binding var selection: Set<ConnectionLogEntry.ID>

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
            menu: { Self.menu(for: $0, store: store) },
            onSelect: { selection.wrappedValue = $0 }
        )
    }

    private static let columns: [LiveColumn<ConnectionLogEntry>] = [
        LiveColumn(id: "app", title: String(localized: "应用"), width: 230, minWidth: 150, sortKey: "app") { entry, store in
            let name = entry.appName(in: store.state.catalog)
            let color = textColor(entry)
            var segments = [LiveCellContent.Segment(text: name, color: color)]
            if name != entry.processID.value {
                segments.append(.init(text: "（\(entry.processID.value)）", color: .secondaryLabelColor))
            }
            return LiveCellContent(
                segments: segments, icon: AppIconCache.iconOrPlaceholder(store.state.catalog[entry.processID]?.executablePath)
            )
        },
        LiveColumn(id: "host", title: String(localized: "目标"), width: 230, minWidth: 150, sortKey: "host") { entry, _ in
            LiveCellContent("\(entry.host):\(entry.port)", color: textColor(entry), monospaced: true)
        },
        LiveColumn(id: "status", title: String(localized: "时长 / 状态"), width: 100, minWidth: 84,
                   sortKey: "openedAt", isVolatile: true) { entry, _ in status(entry) },
        LiveColumn(id: "route", title: String(localized: "规则 · 代理"), width: 160, minWidth: 110) { entry, _ in
            RouteText.cell(rule: entry.rule, kind: entry.proxyKind)
        },
        // 观测行不接管数据通路,字节数本来就测不到——显示「—」,不显示误导性的 0。
        LiveColumn(id: "sent", title: String(localized: "发送"), width: 76, minWidth: 64, sortKey: "sent") { entry, _ in
            bytes(entry, entry.bytesUp)
        },
        LiveColumn(id: "received", title: String(localized: "接收"), width: 76, minWidth: 64, sortKey: "received") { entry, _ in
            bytes(entry, entry.bytesDown)
        },
        // 速率是该连接所属**进程**的瞬时速率(↓+↑),扩展只按进程计量。
        LiveColumn(id: "rate", title: String(localized: "速率"), width: 92, minWidth: 78, isVolatile: true) { entry, store in
            let process = store.state.processes[entry.processID]
            let total = (process?.rateDownPerSec ?? 0) + (process?.rateUpPerSec ?? 0)
            guard total > 0 else { return LiveCellContent("—", color: .secondaryLabelColor) }
            return LiveCellContent(TrafficFormat.rate(total), color: textColor(entry))
        }
    ]

    private static func bytes(_ entry: ConnectionLogEntry, _ count: Int64) -> LiveCellContent {
        entry.rule == .observe
            ? LiveCellContent("—", color: .secondaryLabelColor)
            : LiveCellContent(TrafficFormat.bytes(count), color: textColor(entry))
    }

    /// 已关闭 → 整行次要灰淡出;观测行显示「已放行」,不算关闭。
    private static func textColor(_ entry: ConnectionLogEntry) -> NSColor {
        entry.rule != .observe && entry.phase == .closed ? .secondaryLabelColor : .labelColor
    }

    /// 图标 + 语义色 + 文案一起呈现(不靠颜色单独区分)。存活时长按分钟粒度,不逐秒跳动。
    private static func status(_ entry: ConnectionLogEntry) -> LiveCellContent {
        let time = TrafficFormat.time(entry.openedAt)
        // 观测 = 只登记「它连了哪里」,生命周期与字节数跟踪不到——显示「已放行」而非「已关闭」。
        if entry.rule == .observe {
            return LiveCellContent(String(localized: "已放行"), color: .systemOrange, icon: SymbolCache.image("eye"), iconTint: .systemOrange,
                                   tooltip: String(localized: "观测:记录后放行,不接管数据通路,无时长/字节跟踪 · \(time) 记录"))
        }
        switch entry.phase {
        case .opened:
            return LiveCellContent(
                TrafficFormat.age(Date().timeIntervalSince(entry.openedAt)), color: .systemGreen,
                icon: SymbolCache.image("circle.fill"), iconTint: .systemGreen, tooltip: String(localized: "活动 · 自 \(time) 建立")
            )
        case .closed:
            return LiveCellContent(
                String(localized: "已关闭"), color: .secondaryLabelColor, icon: SymbolCache.image("checkmark.circle"),
                iconTint: .secondaryLabelColor, tooltip: String(localized: "已关闭 · \(time) 建立")
            )
        case .failed:
            return LiveCellContent(String(localized: "失败"), color: .systemRed, icon: SymbolCache.image("xmark.octagon"),
                                   iconTint: .systemRed, tooltip: String(localized: "失败 / 被拦截"))
        }
    }

    private static func menu(for entries: [ConnectionLogEntry], store: Store) -> NSMenu? {
        guard let first = entries.first else { return nil }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: String(localized: "为 \(first.host):\(first.port) 建规则")))
        for action in [ProxyRule.proxied, .direct, .block] {
            menu.addItem(ActionMenuItem(RuleMenuText.title(action)) {
                for entry in entries { store.dispatch(.addMatchRule(entry.exactRule(action))) }
            })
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
}

extension ConnectionLogEntry {
    /// 从这条连接现拼的精确规则:进程 × 主机 × 端口。
    func exactRule(_ action: ProxyRule) -> ProxyMatchRule {
        ProxyMatchRule(
            id: RuleID(UUID().uuidString), appPattern: processID.value, hostPattern: host,
            portRange: port...port, action: action
        )
    }
}

/// 「规则·代理」列的语义胶囊:底色 + 描边 + SF Symbol + 文案。颜色随规则(复用 `RouteText.color`),
/// 形状也编码语义 —— 直连→直行箭头、代理→分支、拦截→禁止手势,不只靠颜色区分,
/// 对齐 Little Snitch / Proxifier 的一眼可读。保持紧凑以适配表格行高。
/// 非 private:连接表与右侧 Inspector 详情共用同一枚胶囊,保证路由呈现一致。
struct RouteChip: View {
    let rule: ProxyRule
    let kind: ProxyKind?

    private var tint: Color { RouteText.color(rule) }

    var body: some View {
        Label(RouteText.label(rule: rule, kind: kind), systemImage: RouteText.symbol(rule))
            .font(.caption)
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.30), lineWidth: 0.5))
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
    static func label(rule: ProxyRule, kind: ProxyKind?) -> LocalizedStringKey {
        switch (rule, kind) {
        case (.direct, _): "直连"
        case (.block, _): "拦截"
        // .observe 只由本地代理来源(xray/云梯自身流量)内部产生——记录后放行、不接管数据通路。
        // 文案用「放行」比「观测」更直白(用户不再能手动选它,见规则/右键菜单已去掉观测项)。
        case (.observe, _): "放行"
        case (.proxied, .some(.socks5)): "代理 · SOCKS5"
        case (.proxied, .some(.httpConnect)): "代理 · HTTP"
        case (.proxied, .none): "代理（回落直连）"
        }
    }

    /// 形状也编码语义(直行箭头 / 分支 / 禁止手势 / 眼睛),不只靠颜色区分。
    static func symbol(_ rule: ProxyRule) -> String {
        switch rule {
        case .direct: "arrow.right"
        case .proxied: "arrow.triangle.branch"
        case .block: "hand.raised"
        case .observe: "eye"
        }
    }

    /// `label` 的 String 版,供 AppKit 表格与日志用。
    static func text(rule: ProxyRule, kind: ProxyKind?) -> String {
        switch (rule, kind) {
        case (.direct, _): String(localized: "直连")
        case (.block, _): String(localized: "拦截")
        case (.observe, _): String(localized: "放行")
        case (.proxied, .some(.socks5)): String(localized: "代理 · SOCKS5")
        case (.proxied, .some(.httpConnect)): String(localized: "代理 · HTTP")
        case (.proxied, .none): String(localized: "代理（回落直连）")
        }
    }

    static func nsColor(_ rule: ProxyRule) -> NSColor {
        switch rule {
        case .direct: .systemGreen
        case .proxied: .controlAccentColor
        case .block: .systemRed
        case .observe: .systemOrange
        }
    }

    /// 表格里的走法胶囊。
    @MainActor static func cell(rule: ProxyRule, kind: ProxyKind?) -> LiveCellContent {
        let color = nsColor(rule)
        return LiveCellContent(text(rule: rule, kind: kind), color: color, icon: SymbolCache.image(symbol(rule)),
                               iconTint: color, pill: color.withAlphaComponent(0.14))
    }

    /// 路由语义色「词汇表」——连接表 chip 与「应用」表(TrafficPane)共用同一处,保证一致:
    /// 直连=绿(放行 / 健康) · 代理=蓝(accent,经上游) · 拦截=红。与设计提案的语义色对齐。
    static func color(_ rule: ProxyRule) -> Color {
        switch rule {
        case .direct: .green
        case .proxied: .accentColor
        case .block: .red
        case .observe: .orange
        }
    }
}
