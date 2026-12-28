import AppKit
import SwiftUI
import Core
import AppFeature

/// 设置 → MCP:开关、给 AI 的提示词、权限、它问过什么。
struct AgentSettings: View {
    let store: Store
    let agent: AgentCenter
    @State private var isCopied = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { agent.isEnabled }, set: agent.setEnabled)) {
                    SettingLabel("让 AI 通过 MCP 排查网络问题", "appidge 打开时，AI 可以查看哪些应用没连上、断在哪一步，再告诉你怎么处理。")
                }
                if let error = agent.startError {
                    Text("没能开启：\(error)").font(.system(size: 12)).foregroundStyle(.theme(Theme.block))
                }
                Text("它看不到：连接日志、流量、连接正常的目标、代理地址和密码。它不能：改或删你的规则、换代理、停止接管。它看到的内容会发给对应的 AI 服务。")
                    .font(.system(size: 12)).foregroundStyle(.theme(Theme.muted)).fixedSize(horizontal: false, vertical: true)
            }
            if agent.isEnabled {
                connect
                permissions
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
        let prompt = AgentText.prompt(AgentConnect(socketPath: agent.socketPath))
        return Section {
            LabeledContent {
                Button(isCopied ? "已复制" : "复制提示词") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    isCopied = true
                }
                .buttonStyle(.borderedProminent)
            } label: {
                SettingLabel("把这段话发给你的 AI", "Codex、Claude Code、Cursor 等都行。它会自己接入，再开始排查。")
            }
            ScrollView {
                Text(verbatim: prompt)
                    .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 190)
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
    /// 整段发给 AI 就能用:先接入,再按步骤排查。
    static func prompt(_ connect: AgentConnect) -> String {
        String(localized: """
        帮我排查这台 Mac 上应用连不上网的问题。我在用 appidge，它按我的规则决定每个应用直连、走代理还是拦截，并提供了本机 MCP 服务。

        一、接入
        如果你已经有 appidge 的工具（例如 get_status），直接看第二步。否则按你自己是哪种工具，选一种接入：

        Codex：
        \(connect.codex)

        Claude Code：
        \(connect.claudeCode)

        其他工具，加到 MCP 配置里：
        \(connect.config)

        接入后通常要新开会话才能看到工具。如果现在还看不到，就在终端里直接调用，每行一条 JSON-RPC，换掉最后一条就能调用别的工具（test_route 要把 sleep 改成 35）：
        \(connect.direct)

        连不上时，请我确认 appidge 已经打开，并且「设置 → MCP」里的开关是开的。如果是你的沙盒不允许访问这个文件，请向我申请权限。

        二、排查
        1. get_status：先看 appidge 自己是否正常。
        2. list_problem_apps：看哪些应用没连上。如果不确定我说的是哪个，先问我。
        3. diagnose_app：看这个应用断在哪一步、命中了哪条规则。没有记录就请我重现一次。
        4. test_route：对连不上的目标，比较直连和走代理哪个能通。

        三、告诉我结果
        用简单的话说明原因和怎么处理。如果换一种走法能通，有权限就用 propose_rule 提建议，由我在 appidge 里点「添加」；没有权限就告诉我在「规则」页怎么加。两种走法都不通时，说明问题不在规则，再看代理软件、网站或本机网络。
        不要让我粘贴日志，也不要自己改系统代理或关掉 appidge。
        """)
    }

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
