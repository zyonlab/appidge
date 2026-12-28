import SwiftUI
import Core
import AppFeature

/// 添加 / 编辑规则。`editing == nil` = 新增(按三元组去重后置顶);非 nil = 就地编辑、保留位置。
/// `copying` 非 nil = 照着它填好再新增,光标直接停在端口。
struct MatchRuleSheet: View {
    var store: Store
    let editing: ProxyMatchRule?
    let copying: ProxyMatchRule?
    @FocusState private var isPortFocused: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var appPattern: String
    /// 手写标识或通配(`com.google.*`),而不是从列表里选。
    @State private var isCustomApp: Bool
    /// Also what the app starts, such as a python3 run in iTerm.
    @State private var includesLaunched: Bool
    @State private var hostPattern: String
    @State private var portText: String
    @State private var action: ProxyRule
    /// 动作=代理时走哪个上游;nil = 跟随使用中的 / 路由模式。
    @State private var proxyServerID: ProxyServerID?

    /// `draft` fills in a new rule, e.g. from a reminder; nothing is added until the person confirms.
    init(store: Store, editing: ProxyMatchRule?, copying: ProxyMatchRule? = nil, draft: ProxyMatchRule? = nil) {
        self.store = store
        self.editing = editing
        self.copying = copying
        let source = editing ?? copying ?? draft
        let app = source?.appPattern ?? "*"
        _appPattern = State(initialValue: app)
        _isCustomApp = State(initialValue: app != "*" && KnownApp.find(app, store.state) == nil)
        _includesLaunched = State(initialValue: source?.includesLaunched ?? false)
        _hostPattern = State(initialValue: source.map { $0.hostPattern == "*" ? "" : $0.hostPattern } ?? "")
        _portText = State(initialValue: source?.portRange.map(PortText.format) ?? "")
        _action = State(initialValue: source?.action ?? .proxied)
        _proxyServerID = State(initialValue: source?.proxyServerID)
    }

    private var canSave: Bool {
        guard !app.isEmpty, case .some(let range) = PortText.parse(portText) else { return false }
        return copying.map { !$0.hasSameScope(as: rule(range)) } ?? true
    }

    private func rule(_ range: ClosedRange<UInt16>?) -> ProxyMatchRule {
        ProxyMatchRule(
            id: RuleID(UUID().uuidString), appPattern: app, hostPattern: host, portRange: range, action: action,
            // 只有代理动作带上游;切到直连 / 拦截时清掉,避免残留误导。
            proxyServerID: action == .proxied ? proxyServerID : nil,
            includesLaunched: includesLaunched && app != "*"
        )
    }

    private var app: String { appPattern.trimmingCharacters(in: .whitespaces) }
    private var host: String {
        let trimmed = hostPattern.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "*" : trimmed
    }

    var body: some View {
        SheetFrame(
            title: copying != nil ? "复制规则" : editing == nil ? "添加规则" : "编辑规则",
            confirm: editing == nil ? "添加" : "保存", canConfirm: canSave, onConfirm: save
        ) {
            SheetRow("应用") {
                let known = KnownApp.find(appPattern, store.state)
                AppMenu(
                    store: store,
                    title: isCustomApp ? String(localized: "按标识匹配")
                        : appPattern == "*" ? String(localized: "任意应用") : known?.name ?? appPattern,
                    path: isCustomApp ? nil : known?.path,
                    onSelect: { appPattern = $0; isCustomApp = false },
                    extra: {
                        Button("任意应用") { appPattern = "*"; isCustomApp = false }
                        Button("按标识匹配…") { isCustomApp = true; if appPattern == "*" { appPattern = "" } }
                        Divider()
                    }
                )
            }
            if isCustomApp {
                SheetRow("标识") { TextField("com.google.* 或进程名", text: $appPattern).textFieldStyle(SheetFieldStyle()) }
            }
            if app != "*" {
                SheetRow("") {
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("包括它启动的程序", isOn: $includesLaunched).toggleStyle(.checkbox).clickable()
                        Text("例如在终端里运行的 curl、git、python3，隔了几层也算。")
                            .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
                    }
                }
            }
            SheetRow("目标") { TextField("留空表示所有目标，或 *.google.com", text: $hostPattern).textFieldStyle(SheetFieldStyle()) }
            SheetRow("端口") { TextField("留空表示任意，或 443，或 80-443", text: $portText).textFieldStyle(SheetFieldStyle()).focused($isPortFocused) }
            SheetRow("动作") {
                SkySegments(options: [ProxyRule.proxied, .direct, .block], title: RuleMenuText.shortTitle, selection: action) { action = $0 }
            }
            if action == .proxied {
                SheetRow("代理") {
                    Picker("代理服务器", selection: $proxyServerID) {
                        Text("默认（跟随使用中）").tag(ProxyServerID?.none)
                        ForEach(store.state.orderedProxyServers) { server in
                            Text(verbatim: "\(server.host):\(server.port)").tag(ProxyServerID?.some(server.id))
                        }
                    }
                    .labelsHidden().clickable()
                }
            }
            if copying != nil {
                Text("改应用、目标或端口后就能添加。新规则排在最上面，原来那条不变。")
                    .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            }
        }
        .onAppear { isPortFocused = copying != nil }
    }

    private func save() {
        guard case .some(let range) = PortText.parse(portText) else { return }
        let rule = rule(range)
        if let editing {
            store.dispatch(.updateMatchRule(
                id: editing.id, appPattern: app, hostPattern: host, portRange: range, action: action,
                proxyServerID: rule.proxyServerID, includesLaunched: rule.includesLaunched
            ))
        } else {
            store.dispatch(.addMatchRule(rule))
        }
        dismiss()
    }
}

enum PortText {
    static func format(_ range: ClosedRange<UInt16>) -> String {
        range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound)-\(range.upperBound)"
    }

    /// 双层可选:外层 nil = 输入非法;内层 nil = 任意端口。
    static func parse(_ text: String) -> ClosedRange<UInt16>?? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .some(nil) }
        let parts = trimmed.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 1, let port = UInt16(parts[0]) { return .some(port...port) }
        if parts.count == 2, let low = UInt16(parts[0]), let high = UInt16(parts[1]), low <= high { return .some(low...high) }
        return nil
    }
}

/// 规则里能直接选的应用:扫描到的和见过流量的。
struct KnownApp: Identifiable, Equatable {
    let id: String
    let name: String
    let path: String?

    static func all(_ state: AppState) -> [KnownApp] {
        state.processes.values
            .map { KnownApp(id: $0.id.value, name: $0.displayName, path: $0.executablePath) }
            .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    static func find(_ identifier: String, _ state: AppState) -> KnownApp? {
        let id = ProcessID(identifier)
        if let entry = state.catalog[id] { return KnownApp(id: identifier, name: entry.displayName, path: entry.executablePath) }
        return state.processes[id].map { KnownApp(id: identifier, name: $0.displayName, path: $0.executablePath) }
    }

    /// Whom a rule is for, in words.
    static func name(of rule: ProxyMatchRule, _ state: AppState) -> String {
        if rule.appPattern == "*" { return String(localized: "任意应用") }
        let name = find(rule.appPattern, state)?.name ?? rule.appPattern
        return rule.includesLaunched ? String(localized: "\(name) 和它启动的程序") : name
    }
}

/// 选应用的下拉;列表在点开时才生成。
struct AppMenu<Extra: View>: View {
    let store: Store
    let title: String
    let path: String?
    let onSelect: (String) -> Void
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        Menu {
            extra()
            ForEach(KnownApp.all(store.state)) { app in
                Button { onSelect(app.id) } label: {
                    if let icon = app.path.flatMap(AppIconCache.image) { Image(nsImage: icon) }
                    Text(verbatim: app.name)
                }
            }
        } label: {
            HStack(spacing: 7) {
                AppIconView(path: path, side: 18)
                Text(verbatim: title).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)).foregroundStyle(.theme(Theme.muted))
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain).clickable()
        .menuIndicator(.hidden)
    }
}

// MARK: - 弹窗骨架(规则与代理共用)

struct SheetFrame<Content: View>: View {
    let title: LocalizedStringKey
    let confirm: LocalizedStringKey
    let canConfirm: Bool
    let onConfirm: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 16, weight: .semibold)).padding(.bottom, 4)
            content()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(SkyButtonStyle(height: 28))
                Button(confirm, action: onConfirm).keyboardShortcut(.defaultAction)
                    .buttonStyle(SkyButtonStyle(prominent: true, height: 28)).disabled(!canConfirm)
            }
            .padding(.top, 8)
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .padding(20)
        .frame(width: 430)
        .background(.theme(Theme.drawer))
    }
}

struct SheetRow<Content: View>: View {
    let title: LocalizedStringKey
    let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).lineLimit(1).fixedSize().frame(width: 76, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 30)
    }
}

struct SheetFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View { // swiftlint:disable:this identifier_name
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 8))
    }
}
