import SwiftUI
import Core
import AppFeature
import ServiceManagement
import Sparkle

/// 设置窗口的分页;其它界面用 `select()` 指定下次打开时停在哪一页。
enum SettingsPage: String {
    case general, network, reminders, diagnostics, agent, license

    static let storageKey = "settingsPage"
    @MainActor func select() { UserDefaults.standard.set(rawValue, forKey: Self.storageKey) }
}

/// 全局设置(⌘, 打开):通用 / 网络 / 提醒 / 诊断 / 许可证。都是「少改」的项,不占主窗口。
struct SettingsView: View {
    var store: Store
    var agent: AgentCenter
    var updater: SPUUpdater
    var reminders = Reminders.shared
    @AppStorage(SettingsPage.storageKey) private var page = SettingsPage.general.rawValue

    var body: some View {
        TabView(selection: $page) {
            Tab("通用", systemImage: "gearshape", value: SettingsPage.general.rawValue) {
                GeneralSettings(updater: updater).modifier(SettingsForm())
            }
            Tab("网络", systemImage: "network", value: SettingsPage.network.rawValue) { NetworkSettings(store: store).modifier(SettingsForm()) }
            Tab("提醒", systemImage: "bell", value: SettingsPage.reminders.rawValue) {
                ReminderSettingsPage(reminders: reminders).modifier(SettingsForm())
            }
            Tab("诊断", systemImage: "waveform.path.ecg", value: SettingsPage.diagnostics.rawValue) {
                DiagnosticsSettings(store: store).modifier(SettingsForm())
            }
            Tab("MCP", systemImage: "sparkles", value: SettingsPage.agent.rawValue) {
                AgentSettings(store: store, agent: agent).modifier(SettingsForm())
            }
            Tab("许可证", systemImage: "key", value: SettingsPage.license.rawValue) {
                Form { LicenseSettingsView(store: store) }.modifier(SettingsForm())
            }
        }
        .frame(width: 680, height: 670) // 宽:英文的六个标签放得下;高:最长的「诊断」「MCP」默认不用滚动
        .background { ToolbarTabPointer() }
        .tint(.theme(Theme.accentFill))
        .toolbarBackground(.theme(Theme.header), for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
    }
}

/// 设置页共用外观:分组表单铺在天色底上。
struct SettingsForm: ViewModifier {
    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .toggleStyle(SwitchRowStyle())
            .scrollContentBackground(.hidden)
            .foregroundStyle(.theme(Theme.ink))
            .background(.theme(Theme.ground))
    }
}

/// 选项名 + 一句说明,作为一行的左半边。
struct SettingLabel: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    init(_ title: LocalizedStringKey, _ detail: LocalizedStringKey) {
        self.title = title
        self.detail = detail
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.system(size: 12)).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct GeneralSettings: View {
    let updater: SPUUpdater
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    /// 首次默认与 `LanguageBootstrap` 同源跟随系统;改动写入 AppleLanguages 并重启。
    @AppStorage(AppLanguage.storageKey) private var appLanguage: AppLanguage = AppLanguage.defaultLanguage
    @State private var loginItem = SMAppService.mainApp.status
    @State private var loginItemError: String?
    @State private var checksForUpdates = false

    var body: some View {
        Form {
            Section("外观") {
                HStack(spacing: 10) {
                    ForEach(AppAppearance.allCases) { option in swatch(option) }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { loginItem == .enabled }, set: setLoginItem)) {
                    SettingLabel("登录时自动打开", "appidge 没在运行时不会接管流量，规则也不起作用。")
                }
                if loginItem == .requiresApproval {
                    LabeledContent {
                        Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }.clickable()
                    } label: {
                        Text("还要在系统设置的「登录项」里允许").foregroundStyle(.theme(Theme.observe))
                    }
                }
                if let loginItemError {
                    Text(verbatim: loginItemError).font(.system(size: 12)).foregroundStyle(.theme(Theme.block))
                }
                LabeledContent {
                    Picker("语言", selection: $appLanguage) {
                        ForEach(AppLanguage.allCases) { language in Text(language.labelKey).tag(language) }
                    }
                    .labelsHidden().fixedSize().clickable()
                } label: {
                    SettingLabel("语言", "切换语言会重新打开 appidge。")
                }
                .onChange(of: appLanguage) { _, newValue in LanguageBootstrap.switchTo(newValue) }
            }
            Section {
                Toggle("自动检查更新", isOn: Binding(get: { checksForUpdates }, set: {
                    checksForUpdates = $0
                    updater.automaticallyChecksForUpdates = $0
                }))
                LabeledContent {
                    Button("检查更新…") { updater.checkForUpdates() }.clickable()
                } label: {
                    Text("版本 \(AboutView.shortVersion)（构建 \(AboutView.buildVersion)）")
                }
            }
        }
        .onAppear(perform: reload)
        // 用户可能刚在系统设置里改过登录项。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func reload() {
        loginItem = SMAppService.mainApp.status
        checksForUpdates = updater.automaticallyChecksForUpdates
    }

    private func setLoginItem(_ isOn: Bool) {
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        loginItem = SMAppService.mainApp.status
    }

    private func swatch(_ option: AppAppearance) -> some View {
        let isSelected = appearance == option
        return Button {
            appearance = option
            option.apply()
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    if option != .day { Self.gradient(isNight: true) }
                    if option != .night { Self.gradient(isNight: false) }
                }
                .frame(height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text(option.title).fontWeight(isSelected ? .semibold : .regular)
            }
            .padding(6)
            .overlay { if isSelected { RoundedRectangle(cornerRadius: 11).strokeBorder(.theme(Theme.accent), lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).clickable()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func gradient(isNight: Bool) -> LinearGradient {
        LinearGradient(
            stops: Theme.sky(isNight: isNight).map { Gradient.Stop(color: Color(nsColor: $0.color), location: $0.at) },
            startPoint: .leading, endPoint: .trailing
        )
    }
}

private struct NetworkSettings: View {
    let store: Store

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        Text(activation.label).foregroundStyle(.theme(activation.color))
                        if !store.state.extensionActivation.isRunning {
                            if store.state.extensionActivation == .inactive || isFailed {
                                RemedyButton(remedy: .enableExtension).disabled(!store.state.isLicenseActive)
                            } else {
                                RemedyButton(remedy: .openSystemSettings)
                            }
                        }
                    }
                } label: {
                    SettingLabel("系统扩展", "接管流量靠它，首次要在系统设置里允许一次。")
                }
                if case .failed(let reason) = store.state.extensionActivation {
                    Text("扩展加载失败：\(reason)").foregroundStyle(.theme(Theme.block)).fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                ForEach([UDPPolicy.block, .direct, .proxySOCKS5], id: \.self) { policy in udpRow(policy) }
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("UDP / QUIC")
                    Text("走代理的应用发 UDP 时怎么办").font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
                }
            }
            .disabled(!store.state.isLicenseActive)
            // 自动旁路不是黑盒:端口发现和环自愈两个来源都如实列出。
            Section("内置规则") {
                LabeledContent {
                    Text("始终直连").foregroundStyle(.theme(Theme.muted))
                } label: {
                    SettingLabel("本机地址", "127.0.0.1、::1、localhost，不可关闭。")
                }
                bypass("本地代理程序", "自动识别，始终直连，免得代理又绕回它自己。", store.state.dynamicOriginExclusion)
                bypass("检测到转发环的程序", "确认和本地代理是同一个软件，已自动直连。代理更换或退出后会重新判断。", store.state.loopAutoExclusions)
                if store.state.loopAutoExclusions != OriginExclusionDiscovery() {
                    Button("移除") { store.dispatch(.clearLoopExclusions) }
                }
            }
        }
    }

    private func udpRow(_ policy: UDPPolicy) -> some View {
        let isSelected = store.state.udpPolicy == policy, text = Self.udpText(policy)
        return Button { store.dispatch(.setUDPPolicy(policy)) } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16)).foregroundStyle(.theme(isSelected ? Theme.accent : Theme.muted))
                SettingLabel(text.title, text.detail)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).clickable()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func udpText(_ policy: UDPPolicy) -> (title: LocalizedStringKey, detail: LocalizedStringKey) {
        switch policy {
        case .block: ("拦截", "推荐。应用会自动改用 TCP 走代理，不会泄漏访问目标。")
        case .direct: ("直连", "游戏、语音通话需要 UDP 时用。会绕过代理，可能暴露访问目标。")
        case .proxySOCKS5: ("SOCKS5 代理", "代理是 SOCKS5 且支持 UDP 时走它，否则仍然拦截。")
        }
    }

    @ViewBuilder private func bypass(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, _ found: OriginExclusionDiscovery) -> some View {
        let entries = found.identifiers.sorted() + found.executablePaths.sorted()
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SettingLabel(title, detail)
                Text(verbatim: entries.joined(separator: "\n")).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
        }
    }

    private var isFailed: Bool { if case .failed = store.state.extensionActivation { true } else { false } }

    /// 待批准用橙色(需用户行动),失败用红,其余次要灰。
    private var activation: (label: LocalizedStringKey, color: NSColor) {
        switch store.state.extensionActivation {
        case .active: ("已启用", Theme.ok)
        case .activePendingReboot: ("已接管（新版本待重启电脑生效）", Theme.observe)
        case .inactive: ("未接入", Theme.muted)
        case .activating: ("安装中…", Theme.observe)
        case .needsApproval: ("等你允许", Theme.observe)
        case .disabled: ("已停用", Theme.observe)
        case .failed: ("未安装", Theme.block)
        }
    }
}

/// 「诊断」:一眼看出哪一环断了,没过的那项直接给原因和按钮。检查项全部来自已有状态,不额外探测。
private struct DiagnosticsSettings: View {
    let store: Store

    private struct Check {
        let title: LocalizedStringKey
        let isPassing: Bool
        let advice: LocalizedStringKey
        var remedy: TakeoverSummary.Remedy?
    }

    private var checks: [Check] {
        store.state.healthChecks(isStopped: TakeoverStatus.shared.isStopped).map { text($0.check, isPassing: $0.isPassing) }
    }

    private func text(_ check: HealthCheck, isPassing: Bool) -> Check {
        let state = store.state
        return switch check {
        case .extensionEnabled:
            Check(title: "系统扩展已启用", isPassing: isPassing, advice: "扩展没在运行，所有应用都是直连。", remedy: TakeoverSummary(state).remedy)
        case .takingOver where TakeoverStatus.shared.isStopped:
            Check(title: "引擎正在接管", isPassing: isPassing, advice: "你手动停止了接管，所有应用都是直连。", remedy: .resume)
        case .takingOver:
            Check(title: "引擎正在接管", isPassing: isPassing, advice: "引擎出错，部分应用可能连不上。规则仍然有效，没有改成直连。", remedy: .restart)
        case .channel:
            Check(title: "与扩展的通讯正常", isPassing: isPassing,
                  advice: "连不上扩展，规则送不进去，活动列表也是空的。常见于刚升级后；重启接管不管用时请重启电脑。", remedy: .restart)
        case .rulesDelivered:
            Check(title: "规则已送达扩展", isPassing: isPassing, advice: "扩展里的规则和这里不一致，正在自动重发。", remedy: .restart)
        case .extensionCurrent:
            Check(title: "扩展是最新版本", isPassing: isPassing,
                  advice: "正在用旧扩展（运行 \(state.runningExtensionVersion ?? "?")、已安装 \(state.bundledExtensionVersion ?? "?")）。重启接管不管用时请重启电脑。",
                  remedy: .restart)
        case .noOtherTunnel:
            Check(title: "没有其他软件抢占网络", isPassing: isPassing,
                  advice: "其他软件的虚拟网卡也在接管（\(state.tunnelConflictInterfaces.joined(separator: ", "))）。若来自代理软件，请关掉它的 TUN 模式；普通 VPN 可忽略。")
        }
    }

    var body: some View {
        let checks = checks
        let failing = checks.filter { !$0.isPassing }
        Form {
            Section {
                Label(failing.isEmpty ? "一切正常" : "有 \(failing.count) 项需要处理",
                      systemImage: failing.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(.theme(failing.isEmpty ? Theme.ok : Theme.observe))
                ForEach(failing.indices, id: \.self) { index in
                    LabeledContent {
                        if let remedy = failing[index].remedy {
                            RemedyButton(remedy: remedy).disabled(!store.state.isLicenseActive && remedy != .manageLicense)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("未通过：\(Text(failing[index].title))")
                            Text(failing[index].advice).font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                passing(checks.filter(\.isPassing))
            }
            Section("网络出问题时") {
                recovery("重启接管", "升级后不转发流量时用", "重启", TakeoverActions.restart).disabled(!store.state.isLicenseActive)
                if TakeoverStatus.shared.isStopped {
                    recovery("恢复接管", "重新按规则转发流量", "恢复", TransparentProxyController.start).disabled(!store.state.isLicenseActive)
                } else {
                    recovery("停止接管", "所有应用立刻恢复直连", "停止", TransparentProxyController.stop)
                }
                recovery("重置", "移除系统里的代理配置，扩展保持安装", "重置", TransparentProxyController.reset)
            }
            Section("记录") {
                Toggle(isOn: IncognitoMode.binding(store)) {
                    SettingLabel("无痕", "连接只显示在屏幕上，不写进磁盘，关闭无痕或退出后就没了。流量只累计总数。规则和代理照常工作。")
                }
                recovery("删除以前的记录", "连接、事件、各应用的流量和抓包文件", "删除…") { IncognitoMode.askToClear(store) }
                Toggle(isOn: Binding(
                    get: { store.state.isPacketCaptureEnabled && !store.state.isIncognito }, set: { store.dispatch(.setPacketCaptureEnabled($0)) }
                )) {
                    SettingLabel("逐连接抓包（.dmp）", "把每条连接的原始内容存成文件，很占磁盘，也可能包含隐私。查完问题记得关。")
                }
                .disabled(!store.state.isLicenseActive || store.state.isIncognito)
            }
        }
    }

    @ViewBuilder private func passing(_ checks: [Check]) -> some View {
        if !checks.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                ForEach(checks.indices, id: \.self) { index in
                    Label { Text(checks[index].title) } icon: { Image(systemName: "checkmark.circle").foregroundStyle(.theme(Theme.ok)) }
                }
            }
        }
    }

    private func recovery(
        _ title: LocalizedStringKey, _ detail: LocalizedStringKey, _ button: LocalizedStringKey, _ action: @escaping @MainActor () -> Void
    ) -> some View {
        LabeledContent { Button(button) { action() }.clickable() } label: { SettingLabel(title, detail) }
    }
}
