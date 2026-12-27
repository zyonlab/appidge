import AppKit
import SwiftUI
import Core
import AppFeature

/// 设置 → AI 助手:开关、权限、怎么接进来、它问过什么。
struct AgentSettings: View {
    let store: Store
    let agent: AgentCenter
    @State private var copied: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { agent.isEnabled }, set: agent.setEnabled)) {
                    SettingLabel("允许 AI 助手排查网络问题", "Codex、Claude Code 等可以在 appidge 打开时查看哪些应用没连上、断在哪一步，再告诉你怎么处理。")
                }
                if let error = agent.startError {
                    Text("没能开启：\(error)").font(.system(size: 12)).foregroundStyle(.theme(Theme.block))
                }
                Text("它看不到：连接日志、流量、连接正常的目标、代理地址和密码。它不能：改或删你的规则、换代理、停止接管。它看到的内容会发给对应的 AI 服务。")
                    .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
            }
            if agent.isEnabled {
                permissions
                connect
                history
            }
        }
    }

    private var permissions: some View {
        Section("权限") {
            Picker(selection: access(\.canPropose)) {
                Text("只能看").tag(false)
                Text("可以建议规则").tag(true)
            } label: {
                SettingLabel("能做什么", "建议的规则会显示在主窗口顶部，你点「添加」才生效。")
            }
            Toggle(isOn: access(\.showsHosts)) {
                SettingLabel("让它看到完整的目标地址", store.state.isIncognito
                    ? "无痕中，始终只给主域名。" : "关闭时只给主域名，例如 *.example.com；IP 只说是 IPv4 还是 IPv6。")
            }
            .disabled(store.state.isIncognito)
        }
    }

    private var connect: some View {
        Section("接入") {
            command("Codex", "codex mcp add appidge -- /usr/bin/nc -U \"\(agent.socketPath)\"")
            command("Claude Code", "claude mcp add --scope user appidge -- /usr/bin/nc -U \"\(agent.socketPath)\"")
        }
    }

    private func command(_ name: String, _ text: String) -> some View {
        LabeledContent {
            Button(copied == name ? "已复制" : "复制命令") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = name
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                Text("在终端里运行一次，然后重开它").font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            }
        }
    }

    private var history: some View {
        Section("最近问过什么") {
            if agent.calls.isEmpty {
                Text(agent.clients.isEmpty ? "还没有 AI 助手接进来" : "已接入：\(agent.clients.joined(separator: ", "))").foregroundStyle(.theme(Theme.muted))
            }
            ForEach(agent.calls.prefix(12)) { call in
                HStack(spacing: 8) {
                    Text(verbatim: call.client).fontWeight(.medium).lineLimit(1)
                    Text(AgentText.tool(call.tool))
                    if let subject = call.subject { Text(verbatim: subject).lineLimit(1).truncationMode(.middle) }
                    if call.failed { Text("没成功").foregroundStyle(.theme(Theme.observe)) }
                    Spacer(minLength: 8)
                    Text(call.date, style: .time).monospacedDigit().foregroundStyle(.theme(Theme.muted))
                }
                .font(.system(size: 12))
            }
        }
    }

    private func access(_ key: WritableKeyPath<AgentAccess, Bool>) -> Binding<Bool> {
        Binding(get: { agent.access[keyPath: key] }, set: {
            var access = agent.access
            access[keyPath: key] = $0
            agent.setAccess(access)
        })
    }
}

enum AgentText {
    static func tool(_ name: String) -> LocalizedStringKey {
        switch name {
        case "get_status": "看了运行状态"
        case "list_problem_apps": "看了哪些应用没连上"
        case "diagnose_app": "查了"
        case "list_rules": "看了规则"
        case "test_route": "试了直连和走代理"
        case "propose_rule": "建议了一条规则"
        case "get_proposal": "看了建议的结果"
        default: "想用没有的功能"
        }
    }

    /// 「微信 连 *.example.com 走代理」,显示真实目标。
    static func rule(_ proposal: AgentProposal, _ state: AppState) -> String {
        let app = state.catalog[proposal.processID]?.displayName ?? state.processes[proposal.processID]?.displayName ?? proposal.processID.value
        let host = proposal.host == "*" ? String(localized: "所有目标") : proposal.host
        let target = proposal.port.map { "\(host):\($0)" } ?? host
        return proposal.action == .direct ? String(localized: "\(app) 连 \(target) 直连") : String(localized: "\(app) 连 \(target) 走代理")
    }
}
