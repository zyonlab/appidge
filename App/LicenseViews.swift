import SwiftUI
import AppFeature
import Core

/// 「许可证」设置面板。**只读 State、只 dispatch Action**——网络与 Keychain 都在 Store 的
/// effect handler（注入协议）里，View 不碰。购买只打开官网/托管结账页；v1 用户从确认邮件
/// 复制 key 回来粘贴激活，无浏览器回跳自动灌 key。授权服务故障绝不阻塞其它设置或接管路径。
struct LicenseSettingsView: View {
    var store: Store
    @State private var keyInput: String = ""

    var body: some View {
        Section("许可证") {
            statusRow
            switch store.state.licensePhase {
            case .licensed, .validating, .gracePeriod, .deactivating:
                activeDetails
            case .trial, .trialExpired:
                trialDetails
            case .unlicensed, .activating, .revoked, .expired, .recoverableError:
                activationControls
            }
        }
    }

    /// 试用态（试用中/已到期）：一句说明 + 复用未激活时的凭证输入/购买控件。剩余天数在 `statusRow`
    /// 经 `display(_:)` 展示，这里不重复列。`.trial`/`.trialExpired` 是 Core 新增相位（待集成后编译）。
    @ViewBuilder
    private var trialDetails: some View {
        Text("试用期内可使用全部功能；购买许可证解除限制并支持后续更新。")
            .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            .fixedSize(horizontal: false, vertical: true)
        activationControls
    }

    private var statusRow: some View {
        LabeledContent("状态") {
            HStack(spacing: 8) {
                let display = Self.display(store.state.licensePhase)
                Text(display.label).foregroundStyle(.theme(display.color))
                if store.state.licensePhase == .activating
                    || store.state.licensePhase == .validating
                    || store.state.licensePhase == .deactivating {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var activeDetails: some View {
        if let info = store.state.license {
            LabeledContent("激活数") {
                Text(Self.activationsText(used: info.activations, limit: info.activationLimit))
            }
            if let expiresAt = info.expiresAt {
                LabeledContent("到期") { Text(expiresAt, style: .date) }
            } else {
                LabeledContent("类型") { Text("买断（永久）") }
            }
        }
        HStack(spacing: 8) {
            Button("刷新校验") { store.dispatch(.licenseValidateRequested(now: Date())) }.clickable()
            Button("本机停用", role: .destructive) { store.dispatch(.licenseDeactivateRequested) }.clickable()
        }
        .controlSize(.small)
        .disabled(store.state.licensePhase == .validating || store.state.licensePhase == .deactivating)
        Text("「本机停用」释放一个激活名额，便于换机后在新机激活。授权信息保存在系统钥匙串。")
            .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var activationControls: some View {
        errorHintView
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let isActivating = store.state.licensePhase == .activating
        HStack(spacing: 8) {
            TextField(text: $keyInput, prompt: Text("粘贴 license key")) { Text("许可证") }.labelsHidden().textFieldStyle(SheetFieldStyle()).disabled(isActivating)
            Button("激活") { store.dispatch(.licenseActivateRequested(licenseKey: trimmed)) }
                .buttonStyle(SkyButtonStyle(prominent: true, height: 30))
                .disabled(trimmed.count < 8 || isActivating)
        }
        let canRevalidate = store.state.licensePhase == .expired && store.state.license != nil
        if canRevalidate || !LicenseBuildConfig.checkoutURL.isEmpty {
            HStack(spacing: 8) {
                if !LicenseBuildConfig.checkoutURL.isEmpty {
                    Button("购买许可证") { store.dispatch(.licensePurchaseRequested(checkoutURL: LicenseBuildConfig.checkoutURL)) }.clickable()
                }
                if canRevalidate {
                    Button("重新校验") { store.dispatch(.licenseValidateRequested(now: Date())) }.clickable()
                }
            }
        }
        // 文案不写死支付商名字：Polar→Creem 迁移时这里漏改，界面上留了半年错的商户名。
        // 「确认邮件 / 客户门户」对任何 MoR 都成立，换商户不必再改 UI 与译文。
        Text("购买后从确认邮件或客户门户复制 license key，粘贴到上方激活。")
            .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var errorHintView: some View {
        if case .recoverableError(let code) = store.state.licensePhase {
            Text(Self.errorHint(code)).font(.system(size: 12)).foregroundStyle(.theme(Theme.block))
                .fixedSize(horizontal: false, vertical: true)
        } else if store.state.licensePhase == .revoked {
            Text("此许可证已被吊销（退款/拒付）。如有疑问请通过退款政策页的联系入口联系我们。")
                .font(.system(size: 12)).foregroundStyle(.theme(Theme.block)).fixedSize(horizontal: false, vertical: true)
        } else if store.state.licensePhase == .expired {
            Text("此许可证已过期。续订后可重新激活。")
                .font(.system(size: 12)).foregroundStyle(.theme(Theme.block)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func display(_ phase: LicensePhase) -> (label: LocalizedStringKey, color: NSColor) {
        switch phase {
        case .licensed: ("已授权", Theme.ok)
        case .validating: ("校验中…", Theme.muted)
        case .gracePeriod: ("离线宽限中（暂时联系不上授权服务，仍可使用）", Theme.observe)
        case .deactivating: ("停用中…", Theme.muted)
        case .activating: ("激活中…", Theme.muted)
        case .unlicensed: ("未激活", Theme.muted)
        case .revoked: ("已吊销", Theme.block)
        case .expired: ("已过期", Theme.block)
        case .recoverableError: ("激活未完成", Theme.observe)
        // Core 新增试用相位（待集成后编译）：试用中显示剩余天数，到期显示已结束。
        case .trial(let days): ("试用 · 剩 \(days) 天", Theme.accent)
        case .trialExpired: ("试用已结束", Theme.block)
        }
    }

    private static func activationsText(used: Int, limit: Int?) -> String {
        guard let limit else { return "\(used) / 无限" }
        return "\(used) / \(limit)"
    }

    private static func errorHint(_ code: String) -> LocalizedStringKey {
        switch code {
        case "activationLimit": "激活名额已用尽：请在其它设备「本机停用」后再试，或联系支持。"
        case "invalidLicense": "license key 无效：请核对是否从确认邮件完整复制。"
        default: "暂时无法连接授权服务，请检查网络后重试。"
        }
    }
}

/// 未授权时的主窗口 capability gate。它只暴露激活、恢复校验、购买与设置入口；代理启动、
/// 规则编辑和其它付费界面完全不构建，避免仅靠按钮约定造成绕过。
struct LicenseGateView: View {
    var store: Store
    @State private var keyInput = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 18) {
            BrandIcon(size: 88)
            Text("激活 Appidge").font(.title2).bold()
            Text(statusText)
                .foregroundStyle(.theme(statusColor))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            TextField("粘贴 license key", text: $keyInput)
                .textFieldStyle(SheetFieldStyle())
                .frame(maxWidth: 420)
                .disabled(store.state.licensePhase == .activating)

            HStack(spacing: 10) {
                let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("激活") {
                    store.dispatch(.licenseActivateRequested(licenseKey: trimmed))
                }
                .buttonStyle(SkyButtonStyle(prominent: true, height: 30))
                .disabled(trimmed.count < 8 || store.state.licensePhase == .activating)

                if store.state.licensePhase == .expired, store.state.license != nil {
                    Button("重新校验") {
                        store.dispatch(.licenseValidateRequested(now: Date()))
                    }
                    .disabled(store.state.licensePhase == .validating)
                }

                if !LicenseBuildConfig.checkoutURL.isEmpty {
                    Button("购买许可证") {
                        store.dispatch(.licensePurchaseRequested(checkoutURL: LicenseBuildConfig.checkoutURL))
                    }
                }
            }

            if store.state.licensePhase == .activating || store.state.licensePhase == .validating {
                ProgressView().controlSize(.small)
            }

            Button("打开设置与恢复工具") { openSettings() }
                .buttonStyle(.link).clickable()
        }
        .buttonStyle(SkyButtonStyle(height: 30))
        .padding(40)
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .foregroundStyle(.theme(Theme.ink))
        .background(.theme(Theme.ground))
    }

    private var statusText: LocalizedStringKey {
        switch store.state.licensePhase {
        case .unlicensed: "输入购买后获得的许可证密钥，激活后才能启动网络接管与编辑规则。"
        case .activating: "正在激活许可证…"
        case .revoked: "此许可证已被吊销。你可以输入新的许可证密钥，或联系支持。"
        case .expired: "许可证已过期或离线宽限已耗尽。联网后可重新校验，续订后会恢复。"
        case .recoverableError: "激活未完成，请检查密钥或网络后重试。"
        case .validating: "正在重新校验许可证…"
        case .licensed, .gracePeriod, .deactivating: "许可证已激活。"
        // Core 新增试用相位（待集成后编译）。`.trial` 期 isLicenseActive 为真、不会走到本门；
        // `.trialExpired` 期落到此门，提示试用结束并引导购买/输入凭证。
        case .trial: "试用中，可使用全部功能。"
        case .trialExpired: "试用期已结束。购买许可证后可继续使用全部功能，或粘贴已购买的许可证密钥。"
        }
    }

    private var statusColor: NSColor {
        switch store.state.licensePhase {
        case .revoked, .expired, .trialExpired: Theme.block
        case .recoverableError: Theme.observe
        default: Theme.muted
        }
    }
}

/// 启动瞬间的占位页：授权/试用相位尚未从 Keychain/锚点恢复落定（`isLicensePhaseResolved`
/// 为假）时渲染。只有品牌图标、零文案零输入——它存在的意义就是**不让授权门在落定前闪现**
/// （试用期用户看到"输入许可证"锁屏一闪而过，观感像误锁）。frame 与 ``LicenseGateView``
/// 一致，落定后切到门/主窗口不跳尺寸。
struct LicensePhaseResolvingView: View {
    var body: some View {
        BrandIcon(size: 88)
            .frame(minWidth: 640, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
            .background(.theme(Theme.ground))
            .accessibilityHidden(true)
    }
}
