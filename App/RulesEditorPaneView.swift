import SwiftUI
import Core
import AppFeature

/// 「规则」页:从上到下、首个命中生效。拖动调序,开关停用,「试一下」回答某个应用访问某个地址会怎么走,
/// 被更靠前的规则完全盖住的会标出来。UI 只读 state、只 dispatch。
struct RulesEditorPaneView: View {
    var store: Store

    private enum Editor: Identifiable {
        case add
        case edit(ProxyMatchRule)
        case copy(ProxyMatchRule)
        var id: String {
            switch self {
            case .add: ""
            case .edit(let rule): rule.id.value
            case .copy(let rule): "copy:" + rule.id.value
            }
        }
    }

    @State private var selection: Set<ProxyMatchRule.ID> = []
    @State private var editor: Editor?
    @State private var isImporting = false
    /// The last import, until it is undone or the page is left.
    @State private var imported: [RuleID] = []
    @Environment(\.undoManager) private var undoManager

    private var selected: ProxyMatchRule? { selection.first.flatMap { id in store.state.rules.first { $0.id == id } } }

    var body: some View {
        VStack(spacing: 0) {
            RuleTrialStrip(store: store)
            table
            if !bypassed.isEmpty { bypassNote }
            toolbar
        }
        .sheet(item: $editor) { editor in
            switch editor {
            case .add: MatchRuleSheet(store: store, editing: nil)
            case .edit(let rule): MatchRuleSheet(store: store, editing: rule)
            case .copy(let rule): MatchRuleSheet(store: store, editing: nil, copying: rule)
            }
        }
        .sheet(isPresented: $isImporting) { RuleImportSheet(store: store) { imported = $0 } }
    }

    // MARK: 表

    private var table: some View {
        LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: Self.columns,
            rows: { store, _, _ in store.state.rules },
            allowsMultipleSelection: false,
            emptyTitle: String(localized: "还没有规则"),
            emptyMessage: String(localized: "点下面的「＋」，选一个应用就能开始。"),
            menu: { rules in rules.first.map(menu) },
            onSelect: { selection = $0 },
            onOpen: { editor = .edit($0) },
            onDelete: { $0.forEach(remove) },
            onMove: move
        ), selection: selection)
    }

    private static let columns: [LiveColumn<ProxyMatchRule>] = [
        LiveColumn(id: "order", title: String(localized: "顺序"), width: 52, minWidth: 48, maxWidth: 60, isVolatile: true) { rule, store in
            LiveCellContent("\((index(of: rule, store) ?? 0) + 1)", color: Theme.muted, tooltip: String(localized: "拖动可调整顺序"))
        },
        LiveColumn(id: "app", title: String(localized: "应用"), width: 260, minWidth: 150) { rule, store in
            let known = KnownApp.find(rule.appPattern, store.state)
            return LiveCellContent(
                KnownApp.name(of: rule, store.state),
                color: ink(rule),
                icon: rule.appPattern == "*" ? SymbolCache.image("square.stack.3d.up") : AppIconCache.iconOrPlaceholder(known?.path),
                iconTint: rule.appPattern == "*" || known?.path == nil ? Theme.muted : nil,
                tooltip: KnownApp.name(of: rule, store.state) + "\n" + rule.appPattern
            )
        },
        LiveColumn(id: "target", title: String(localized: "目标"), width: 260, minWidth: 140) { rule, _ in
            var segments = [LiveCellContent.Segment(
                text: rule.hostPattern == "*" ? String(localized: "所有目标") : rule.hostPattern, color: ink(rule)
            )]
            if let range = rule.portRange {
                segments.append(.init(text: "  " + String(localized: "端口 \(PortText.format(range))"), color: Theme.muted))
            }
            return LiveCellContent(segments: segments, monospaced: rule.hostPattern != "*")
        },
        LiveColumn(id: "action", title: String(localized: "动作"), width: 200, minWidth: 130, isVolatile: true) { rule, store in
            var text = RuleMenuText.shortTitle(rule.action)
            if rule.action == .proxied, let server = rule.proxyServerID.flatMap({ store.state.proxyServers[$0] }) {
                text += " · \(server.host):\(server.port)"
            }
            return LiveCellContent(text, color: Theme.color(rule.action), icon: SymbolCache.image(RouteText.symbol(rule.action)),
                                   iconTint: Theme.color(rule.action), pill: Theme.fill(rule.action))
        },
        LiveColumn(id: "hits", title: String(localized: "今天命中"), width: 150, minWidth: 130, isVolatile: true) { rule, store in
            if !rule.isEnabled { return LiveCellContent(String(localized: "已停用"), color: Theme.muted) }
            if let index = index(of: rule, store), let blocker = RuleInspection.shadowingRule(of: index, in: store.state.rules) {
                return LiveCellContent(
                    String(localized: "被第 \(blocker + 1) 条挡住"), color: Theme.observe,
                    icon: SymbolCache.image("exclamationmark.triangle"), iconTint: Theme.observe,
                    tooltip: String(localized: "第 \(blocker + 1) 条范围更大又排在前面，这条永远轮不到。把它拖到上面去。")
                )
            }
            let hits = store.journal.hits(of: rule.id)
            return hits == 0
                ? LiveCellContent(String(localized: "还没有"), color: Theme.muted)
                : LiveCellContent(String(localized: "\(hits) 次"))
        },
        LiveColumn(id: "enabled", title: String(localized: "column.enabled"), width: 60, minWidth: 56, maxWidth: 70) { rule, _ in
            LiveCellContent(segments: [], toggle: rule.isEnabled, tooltip: String(localized: "启用这条规则"))
        } onClick: { rule, store in
            store.dispatch(.setMatchRuleEnabled(id: rule.id, enabled: !rule.isEnabled))
        }
    ]

    private static func index(of rule: ProxyMatchRule, _ store: Store) -> Int? {
        store.state.rules.firstIndex { $0.id == rule.id }
    }

    private static func ink(_ rule: ProxyMatchRule) -> NSColor { rule.isEnabled ? Theme.ink : Theme.muted }

    private func menu(for rule: ProxyMatchRule) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem(String(localized: "编辑…"), symbol: "pencil") { editor = .edit(rule) })
        menu.addItem(ActionMenuItem(String(localized: "复制并修改…"), symbol: "plus.square.on.square") { editor = .copy(rule) })
        menu.addItem(ActionMenuItem(
            rule.isEnabled ? String(localized: "停用") : String(localized: "启用"),
            symbol: rule.isEnabled ? "pause.fill" : "play.fill", color: rule.isEnabled ? Theme.observe : Theme.ok
        ) {
            store.dispatch(.setMatchRuleEnabled(id: rule.id, enabled: !rule.isEnabled))
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "上移"), symbol: "arrow.up") { shift(rule, by: -1) })
        menu.addItem(ActionMenuItem(String(localized: "下移"), symbol: "arrow.down") { shift(rule, by: 1) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "删除"), symbol: "trash", color: Theme.block) { remove(rule) })
        return menu
    }

    // MARK: 工具栏

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button { editor = .add } label: { Label("添加规则", systemImage: "plus") }.help("添加规则")
            Button { if let selected { remove(selected) } } label: { Label("删除选中", systemImage: "minus") }
                .disabled(selected == nil).help("删除选中")
            Button { if let selected { editor = .edit(selected) } } label: { Label("编辑选中", systemImage: "pencil") }
                .disabled(selected == nil).help("编辑选中（也可双击，或选中后按 Return）")
            Button { if let selected { editor = .copy(selected) } } label: { Label("复制并修改", systemImage: "plus.square.on.square") }
                .keyboardShortcut("d").disabled(selected == nil).help("复制并修改（⌘D）")
            Button { if let selected { shift(selected, by: -1) } } label: { Label("上移", systemImage: "arrow.up") }
                .disabled(!canShift(by: -1)).help("上移（优先级更高）")
            Button { if let selected { shift(selected, by: 1) } } label: { Label("下移", systemImage: "arrow.down") }
                .disabled(!canShift(by: 1)).help("下移")
            Button { isImporting = true } label: { Label("导入规则", systemImage: "square.and.arrow.down") }.help("导入规则…")
            let remaining = imported.filter { id in store.state.rules.contains { $0.id == id } }
            if !remaining.isEmpty {
                Text("已导入 \(remaining.count) 条").foregroundStyle(.theme(Theme.muted)).padding(.leading, 8).padding(.trailing, 6)
                Button("撤销导入") {
                    store.dispatch(.removeMatchRules(remaining))
                    imported = []
                }
                .buttonStyle(SkyButtonStyle())
            }
            Spacer()
            Text("从上到下，首个命中生效").foregroundStyle(.theme(Theme.muted))
        }
        .buttonStyle(SkyIconButtonStyle())
        .modifier(PaneToolbar())
    }

    private func canShift(by delta: Int) -> Bool {
        guard let selected, let index = Self.index(of: selected, store) else { return false }
        return store.state.rules.indices.contains(index + delta)
    }

    private func shift(_ rule: ProxyMatchRule, by delta: Int) {
        guard let index = Self.index(of: rule, store), store.state.rules.indices.contains(index + delta) else { return }
        move(from: index, to: index + delta)
    }

    private func move(from: Int, to target: Int) {
        var order = store.state.rules.map(\.id)
        guard order.indices.contains(from), order.indices.contains(target) else { return }
        order.insert(order.remove(at: from), at: target)
        store.dispatch(.reorderMatchRules(order))
    }

    /// 删除可用 ⌘Z 撤销:规则原样加回,再恢复原来的次序。
    private func remove(_ rule: ProxyMatchRule) {
        let order = store.state.rules.map(\.id)
        store.dispatch(.removeMatchRule(rule.id))
        selection.remove(rule.id)
        undoManager?.registerUndo(withTarget: store) { store in
            MainActor.assumeIsolated {
                store.dispatch(.addMatchRule(rule))
                store.dispatch(.reorderMatchRules(order))
            }
        }
        undoManager?.setActionName(String(localized: "删除规则"))
    }

    // MARK: 自动旁路

    /// 系统自动维护、排在规则表之前的旁路来源(回环自愈 + 本地代理发现)。
    private var bypassed: [String] {
        let direct = store.state.dynamicOriginExclusion, loop = store.state.loopAutoExclusions
        return direct.identifiers.union(direct.executablePaths).union(loop.identifiers).union(loop.executablePaths).sorted()
    }

    private var bypassNote: some View {
        HStack(spacing: 8) {
            RouteChip(rule: .observe, isShort: true)
            Text("本地代理进程，自动旁路，不受规则影响：").foregroundStyle(.theme(Theme.muted))
            Text(verbatim: bypassed.map { ($0 as NSString).lastPathComponent }.formatted(.list(type: .and, width: .narrow)))
                .font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                .help(bypassed.joined(separator: "\n"))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }
}

/// 分段页底部的工具条外观。
struct PaneToolbar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(.theme(Theme.header))
            .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }
}

/// 「试一下」:选应用、填地址,立刻看到会怎么走、命中第几条。只推演规则表,不发任何请求。
private struct RuleTrialStrip: View {
    let store: Store
    @State private var app = "com.apple.Safari"
    @State private var address = ""

    var body: some View {
        HStack(spacing: 10) {
            Text("试一下").fontWeight(.semibold)
            let known = KnownApp.find(app, store.state)
            AppMenu(store: store, title: known?.name ?? app, path: known?.path, onSelect: { app = $0 }, extra: {}).frame(width: 190)
            Text("访问").foregroundStyle(.theme(Theme.muted))
            TextField(text: $address, prompt: Text(verbatim: String(localized: "例如 www.example.com"))) { Text("访问") }
                .textFieldStyle(.plain)
                .padding(.horizontal, 9)
                .frame(width: 250, height: 30)
                .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 8))
            Image(systemName: "arrow.right").foregroundStyle(.theme(Theme.muted))
            result
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
    }

    /// 「host」「host:port」「https://host/path」都认;没写端口按 443。
    private var target: (host: String, port: UInt16)? {
        let text = address.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let parts = URLComponents(string: text.contains("://") ? text : "https://" + text),
              let host = parts.host, !host.isEmpty else { return nil }
        return (host, parts.port.flatMap(UInt16.init(exactly:)) ?? (parts.scheme == "http" ? 80 : 443))
    }

    @ViewBuilder private var result: some View {
        if let target {
            let state = store.state, index = RuleInspection.firstMatch(app: app, host: target.host, port: target.port, in: state.rules)
            let path = KnownApp.find(app, state)?.path
            if EffectiveAppRule.action(
                forProcess: ProcessID(app), executablePath: path, rules: [],
                loopAutoExclusions: state.loopAutoExclusions, dynamicOriginExclusion: state.dynamicOriginExclusion
            ) == .observe {
                RouteChip(rule: .observe, isShort: true)
                Text("本地代理进程，自动旁路")
            } else {
                RouteChip(rule: index.map { state.rules[$0].action } ?? .direct, isShort: true)
                HStack(spacing: 0) {
                    if let index { Text("命中第 \(index + 1) 条") } else { Text("没有命中规则，默认直连") }
                    // The answer above holds for the app on its own; one started by another app may go elsewhere.
                    if let other = RuleInspection.firstLaunchMatch(before: index, host: target.host, port: target.port, in: state.rules) {
                        let launcher = KnownApp.find(state.rules[other].appPattern, state)?.name ?? state.rules[other].appPattern
                        Text("；由 \(launcher) 启动时命中第 \(other + 1) 条").foregroundStyle(.theme(Theme.muted))
                            .help("；由 \(launcher) 启动时命中第 \(other + 1) 条")
                    }
                }
                .lineLimit(1)
            }
        } else {
            Text("填一个网址，看它会怎么走").foregroundStyle(.theme(Theme.muted))
        }
    }
}
