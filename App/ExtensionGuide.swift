import SwiftUI
import Core
import AppFeature

/// 首次引导之后再要允许扩展时用的同一份步骤:允许后自己关掉。
struct ExtensionGuideSheet: View {
    var store: Store
    @Environment(\.dismiss) private var dismiss

    private var state: ExtensionActivation { store.state.extensionActivation }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ExtensionStep(state: state, lastStep: "允许后这里会自动关闭，开始接管。")
            HStack(spacing: 10) {
                Spacer()
                Button("以后再说") { dismiss() }.buttonStyle(SkyButtonStyle(height: 30)).keyboardShortcut(.cancelAction)
                primary.buttonStyle(SkyButtonStyle(prominent: true, height: 30)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .background(.theme(Theme.ground))
        .onChange(of: state.isRunning) { _, isRunning in if isRunning { dismiss() } }
    }

    @ViewBuilder private var primary: some View {
        switch state {
        case .needsApproval, .disabled: Button("打开系统设置") { SystemSettingsOpener.openExtensionsPane() }
        case .activating: Button("安装中…") {}.disabled(true)
        case .active, .activePendingReboot: Button("完成") { dismiss() }
        case .inactive, .failed: Button("启用扩展") { SystemExtensionActivator.shared.activate() }.disabled(!store.state.isLicenseActive)
        }
    }
}

/// 允许网络扩展的三步,首次引导和 ``ExtensionGuideSheet`` 共用。
struct ExtensionStep: View {
    let state: ExtensionActivation
    var lastStep: LocalizedStringKey = "允许后会自动进入下一步。"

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
                row(2, "回到这里", lastStep)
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
