import SwiftUI
import Core
import AppFeature

/// 首次进入:认识它 → 允许网络扩展 → 选代理,三步。
/// macOS 强制用户首次去「系统设置」允许一次,第二步把人直接带过去,批准后自动往下走;
/// 第三步先找出本机已在跑的代理,多数人点一下就行。UI 只读 store.state、只 dispatch。
struct OnboardingView: View {
    var store: Store

    enum Step: Int, CaseIterable { case welcome, network, proxy }
    @State private var step: Step = .welcome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isExtensionReady: Bool { store.state.extensionActivation.isRunning }

    var body: some View {
        VStack(spacing: 0) {
            SkyHeader(store: store).frame(height: SkyHeader.height)
            Group {
                switch step {
                case .welcome: WelcomeStep()
                case .network: ExtensionStep(state: store.state.extensionActivation)
                case .proxy: ProxyStep(store: store)
                }
            }
            .frame(maxWidth: 520, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 40)
            .padding(.top, 28)
            footer
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .tint(.theme(Theme.accentFill))
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .background(.theme(Theme.ground))
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: isExtensionReady) { _, isReady in
            if isReady, step == .network { go(to: .proxy) }
        }
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 10) {
            if step != .welcome {
                Button("上一步") { go(to: Step(rawValue: step.rawValue - 1) ?? .welcome) }.buttonStyle(SkyButtonStyle(height: 30))
            }
            Spacer()
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.self) { item in
                    Capsule().fill(.theme(item == step ? Theme.accentFill : Theme.toggleOff)).frame(width: item == step ? 20 : 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("第 \(step.rawValue + 1) 步，共 \(Step.allCases.count) 步")
            Spacer()
            primary
        }
        .padding(.horizontal, 20)
        .frame(height: 58)
        .background(.theme(Theme.bar))
        .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    /// 主按钮永远是这一步真正要做的事;不想现在做,旁边有「以后再说」。
    @ViewBuilder private var primary: some View {
        switch step {
        case .welcome:
            main("开始") { go(to: isExtensionReady ? .proxy : .network) }
        case .network:
            if isExtensionReady {
                main("继续") { go(to: .proxy) }
            } else {
                Button("以后再说") { go(to: .proxy) }.buttonStyle(SkyButtonStyle(height: 30))
                switch store.state.extensionActivation {
                case .needsApproval, .disabled: main("打开系统设置") { SystemSettingsOpener.openExtensionsPane() }
                case .activating: main("安装中…") {}.disabled(true)
                default: main("启用扩展") { SystemExtensionActivator.shared.activate() }.disabled(!store.state.isLicenseActive)
                }
            }
        case .proxy:
            main(store.state.proxyServers.isEmpty ? "先不用代理，开始使用" : "开始使用", finish)
        }
    }

    private func main(_ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(SkyButtonStyle(prominent: true, height: 30)).keyboardShortcut(.defaultAction)
    }

    private func go(to target: Step) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { step = target }
    }

    private func finish() {
        guard store.state.isLicenseActive else { return }
        SystemExtensionActivator.shared.activate() // 幂等:跳过了第二步也在这里兜底提交一次
        store.dispatch(.onboardingCompleted)
        Task { await FilePersistenceStore().save(PersistedConfiguration(from: store.state)) }
    }
}

private struct StepTitle: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 22, weight: .semibold))
            Text(detail).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WelcomeStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 16) {
                BrandIcon(size: 64)
                StepTitle(title: "看清每个应用在往哪里发", detail: "appidge 按应用管理这台 Mac 的网络，不改动应用本身。")
            }
            VStack(alignment: .leading, spacing: 18) {
                point("eye", "谁在联网，一目了然", "每个应用连了哪里、发了多少，都会列出来。新应用第一次联网、突然发出很多数据，会单独记下来。")
                point("arrow.triangle.branch", "每个应用单独决定", "走代理、直连，或者直接拦截。点一条连接就能建规则，马上生效。")
                point("shield", "不会悄悄出岔子", "随时能从菜单栏停止接管，停止或退出后全部恢复直连。代理连不上时，走代理的连接会断开并说明原因，不会偷偷改成直连。")
            }
            Text("连接记录只留在这台 Mac 上。").foregroundStyle(.theme(Theme.muted))
        }
    }

    private func point(_ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(.theme(Theme.accent)).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(detail).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ExtensionStep: View {
    let state: ExtensionActivation

    /// 走到哪了:0 未提交 / 1 等系统设置里允许 / 2 完成。
    private var progress: Int {
        switch state {
        case .active, .activePendingReboot: 2
        case .needsApproval, .disabled: 1
        case .inactive, .activating, .failed: 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            StepTitle(title: "允许网络扩展", detail: "接管流量要靠一个系统扩展。macOS 要求你亲自允许一次。")
            VStack(alignment: .leading, spacing: 0) {
                row(0, "点「启用扩展」", "系统会弹出提示，选「打开系统设置」。")
                row(1, "在系统设置里打开 appidge", "位置：登录项与扩展 → 网络扩展。需要输入开机密码或用触控 ID。")
                row(2, "回到这里", "允许后会自动进入下一步。")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 12))
            if case .failed(let reason) = state {
                Label("安装失败：\(reason)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.theme(Theme.block)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ index: Int, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        let isDone = progress > index || progress == 2, isCurrent = progress == index && !isDone
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(.theme(isDone ? Theme.okFill : isCurrent ? Theme.accentFill : Theme.field))
                if isDone {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.theme(Theme.ok))
                } else {
                    Text(verbatim: "\(index + 1)").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isCurrent ? Color.white : .theme(Theme.muted))
                }
            }
            .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(isCurrent ? .semibold : .regular)
                Text(detail).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 3)
        }
        .padding(14)
        .accessibilityElement(children: .combine)
    }
}

private struct ProxyStep: View {
    var store: Store

    private struct Candidate: Identifiable {
        let proxy: LocalProxyScan.Found
        /// 监听这个端口的程序,查得到就显示名字和图标。
        let executablePath: String?
        var id: LocalProxyScan.Found { proxy }
    }

    @State private var found: [Candidate]?
    @State private var pasted = ""
    @State private var showingForm = false
    @State private var health = ProxyHealth()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StepTitle(title: "用哪台代理", detail: "没有代理也能用：照样能看到谁在联网，也能拦截。以后在「代理」页随时可加。")
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !servers.isEmpty { added }
                    discovered
                    manual
                    if !servers.isEmpty { defaultChoice }
                }
                .padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .task { await scan() }
        .sheet(isPresented: $showingForm) { AddProxyServerSheet(store: store) { health.check([$0]) } }
    }

    private var servers: [ProxyServer] { store.state.orderedProxyServers }

    private var added: some View {
        VStack(spacing: 6) {
            ForEach(servers) { server in
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.theme(Theme.ok))
                    Text(verbatim: "\(server.host):\(server.port)").font(.system(size: 13, design: .monospaced))
                    Text(verbatim: server.kind == .socks5 ? "SOCKS5" : "HTTP").foregroundStyle(.theme(Theme.muted))
                    Spacer()
                    if let latency = health.latencyText(server.id) {
                        Text(verbatim: latency).foregroundStyle(.theme(health.latency[server.id] == .unreachable ? Theme.block : Theme.muted))
                    }
                    Button { store.dispatch(.removeProxyServer(server.id)) } label: { Label("删除", systemImage: "xmark") }
                        .buttonStyle(SkyIconButtonStyle())
                }
                .modifier(OptionCard(isSelected: true))
            }
        }
    }

    @ViewBuilder private var discovered: some View {
        let new = (found ?? []).filter { item in !servers.contains { $0.host == item.proxy.host && $0.port == item.proxy.port } }
        if found == nil {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在找这台 Mac 上的代理…") }.foregroundStyle(.theme(Theme.muted))
        } else if !new.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("在这台 Mac 上找到的").foregroundStyle(.theme(Theme.muted))
                ForEach(new) { item in
                    HStack(spacing: 10) {
                        AppIconView(path: item.executablePath, side: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: Self.name(item.executablePath) ?? String(localized: "系统代理设置")).fontWeight(.medium)
                            Text(verbatim: "\(item.proxy.host):\(item.proxy.port) · \(item.proxy.kind == .socks5 ? "SOCKS5" : "HTTP")")
                                .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
                        }
                        Spacer()
                        Button("使用") { add(item.proxy) }.buttonStyle(SkyButtonStyle(prominent: servers.isEmpty, height: 26))
                    }
                    .modifier(OptionCard())
                }
            }
        }
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(found?.isEmpty == false ? "或者粘贴一个地址" : "粘贴代理地址").foregroundStyle(.theme(Theme.muted))
            HStack(spacing: 8) {
                TextField("socks5://127.0.0.1:1080", text: $pasted).textFieldStyle(SheetFieldStyle()).onSubmit(addPasted)
                Button("添加", action: addPasted).buttonStyle(SkyButtonStyle(height: 30)).disabled(ProxyAddress(parsing: pasted) == nil)
                Button("逐项填写…") { showingForm = true }.buttonStyle(SkyButtonStyle(height: 30))
            }
        }
    }

    // MARK: 默认走法

    /// 兜底规则就是「默认走代理」本身(加第一台代理时 reducer 自动建),删掉它即默认直连。
    private var catchAll: ProxyMatchRule? {
        store.state.rules.first { $0.appPattern == "*" && $0.hostPattern == "*" && $0.portRange == nil && $0.action == .proxied }
    }

    private var defaultChoice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("没单独设置的应用").foregroundStyle(.theme(Theme.muted))
            HStack(spacing: 8) {
                choice("默认走代理", "再把个别应用设成直连", isSelected: catchAll != nil) {
                    guard catchAll == nil else { return }
                    let rule = ProxyMatchRule(id: RuleID("default:catch-all"), appPattern: "*", hostPattern: "*", portRange: nil, action: .proxied)
                    // 新规则会插到最前;兜底必须垫底,否则会盖住已有规则。
                    let order = store.state.rules.map(\.id) + [rule.id]
                    store.dispatch(.addMatchRule(rule))
                    store.dispatch(.reorderMatchRules(order))
                }
                choice("默认直连", "只让你选的应用走代理", isSelected: catchAll == nil) {
                    if let catchAll { store.dispatch(.removeMatchRule(catchAll.id)) }
                }
            }
        }
    }

    private func choice(
        _ title: LocalizedStringKey, _ detail: LocalizedStringKey, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(OptionCard(isSelected: isSelected))
        }
        .buttonStyle(.plain).clickable()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: 动作

    private func scan() async {
        guard found == nil else { return }
        let resolver = LibprocSecCodeProcessIdentityResolver()
        var result: [Candidate] = []
        for proxy in await LocalProxyScan.find(systemProxy: store.state.proxyEnvironment.systemProxy, using: NWLocalProxyProbe()) {
            let isLocal = LocalProxyOriginDiscovery.isLocalLoopback(host: proxy.host)
            let identity = isLocal ? await resolver.identities(forListeningPort: proxy.port).first : nil
            result.append(Candidate(proxy: proxy, executablePath: identity?.process.executablePath))
        }
        found = result
    }

    private func add(_ proxy: LocalProxyScan.Found) {
        add(ProxyServer(id: ProxyServerID(UUID().uuidString), host: proxy.host, port: proxy.port, kind: proxy.kind))
    }

    private func addPasted() {
        guard let address = ProxyAddress(parsing: pasted) else { return }
        add(ProxyServer(
            id: ProxyServerID(UUID().uuidString), host: address.host, port: address.port, kind: address.kind,
            username: address.username, password: address.password
        ))
        pasted = ""
    }

    private func add(_ server: ProxyServer) {
        store.dispatch(.addProxyServer(server))
        health.check([server])
    }

    /// 可执行文件路径 → 应用名(取最外层 .app;命令行程序取文件名)。
    private static func name(_ path: String?) -> String? {
        guard let path else { return nil }
        let app = path.split(separator: "/").first { $0.hasSuffix(".app") }
        return app.map { String($0.dropLast(4)) } ?? (path as NSString).lastPathComponent
    }
}

/// 引导与设置里可选的一张卡片。
struct OptionCard: ViewModifier {
    var isSelected = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 10))
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 10).strokeBorder(.theme(Theme.accent), lineWidth: 1.5) } }
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}
