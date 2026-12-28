import SwiftUI
import Core
import AppFeature

/// 「活动」右侧抽屉:这条连接实际怎么走的、断在哪里、该怎么办,并可就地据此建一条精确规则。
struct ConnectionDetail: View {
    var store: Store
    let agent: AgentCenter
    let entry: ConnectionLogEntry
    /// Opens the rule form with this filled in; nothing is added until it is confirmed there.
    let onDraft: (ProxyMatchRule) -> Void
    let onManageProxies: () -> Void
    private var outcome: ConnectionOutcome { ConnectionOutcome(entry) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("流量过程").font(.system(size: 16, weight: .semibold))
            FlowPathView(store: store, entry: entry)
            verdict
            VStack(alignment: .leading, spacing: 5) {
                heading("流量")
                VStack(spacing: 0) { facts }
                    .padding(.horizontal, 12)
                    .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 10))
            }
            ruleButtons
        }
    }

    @ViewBuilder private var verdict: some View {
        let appName = entry.appName(in: store.state.catalog)
        if let failure = entry.insight?.failure {
            Verdict(text: outcome.explanation ?? outcome.title, color: Theme.blockFill) {
                nextSteps {
                    if failure.step == .proxyConnect || failure.step == .proxyHandshake {
                        Button("查看代理", action: onManageProxies).buttonStyle(SkyButtonStyle(height: 28))
                    }
                    analyzeButton
                }
            }
        } else if entry.insight?.detour != nil {
            Verdict(text: outcome.explanation ?? outcome.title, color: Theme.blockFill) {
                nextSteps {
                    if entry.rule == .direct {
                        RouteFixButton(store: store, processID: entry.processID, appName: appName, targets: [RouteTarget(entry)], action: .proxied)
                    }
                    analyzeButton
                }
            }
        } else if entry.isSlowToReply, let connect = entry.insight?.connectMillis, let reply = entry.insight?.firstByteMillis {
            Verdict(
                text: entry.rule == .proxied
                    ? String(localized: "连接只用了 \(connect) 毫秒，回复却等了 \(FlowPathText.duration(reply))：慢在对方，或代理到对方这一段。")
                    : String(localized: "连接只用了 \(connect) 毫秒，回复却等了 \(FlowPathText.duration(reply))：慢在对方。"),
                color: Theme.observeFill
            ) { analyzeButton }
        } else if entry.rule != .block, let text = outcome.explanation {
            Verdict(text: text, color: entry.rule == .observe ? Theme.field : Theme.observeFill) { analyzeButton }
        } else {
            analyzeButton
        }
    }

    /// 一排放不下(英文、长应用名)就上下排。
    private func nextSteps(@ViewBuilder _ buttons: () -> some View) -> some View {
        let buttons = buttons()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(alignment: .leading, spacing: 8) { buttons }
        }
    }

    /// 跟着「怎么回事」走:看完说明,下一步可以自己处理,也可以交给 AI。
    private var analyzeButton: some View {
        AgentAnalyzeButton(agent: agent, help: "复制提示词，发给你的 AI，让它通过 MCP 分析这条连接") {
            AgentText.prompt(for: entry, agent)
        }
        .id(entry.id)
    }

    @ViewBuilder private var facts: some View {
        row("状态") {
            Label(outcome.title, systemImage: outcome.symbol)
                .labelStyle(TightLabelStyle()).foregroundStyle(.theme(outcome.color))
        }
        // 观测行不接管数据通路,字节数测不到。
        row("发送") { value(entry.rule == .observe ? "—" : TrafficFormat.bytes(entry.bytesUp)) }
        row("接收") { value(entry.rule == .observe ? "—" : TrafficFormat.bytes(entry.bytesDown)) }
        if let side = entry.insight?.endedBy {
            row("先断开的一边") { value(side == .app ? String(localized: "应用") : String(localized: "对方")) }
        }
        if entry.insight?.isUDP == true { row("协议") { value("UDP") } }
        // 从首包读到了域名时,规则匹配的仍是实际地址,两个都要看得到。
        if entry.insight?.serverName != nil { row("实际地址") { value(entry.host, monospaced: true) } }
        let chain = entry.launchChain
        if chain.app != nil { row("由谁启动") { value(chain.steps.joined(separator: " › ")) } }
        row("应用标识") { value(entry.processID.value, monospaced: true) }
    }

    private var ruleButtons: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("为这条连接建规则")
            HStack(spacing: 6) {
                ForEach([ProxyRule.proxied, .direct, .block], id: \.self) { action in
                    Button { store.dispatch(.addMatchRule(entry.exactRule(action))) } label: {
                        Text(action == .proxied ? String(localized: "action.proxy") : RuleMenuText.title(action)).frame(maxWidth: .infinity)
                            .foregroundStyle(.theme(action == .block ? Theme.block : Theme.ink))
                    }
                    .buttonStyle(SkyButtonStyle(height: 28))
                }
            }
            if let draft = entry.launcherRule, let launcher = entry.launchChain.app {
                Button { onDraft(draft) } label: {
                    Text("为 \(launcher) 启动的所有程序建规则…").lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(SkyButtonStyle(height: 28))
            }
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).fontWeight(.semibold).foregroundStyle(.theme(Theme.muted))
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 14) {
            Text(title)
            Spacer(minLength: 0)
            content()
        }
        .lineLimit(1)
        .frame(height: 32)
    }

    private func value(_ text: String, monospaced: Bool = false) -> some View {
        Text(text)
            .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 13))
            .foregroundStyle(.theme(Theme.muted))
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(text)
    }
}
