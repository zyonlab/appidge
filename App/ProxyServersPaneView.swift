import SwiftUI
import Core
import AppFeature

/// 「代理」页:上面选路由模式并画出连接实际经过的路径,下面是每台代理的延迟、出口 IP 和谁在用。
/// UI 只读 state、只 dispatch;探测结果在 ``ProxyHealth``,打开这一页时测一次延迟。
struct ProxyServersPaneView: View {
    var store: Store
    var health: ProxyHealth

    @State private var selection: Set<ProxyServerID> = []
    @State private var showingAdd = false
    @State private var pendingRemoval: ProxyServer?
    /// 改了还没应用的路由;nil = 和正在用的一样。
    @State private var edited: RoutingDraft?

    private var draft: RoutingDraft { edited?.pruned(store.state) ?? RoutingDraft(store.state) }
    private var servers: [ProxyServer] { store.state.proxyServers(leading: draft.members) }
    private var kind: RoutingModeKind { draft.kind }
    private var selected: ProxyServer? { selection.first.flatMap { store.state.proxyServers[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            routing
            table
            toolbar
        }
        .task { health.check(servers) }
        .sheet(isPresented: $showingAdd) { AddProxyServerSheet(store: store, onAdd: { health.check([$0]) }) }
        .confirmationDialog(
            "删除这台代理？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { server in
            Button("删除", role: .destructive) {
                store.dispatch(.removeProxyServer(server.id))
                selection.remove(server.id)
            }
            Button("取消", role: .cancel) {}
        } message: { server in
            let usage = ProxyUsage(server, store.state)
            if usage.isEmpty {
                Text("没有规则在用它。")
            } else {
                Text("有 \(usage.rules) 条规则和 \(usage.connections) 条连接在用它。删除后这些规则会改用当前选中的代理；没有的话，连接会断开，不会改成直连。")
            }
        }
    }

    // MARK: 路由模式

    private var routing: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                SkySegments(options: RoutingModeKind.allCases, title: \.name, selection: kind) { target in
                    edit { $0.select(target, available: servers.map(\.id)) }
                }
                Text(kind.explanation).foregroundStyle(.theme(Theme.muted)).lineLimit(2)
            }
            RoutePath(kind: kind, hops: hops, health: health)
            if !draft.isApplied(in: store.state) { applyBar }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    /// 正在看的和正在用的不一样时才出现。
    private var applyBar: some View {
        HStack(spacing: 10) {
            Text("还没应用，现在用的是「\(RoutingModeKind(store.state.proxyRoutingMode).name)」。应用后只影响新连接。")
                .foregroundStyle(.theme(Theme.muted)).lineLimit(2)
            Spacer(minLength: 0)
            Button("还原") { edited = nil }.buttonStyle(SkyButtonStyle(height: 28))
            Button("应用更改", action: apply).buttonStyle(SkyButtonStyle(prominent: true, height: 28)).disabled(!draft.canApply)
        }
    }

    private var hops: [ProxyServer] {
        let ids = kind == .single ? [draft.activeID].compactMap(\.self) : draft.members
        return ids.compactMap { store.state.proxyServers[$0] }
    }

    /// 改回和正在用的一样,就当没改过。
    private func edit(_ change: (inout RoutingDraft) -> Void) {
        var next = draft
        change(&next)
        edited = next.isApplied(in: store.state) ? nil : next
    }

    private func apply() {
        for action in draft.actions(for: store.state) { store.dispatch(action) }
        edited = nil
    }

    /// 正在用单台时立即换;只是在看单台时先记着,等应用。
    private func use(_ server: ProxyServer) {
        if store.state.proxyRoutingMode == .single {
            store.dispatch(.setActiveProxyServer(server.id))
            edited = nil
        } else {
            edit { $0.activeID = server.id }
        }
    }

    // MARK: 表

    private var table: some View {
        let members = draft.members
        return LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: columns,
            rows: { store, _, _ in store.state.proxyServers(leading: members) },
            allowsMultipleSelection: false,
            emptyTitle: String(localized: "还没有代理服务器"),
            emptyMessage: String(localized: "点下面的「＋」，粘贴一个地址就行。"),
            menu: { servers in servers.first.map(menu) },
            onSelect: { selection = $0 },
            onDelete: { pendingRemoval = $0.first },
            onMove: kind == .single ? nil : move
        ), selection: selection)
        // 可不可拖取决于模式,换模式时重建表格。
        .id(kind)
    }

    private var columns: [LiveColumn<ProxyServer>] {
        let health = health, draft = draft, isSingle = kind == .single
        let isLive = isSingle && store.state.proxyRoutingMode == .single
        return [
            LiveColumn(id: "order", title: isSingle ? "" : String(localized: "参与"), width: 78, minWidth: 70, maxWidth: 90, isVolatile: true) { server, _ in
                if isSingle {
                    let title = isLive ? String(localized: "使用中") : String(localized: "将使用")
                    var content = LiveCellContent(draft.activeID == server.id ? title : "", color: Theme.proxy, pill: Theme.proxyFill)
                    content.isClickable = false
                    return content
                }
                let position = draft.members.firstIndex(of: server.id)
                return LiveCellContent(position.map { "\($0 + 1)" } ?? "", color: Theme.muted, toggle: position != nil,
                                       tooltip: String(localized: "让这台参与路由"))
            } onClick: { server, _ in
                if !isSingle { edit { $0.toggle(server.id) } }
            },
            LiveColumn(id: "address", title: String(localized: "地址"), width: 230, minWidth: 150) { server, _ in
                var segments = [LiveCellContent.Segment(text: "\(server.host):\(server.port)", color: Theme.ink)]
                if let user = server.username, !user.isEmpty { segments.append(.init(text: "  \(user)", color: Theme.muted)) }
                return LiveCellContent(segments: segments, monospaced: true)
            },
            LiveColumn(id: "kind", title: String(localized: "协议"), width: 90, minWidth: 80) { server, _ in
                LiveCellContent(server.kind == .socks5 ? "SOCKS5" : "HTTP")
            },
            LiveColumn(id: "latency", title: String(localized: "延迟"), width: 100, minWidth: 90, isVolatile: true) { server, _ in
                switch health.latency[server.id] {
                case .reachable:
                    LiveCellContent(health.latencyText(server.id) ?? "", color: Theme.ok, icon: SymbolCache.image("circle.fill"), iconTint: Theme.ok)
                case .unreachable:
                    LiveCellContent(String(localized: "连不上"), color: Theme.block, icon: SymbolCache.image("xmark.circle"), iconTint: Theme.block)
                default:
                    LiveCellContent(health.latencyText(server.id) ?? "—", color: Theme.muted)
                }
            },
            LiveColumn(id: "exit", title: String(localized: "出口 IP"), width: 150, minWidth: 110, isVolatile: true) { server, _ in
                health.exitIP[server.id].map { LiveCellContent($0, monospaced: true) }
                    ?? LiveCellContent(String(localized: "查一下"), color: Theme.accent,
                                       tooltip: String(localized: "经这台代理访问 api.ipify.org，看它从哪个地址出网"))
            } onClick: { server, _ in health.checkExitIP([server]) },
            LiveColumn(id: "usage", title: String(localized: "谁在用"), width: 170, minWidth: 130, isVolatile: true) { server, store in
                let usage = ProxyUsage(server, store.state)
                return usage.isEmpty
                    ? LiveCellContent(String(localized: "没有"), color: Theme.muted)
                    : LiveCellContent(String(localized: "\(usage.rules) 条规则，\(usage.connections) 条连接"))
            }
        ]
    }

    private func menu(for server: ProxyServer) -> NSMenu {
        let menu = NSMenu()
        if kind == .single {
            menu.addItem(ActionMenuItem(String(localized: "设为使用中"), symbol: "checkmark.circle", color: Theme.ok) {
                use(server)
            })
        }
        menu.addItem(ActionMenuItem(String(localized: "检测延迟"), symbol: "waveform.path.ecg") { health.check([server]) })
        menu.addItem(ActionMenuItem(String(localized: "查出口 IP"), symbol: "globe") { health.checkExitIP([server]) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "删除…"), symbol: "trash", color: Theme.block) { pendingRemoval = server })
        return menu
    }

    private func move(from: Int, to target: Int) { edit { $0.move(from: from, to: target) } }

    // MARK: 工具栏

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button { showingAdd = true } label: { Label("添加代理服务器", systemImage: "plus") }.help("添加代理服务器")
            Button { pendingRemoval = selected } label: { Label("删除选中", systemImage: "minus") }
                .disabled(selected == nil).help("删除选中")
            Button { if let selected { use(selected) } } label: {
                Label("设为使用中", systemImage: "checkmark.circle")
            }
            .disabled(selected == nil || kind != .single || selected?.id == draft.activeID)
            .help("设为使用中（不指定代理的规则默认走它）")
            Button { health.check(servers) } label: { Label("重新检测", systemImage: "waveform.path.ecg") }
                .disabled(servers.isEmpty).help("重新检测延迟")
            Spacer()
            Text(kind == .single ? "打开这一页时检测一次延迟" : "拖动行调整顺序").foregroundStyle(.theme(Theme.muted))
        }
        .buttonStyle(SkyIconButtonStyle())
        .modifier(PaneToolbar())
    }
}

/// 一台代理被多少规则和活动连接用着。
private struct ProxyUsage {
    let rules: Int
    let connections: Int
    var isEmpty: Bool { rules == 0 && connections == 0 }

    init(_ server: ProxyServer, _ state: AppState) {
        let isDefault = state.isDefaultUpstream(server.id)
        rules = state.rules.count {
            $0.isEnabled && $0.action == .proxied && ($0.proxyServerID.map { $0 == server.id } ?? isDefault)
        }
        let address = "\(server.host):\(server.port)"
        connections = state.connectionLog.count { entry in
            entry.isLive && entry.upstreamLabel?.components(separatedBy: " → ").contains(address) == true
        }
    }
}

/// 一条连接从应用到目标依次经过谁。
private struct RoutePath: View {
    let kind: RoutingModeKind
    let hops: [ProxyServer]
    let health: ProxyHealth

    var body: some View {
        HStack(spacing: 10) {
            endpoint("应用")
            arrow
            if hops.isEmpty {
                Text(kind == .single ? "没有可用代理，走代理的连接会断开" : "还没有选参与的代理").foregroundStyle(.theme(Theme.observe))
            } else if kind == .loadBalance {
                VStack(spacing: 6) { ForEach(hops.prefix(3)) { node($0) } }
                if hops.count > 3 { Text("等 \(hops.count) 台").foregroundStyle(.theme(Theme.muted)) }
            } else {
                ForEach(Array(hops.prefix(4).enumerated()), id: \.element.id) { index, hop in
                    if index > 0 {
                        if kind == .failover { Text("断开时换").foregroundStyle(.theme(Theme.muted)) } else { arrow }
                    }
                    node(hop, isStandby: kind == .failover && index > 0)
                }
                if hops.count > 4 { Text("等 \(hops.count) 台").foregroundStyle(.theme(Theme.muted)) }
            }
            arrow
            endpoint("目标")
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var arrow: some View { Image(systemName: "arrow.right").foregroundStyle(.theme(Theme.muted)) }

    private func endpoint(_ title: LocalizedStringKey) -> some View {
        Text(title).padding(.horizontal, 14).frame(height: 34)
            .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 10))
    }

    private func node(_ server: ProxyServer, isStandby: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(server.host):\(server.port)").font(.system(size: 12, design: .monospaced))
            if let latency = health.latencyText(server.id) {
                Text(verbatim: latency).foregroundStyle(.theme(health.latency[server.id] == .unreachable ? Theme.block : Theme.muted))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(isStandby ? Color.clear : .theme(Theme.proxyFill), in: RoundedRectangle(cornerRadius: 10))
        .overlay { if isStandby { RoundedRectangle(cornerRadius: 10).strokeBorder(.theme(Theme.muted).opacity(0.55)) } }
    }
}

extension RoutingModeKind {
    var name: String {
        switch self {
        case .single: String(localized: "单台")
        case .chain: String(localized: "代理链")
        case .failover: String(localized: "故障转移")
        case .loadBalance: String(localized: "负载均衡")
        }
    }

    var explanation: LocalizedStringKey {
        switch self {
        case .single: "所有走代理的连接都用「使用中」的那台上游。"
        case .chain: "依次穿过每一台，拖动下表的行改顺序。"
        case .failover: "先走第一台，连不上再换下一台。"
        case .loadBalance: "每条新连接在选中的上游之间轮流，分摊流量。"
        }
    }
}

/// 添加代理:粘贴一行地址自动填好,也可以逐项填。
struct AddProxyServerSheet: View {
    var store: Store
    let onAdd: (ProxyServer) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var pasted = ""
    @State private var kind: ProxyKind = .socks5
    @State private var host = ""
    @State private var portText = ""
    @State private var username = ""
    @State private var password = ""

    private var port: UInt16? { UInt16(portText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil } }
    private var trimmedHost: String { host.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        SheetFrame(title: "添加代理服务器", confirm: "添加", canConfirm: !trimmedHost.isEmpty && port != nil, onConfirm: add) {
            SheetRow("粘贴地址") {
                TextField("socks5://127.0.0.1:1080", text: $pasted).textFieldStyle(SheetFieldStyle())
                    .onChange(of: pasted) { fill() }
            }
            if !pasted.isEmpty {
                let isRecognized = ProxyAddress(parsing: pasted) != nil
                Text(isRecognized ? "已识别，填好了" : "还不完整，需要主机和端口")
                    .foregroundStyle(.theme(isRecognized ? Theme.ok : Theme.muted))
                    .padding(.leading, 74)
            }
            SheetRow("协议") {
                SkySegments(
                    options: [ProxyKind.socks5, .httpConnect], title: { $0 == .socks5 ? "SOCKS5" : "HTTP CONNECT" },
                    selection: kind, onSelect: { kind = $0 }
                )
            }
            SheetRow("地址") { TextField("127.0.0.1", text: $host).textFieldStyle(SheetFieldStyle()) }
            SheetRow("端口") { TextField("1080", text: $portText).textFieldStyle(SheetFieldStyle()) }
            SheetRow("用户名") { TextField("可选", text: $username).textFieldStyle(SheetFieldStyle()) }
            SheetRow("密码") {
                SecureField("可选", text: $password).textFieldStyle(SheetFieldStyle())
            }
        }
    }

    private func fill() {
        guard let address = ProxyAddress(parsing: pasted) else { return }
        kind = address.kind
        host = address.host
        portText = String(address.port)
        username = address.username ?? ""
        password = address.password ?? ""
    }

    private func add() {
        guard let port else { return }
        let server = ProxyServer(
            id: ProxyServerID(UUID().uuidString), host: trimmedHost, port: port, kind: kind,
            username: username.isEmpty ? nil : username, password: password.isEmpty ? nil : password
        )
        store.dispatch(.addProxyServer(server))
        onAdd(server)
        dismiss()
    }
}
