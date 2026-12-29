import SwiftUI
import Core
import AppFeature

/// 主窗口顶部横幅的共同外观:淡色底 + 彩色图标,文字保持正文色好读。
private struct Banner<Actions: View>: View {
    let symbol: String
    let color: NSColor
    let fill: NSColor
    let text: LocalizedStringKey
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.theme(color))
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions().buttonStyle(SkyButtonStyle(height: 26))
        }
        .font(.system(size: 13))
        .foregroundStyle(.theme(Theme.ink))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.theme(fill))
    }
}

/// AI 建议加一条规则:真实目标给用户看,理由标明是 AI 说的,点了才生效。
struct AgentProposalBanner: View {
    let proposal: AgentProposal
    let state: AppState
    let onAnswer: (Bool) -> Void

    var body: some View {
        // 外来文字一律原样显示,不当格式解析。
        let client = Text(verbatim: proposal.client), rule = Text(verbatim: AgentText.rule(proposal, state)).fontWeight(.semibold)
        let reason = Text(verbatim: proposal.reason).foregroundStyle(.theme(Theme.muted))
        Banner(
            symbol: "sparkles", color: Theme.accent, fill: Theme.proxyFill,
            text: "\(client) 建议加规则：\(rule)\n它的理由：\(reason)"
        ) {
            Button("拒绝") { onAnswer(false) }
            Button("添加") { onAnswer(true) }
        }
    }
}

/// 扩展待批准/被停用时的顶部引导条:一句话 + 直达系统设置按钮。需要用户行动,非错误。
struct ExtensionApprovalBanner: View {
    let text: LocalizedStringKey
    /// nil = 没有步骤可看(例如只差重启电脑)。
    var onShowSteps: (() -> Void)?

    var body: some View {
        Banner(
            symbol: "exclamationmark.circle.fill", color: Theme.observe, fill: Theme.observeFill,
            text: text
        ) {
            if let onShowSteps { Button("查看步骤", action: onShowSteps) }
            Button("打开系统设置") { SystemSettingsOpener.openExtensionsPane() }
        }
    }
}

/// XPC 通道故障告警条:扩展在跑、通道却不可达(升级换血竞态下扩展监听器注册失败)——配置推
/// 不进扩展、活动页收不到任何连接事件,用户此前对此完全无感知(引擎显示 OK)。红色 + 一键
/// 「重启接管」:stop→start 让扩展侧自检判死的坏进程退出重生,重新注册 XPC 服务。
struct XPCChannelBrokenBanner: View {
    let onRestart: () -> Void

    var body: some View {
        Banner(
            symbol: "bolt.horizontal.circle.fill", color: Theme.block, fill: Theme.blockFill,
            text: "连不上网络扩展，规则送不进去，活动列表也收不到连接。常见于刚升级后，点「重启接管」通常能修好；反复出现请重启电脑。"
        ) {
            Button("重启接管", action: onRestart)
        }
    }
}

/// TUN 冲突警示条:接管运行中探测到第三方 TUN 虚拟网卡在活跃路由(带 IPv4 的 utun,
/// 见 Core.AppState.tunnelConflictInterfaces)。双接管层并存时 fake-ip DNS 进黑洞 =
/// 整机断网(2026-07 Clash Party 真实反馈);但普通 VPN 也是带 IPv4 的 utun,无法做归属
/// 断言——所以橙色「提醒」+ 可忽略,不自动阻断。
struct TunnelConflictBanner: View {
    let interfaces: [String]
    let onDismiss: () -> Void

    var body: some View {
        Banner(
            symbol: "exclamationmark.triangle.fill", color: Theme.observe, fill: Theme.observeFill,
            text: "另一个软件的虚拟网卡（\(interfaces.joined(separator: ", "))）也在接管流量。如果是代理软件，请关掉它的 TUN 模式，只留本地端口给 appidge 用，否则可能断网；普通 VPN 可以忽略。"
        ) {
            Button("忽略", action: onDismiss)
        }
    }
}

/// 主动环检测告警条:贴在主窗口顶部。`internal` 供 MainWindow 引用。
struct LoopWarningBanner: View {
    let signature: String
    let onDismiss: () -> Void

    var body: some View {
        Banner(
            symbol: "exclamationmark.triangle.fill", color: Theme.block, fill: Theme.blockFill,
            text: "疑似转发环：\(signature) 连接过于密集。确认是代理程序的会自动直连（见 设置 → 网络），其他应用仍按你的规则走。若反复出现，请检查代理和规则有没有绕成圈。"
        ) {
            Button("忽略", action: onDismiss)
        }
    }
}
