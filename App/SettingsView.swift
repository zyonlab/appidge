import SwiftUI
import Core
import AppFeature

/// 直达「系统设置 → 通用 → 登录项与扩展」——系统扩展批准/重新启用都在这个面板。
/// 对齐 Proxifier 的引导顺滑度:告诉用户去哪不如直接带过去。
enum SystemSettingsOpener {
    static func openExtensionsPane() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// 设置窗口的分页;其它界面用 `select()` 指定下次打开时停在哪一页。
enum SettingsPage: String {
    case general, network, diagnostics, license

    static let storageKey = "settingsPage"
    @MainActor func select() { UserDefaults.standard.set(rawValue, forKey: Self.storageKey) }
}

/// 全局设置(⌘, 打开):通用 / 网络 / 诊断 / 许可证。都是「少改」的项,不占主窗口。
struct SettingsView: View {
    var store: Store
    @AppStorage(SettingsPage.storageKey) private var page = SettingsPage.general.rawValue

    var body: some View {
        TabView(selection: $page) {
            Tab("通用", systemImage: "gearshape", value: SettingsPage.general.rawValue) { GeneralSettings().modifier(SettingsForm()) }
            Tab("网络", systemImage: "network", value: SettingsPage.network.rawValue) { NetworkSettings(store: store).modifier(SettingsForm()) }
            Tab("诊断", systemImage: "waveform.path.ecg", value: SettingsPage.diagnostics.rawValue) {
                DiagnosticsSettings(store: store).modifier(SettingsForm())
            }
            Tab("许可证", systemImage: "key", value: SettingsPage.license.rawValue) {
                Form { LicenseSettingsView(store: store) }.modifier(SettingsForm())
            }
        }
        .frame(width: 540, height: 470)
        .tint(.theme(Theme.accentFill))
    }
}

/// 设置页共用外观:分组表单铺在天色底上。
private struct SettingsForm: ViewModifier {
    func body(content: Content) -> some View {
        content
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(.theme(Theme.ground))
    }
}

/// 一段说明文字。
private struct Hint: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system
    /// 首次默认与 `LanguageBootstrap` 同源跟随系统;改动写入 AppleLanguages 并重启。
    @AppStorage(AppLanguage.storageKey) private var appLanguage: AppLanguage = AppLanguage.defaultLanguage

    var body: some View {
        Form {
            Section("外观") {
                HStack(spacing: 10) {
                    ForEach(AppAppearance.allCases) { option in swatch(option) }
                }
            }
            Section {
                Picker("语言", selection: $appLanguage) {
                    ForEach(AppLanguage.allCases) { language in Text(language.labelKey).tag(language) }
                }
                .onChange(of: appLanguage) { _, newValue in LanguageBootstrap.switchTo(newValue) }
                Hint("切换语言会重启 app 后生效。")
            }
        }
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
        .buttonStyle(.plain)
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
                LabeledContent("系统扩展") {
                    HStack(spacing: 8) {
                        let activation = Self.activation(store.state.extensionActivation)
                        Text(activation.label).foregroundStyle(.theme(activation.color))
                        if !store.state.extensionActivation.isRunning {
                            Button("启用") { SystemExtensionActivator.shared.activate() }.disabled(!store.state.isLicenseActive)
                            Button("打开系统设置") { SystemSettingsOpener.openExtensionsPane() }
                        }
                    }
                }
                if case .failed(let reason) = store.state.extensionActivation {
                    Text("扩展加载失败：\(reason)").foregroundStyle(.theme(Theme.block)).fixedSize(horizontal: false, vertical: true)
                } else if !store.state.extensionActivation.isRunning {
                    Hint("流量只有在系统扩展被批准并运行后才会真正被接管——点「启用」，再去「系统设置 → 隐私与安全性」允许。")
                }
            }
            Section("UDP / QUIC") {
                Picker("代理进程的 UDP", selection: Binding(
                    get: { store.state.udpPolicy }, set: { store.dispatch(.setUDPPolicy($0)) }
                )) {
                    Text("拦截止漏").tag(UDPPolicy.block)
                    Text("直连放行").tag(UDPPolicy.direct)
                    Text("SOCKS5 代理").tag(UDPPolicy.proxySOCKS5)
                }
                .disabled(!store.state.isLicenseActive)
                Hint(Self.udpHint(store.state.udpPolicy))
            }
            // 自动旁路不是黑盒:端口发现和环自愈两个来源都如实列出。
            Section("内置规则") {
                LabeledContent("本机地址") { Text("始终直连").foregroundStyle(.theme(Theme.muted)) }
                Hint("本地 / 回环地址（127.0.0.1、::1、localhost）始终直连，不经代理（不可关闭）")
                bypass("识别到的本地代理进程（接管并强制直连，绝不代理回它自己）：", store.state.dynamicOriginExclusion)
                bypass("环检测自愈加入的完全旁路（数据通路彻底不接管，本次运行内有效）：", store.state.loopAutoExclusions)
            }
        }
    }

    @ViewBuilder private func bypass(_ title: LocalizedStringKey, _ found: OriginExclusionDiscovery) -> some View {
        let entries = found.identifiers.sorted() + found.executablePaths.sorted()
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Hint(title)
                Text(verbatim: entries.joined(separator: "\n")).font(.callout.monospaced()).textSelection(.enabled)
            }
        }
    }

    /// 待批准用橙色(需用户行动),失败 / 异常用红,其余次要灰。
    private static func activation(_ state: ExtensionActivation) -> (label: LocalizedStringKey, color: NSColor) {
        switch state {
        case .active: ("已接管", Theme.ok)
        case .activePendingReboot: ("已接管（新版本待重启电脑生效）", Theme.observe)
        case .inactive: ("未接入", Theme.muted)
        case .activating: ("安装中…", Theme.observe)
        case .needsApproval: ("待批准（去系统设置允许）", Theme.observe)
        case .disabled: ("已停用（系统设置 → 登录项与扩展 里开启）", Theme.observe)
        case .failed: ("未安装", Theme.block)
        }
    }

    private static func udpHint(_ policy: UDPPolicy) -> LocalizedStringKey {
        switch policy {
        case .block: "默认：代理进程的 UDP/QUIC 一律拦截，逼 QUIC 回落 TCP 走代理，不泄漏。"
        case .direct: "放行直连：UDP 可用，但绕过代理、可能暴露访问目标（游戏 / VoIP 需要 UDP 时用）。"
        case .proxySOCKS5: "上游是 SOCKS5 时经 UDP ASSOCIATE 真正代理；上游非 SOCKS5 则退回拦截。"
        }
    }
}

/// 「诊断」:一眼看出哪一环断了,旁边就是对应的恢复按钮。检查项全部来自已有状态,不额外探测。
private struct DiagnosticsSettings: View {
    let store: Store

    private var checks: [(title: LocalizedStringKey, isPassing: Bool)] {
        let state = store.state
        return [
            ("系统扩展已启用", state.extensionActivation.isRunning),
            ("引擎正在接管", state.isEngineHealthy && state.extensionActivation.isRunning && !TakeoverStatus.shared.isStopped),
            ("与扩展的通讯正常", !state.isXPCChannelBroken),
            ("规则已送达扩展", state.configFingerprintMismatchStreak == 0),
            ("扩展是最新版本", !state.extensionNeedsRebind),
            ("没有其他软件抢占网络", state.tunnelConflictInterfaces.isEmpty)
        ]
    }

    var body: some View {
        Form {
            Section {
                let failing = checks.count { !$0.isPassing }
                Label(failing == 0 ? "一切正常" : "有 \(failing) 项需要处理",
                      systemImage: failing == 0 ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(.theme(failing == 0 ? Theme.ok : Theme.observe))
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                    ForEach(checks.indices, id: \.self) { index in
                        let check = checks[index]
                        Label {
                            Text(check.title)
                        } icon: {
                            Image(systemName: check.isPassing ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(.theme(check.isPassing ? Theme.ok : Theme.observe))
                        }
                    }
                }
                if store.state.isXPCChannelBroken {
                    Hint("与扩展的通讯通道中断——扩展在运行，但 app 连不上它（常见于刚升级后的注册竞态）。规则推送不到扩展、活动列表收不到连接。点下方「重启接管」修复；若反复出现，请重启电脑。")
                }
                if store.state.extensionNeedsRebind {
                    // swiftlint:disable:next line_length
                    Hint("接管会话绑在旧扩展实例上（运行 \(store.state.runningExtensionVersion ?? "?")、已安装 \(store.state.bundledExtensionVersion ?? "?")）——流量可能被交给僵尸扩展。已自动尝试重绑；若仍异常，点「重启接管」，或重启电脑清理旧扩展。")
                }
            }
            Section("网络出问题时") {
                recovery("重启接管", "升级后不转发流量时用", "重启", TakeoverActions.restart).disabled(!store.state.isLicenseActive)
                recovery("停止接管", "所有应用立刻恢复直连", "停止", TransparentProxyController.stop)
                recovery("重置", "移除系统里的代理配置，扩展保持安装", "重置", TransparentProxyController.reset)
            }
            Section {
                Toggle("逐连接抓包（.dmp）", isOn: Binding(
                    get: { store.state.isPacketCaptureEnabled }, set: { store.dispatch(.setPacketCaptureEnabled($0)) }
                ))
                .disabled(!store.state.isLicenseActive)
                Hint("开启后逐连接把原始字节写进 App Group 容器的 captures/*.dmp（占磁盘、涉隐私）。")
            }
        }
    }

    private func recovery(
        _ title: LocalizedStringKey, _ detail: LocalizedStringKey, _ button: LocalizedStringKey, _ action: @escaping @MainActor () -> Void
    ) -> some View {
        LabeledContent {
            Button(button) { action() }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}
