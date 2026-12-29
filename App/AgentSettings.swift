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
                // 写成闭包,不直接传方法:Swift 6.3(Xcode 26)的编译器会在这里崩溃。
                Toggle(isOn: Binding(get: { agent.isEnabled }, set: { agent.setEnabled($0) })) {
                    SettingLabel("让 AI 通过 MCP 排查网络问题", "appidge 打开时，AI 可以查看哪些应用没连上、断在哪一步，再告诉你怎么处理。")
                }
                if let error = agent.startError {
                    Text("没能开启：\(error)").font(.system(size: 12)).foregroundStyle(.theme(Theme.block))
                }
                Text("它看不到：连接日志、流量、连接正常的目标（你用「MCP 分析」选中的除外）、代理地址和密码。它不能：改或删你的规则、换代理、停止接管。它看到的内容会发给对应的 AI 服务。")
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
            LabeledContent {
                Picker("能做什么", selection: access(\.canPropose)) {
                    Text("只能看").tag(false)
                    Text("可以建议规则").tag(true)
                }
                .labelsHidden().fixedSize().clickable()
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
                .buttonStyle(.borderedProminent).clickable()
            } label: {
                SettingLabel("把这段话发给你的 AI", "Codex、Claude Code、Cursor 等都行。它会自己接入，再开始排查。")
            }
            ScrollView {
                Text(verbatim: prompt)
                    .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 100)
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
        [String(localized: """
        帮我排查这台 Mac 上应用连不上网的问题。我在用 appidge，它按我的规则决定每个应用直连、走代理还是拦截，并提供了本机 MCP 服务。
        """), access(connect), String(localized: """
        二、排查（按顺序，不要跳步）
        1. get_status：先看 appidge 自己是否正常。
        2. list_problem_apps：看哪些应用没连上。如果不确定我说的是哪个，先问我。
        3. diagnose_app：看这个应用有哪些目标没连上。没有记录就请我重现一次。
        4. check_target：同样原因的目标挑一个，由它按固定顺序查：本机网络、appidge、DNS、代理、目标、应用。前一步不过就停。它只走规则指定的那条路，不会让该走代理的流量直连。

        三、告诉我结果
        按这四项回答，用简单的话：
        - 结论：照 check_target 给的结论说，没问题就直接说没问题。
        - 依据：查了哪几步，断在哪一步。
        - 我要做什么：照它给的下一步说。
        - 还不确定什么：没查到的、没试的，直接说不确定，不要猜。
        只有结论是「直连不行、走代理行」时才可以建议加规则：有权限用 propose_rule，由我点「添加」；没有权限就告诉我在「规则」页怎么加。
        UDP 被设置拦下时，网页一般会自动改用 TCP，不用管；如果是语音、视频通话或游戏有问题，告诉我去「设置 → 网络」看 UDP 选项，并说明「直连」会绕过代理。
        不要绕过我的代理：不要自己用 curl、dig、ping 或浏览器去连、去解析这些目标，不要建议改成直连，也不要为了测试关掉 appidge 或改系统代理。
        不要让我粘贴日志。
        """)].joined(separator: "\n\n")
    }

    /// 只分析用户选中的一条连接。地址不写进来,AI 用编号去问,给多少仍按权限。
    @MainActor static func prompt(for entry: ConnectionLogEntry, _ agent: AgentCenter) -> String {
        let id = agent.share(entry), app = agent.name(of: entry.processID)
        let connect = AgentConnect(socketPath: agent.socketPath, tool: "diagnose_connection", arguments: ["record_id": id])
        return [String(localized: """
        帮我分析 appidge 里的一条连接。appidge 是这台 Mac 上的应用，按我的规则决定每个应用直连、走代理还是拦截，并提供了本机 MCP 服务。
        这条连接来自 \(app)，编号是 \(id)。
        """), access(connect), String(localized: """
        二、排查（按顺序，不要跳步）
        1. get_status：先看 appidge 自己是否正常。
        2. diagnose_connection：用上面的编号，看这条连接当时的情况。
        3. check_target：用返回的 target_id，由它按固定顺序查：本机网络、appidge、DNS、代理、目标、应用。前一步不过就停。它只走规则指定的那条路，不会让该走代理的流量直连。
        提示编号失效时，请我在「活动」里选中这条连接，再点一次「MCP 分析」。

        三、告诉我结果
        按这四项回答，用简单的话：
        - 结论：照 check_target 给的结论说，没问题就直接说没问题。
        - 依据：查了哪几步，断在哪一步。
        - 我要做什么：照它给的下一步说。
        - 还不确定什么：没查到的、没试的，直接说不确定，不要猜。
        只有结论是「直连不行、走代理行」时才可以建议加规则：有权限用 propose_rule，由我点「添加」；没有权限就告诉我在「规则」页怎么加。
        不要绕过我的代理：不要自己用 curl、dig、ping 或浏览器去连、去解析这些目标，不要建议改成直连，也不要为了测试关掉 appidge 或改系统代理。
        不要让我粘贴日志。
        """)].joined(separator: "\n\n")
    }

    /// 排查用户选中的一个应用。
    @MainActor static func prompt(for app: ProcessID, _ agent: AgentCenter) -> String {
        let name = agent.name(of: app), id = agent.identifier(of: app)
        let connect = AgentConnect(socketPath: agent.socketPath, tool: "diagnose_app", arguments: ["app": agent.query(for: app)])
        return [String(localized: """
        帮我排查 appidge 里的一个应用。appidge 装在这台 Mac 上，按我的规则决定每个应用直连、走代理还是拦截，并提供了本机 MCP 服务。
        要排查的应用是 \(name)，标识是 \(id)。
        """), access(connect), String(localized: """
        二、排查（按顺序，不要跳步）
        1. get_status：先看 appidge 自己是否正常。
        2. diagnose_app：用上面的标识，看它有哪些目标没连上。
        3. check_target：同样原因的目标挑一个，由它按固定顺序查：本机网络、appidge、DNS、代理、目标、应用。前一步不过就停。它只走规则指定的那条路，不会让该走代理的流量直连。
        没有记录时，请我打开这个应用、把出问题的操作再做一遍，然后重新查。

        三、告诉我结果
        按这四项回答，用简单的话：
        - 结论：照 check_target 给的结论说，没问题就直接说没问题。
        - 依据：查了哪几步，断在哪一步。
        - 我要做什么：照它给的下一步说。
        - 还不确定什么：没查到的、没试的，直接说不确定，不要猜。
        只有结论是「直连不行、走代理行」时才可以建议加规则：有权限用 propose_rule，由我点「添加」；没有权限就告诉我在「规则」页怎么加。
        UDP 被设置拦下时，网页一般会自动改用 TCP，不用管；如果是语音、视频通话或游戏有问题，告诉我去「设置 → 网络」看 UDP 选项，并说明「直连」会绕过代理。
        不要绕过我的代理：不要自己用 curl、dig、ping 或浏览器去连、去解析这些目标，不要建议改成直连，也不要为了测试关掉 appidge 或改系统代理。
        不要让我粘贴日志。
        """)].joined(separator: "\n\n")
    }

    private static func access(_ connect: AgentConnect) -> String {
        String(localized: """
        一、接入
        如果你已经有 appidge 的工具（例如 get_status），直接看第二步。否则按你自己是哪种工具，选一种接入：

        Codex：
        \(connect.codex)

        Claude Code：
        \(connect.claudeCode)

        其他工具，加到 MCP 配置里：
        \(connect.config)

        接入后通常要新开会话才能看到工具。如果现在还看不到，就在终端里直接调用，每行一条 JSON-RPC，换掉最后一条就能调用别的工具（check_target 要把 sleep 改成 50）：
        \(connect.direct)

        连不上时，请我确认 appidge 已经打开，并且「设置 → MCP」里的开关是开的。如果是你的沙盒不允许访问这个文件，请向我申请权限。
        """)
    }

    static func tool(_ name: String) -> LocalizedStringKey {
        switch name {
        case "get_status": "看了运行状态"
        case "list_problem_apps": "看了哪些应用没连上"
        case "diagnose_app": "查了"
        case "diagnose_connection": "看了你选的一条连接"
        case "list_rules": "看了规则"
        case "check_target": "按固定步骤查了一个目标"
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
