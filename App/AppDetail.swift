import SwiftUI
import Core
import AppFeature

/// 「应用」右侧抽屉:哪里没连成、为什么,连过哪些目标,以及「排查这个应用」。
struct AppDetail: View {
    var store: Store
    let agent: AgentCenter
    let processID: ProcessID
    let onShowConnection: (ConnectionLogEntry) -> Void
    let onManageProxies: () -> Void

    /// 与应用页底部选的时间段一致。
    @AppStorage("usagePeriod") private var period = UsagePeriod.today

    private var process: MonitoredProcess? { store.state.processes[processID] }
    private var name: String { process?.displayName ?? store.state.catalog[processID]?.displayName ?? processID.value }

    var body: some View {
        let destinations = AppDestination.list(for: processID, in: store.state.connectionLog, since: AppsPaneView.problemWindowStart)
        let check = store.state.appCheck.flatMap { $0.processID == processID ? $0 : nil }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                AppIconView(path: process?.executablePath, side: 24)
                Text(verbatim: name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
            }
            .padding(.trailing, 30)
            let launchers = LaunchChain.apps(startingAnyOf: store.state.connectionLog, processID)
            if !launchers.isEmpty {
                Text("由 \(launchers.formatted(.list(type: .and, width: .narrow))) 启动").foregroundStyle(.theme(Theme.muted))
            }
            UsageGrid(store.journal.usage(of: processID, in: period), title: UsageText.title(period))
            if store.state.isIncognito {
                Text("无痕中，新的流量只计入总数，不计到应用").font(.system(size: 12)).foregroundStyle(.theme(Theme.muted))
            }
            if check == nil {
                ForEach(AppDestination.problemGroups(destinations), id: \.first?.id) { problem($0) }
            }
            AppCheckPanel(store: store, agent: agent, processID: processID, appName: name, check: check, onManageProxies: onManageProxies)
            VStack(alignment: .leading, spacing: 5) {
                Text("连过的目标").fontWeight(.semibold).foregroundStyle(.theme(Theme.muted))
                if destinations.isEmpty {
                    Text("最近 24 小时没有记录到连接").foregroundStyle(.theme(Theme.muted))
                }
                LazyVStack(spacing: 0) {
                    ForEach(destinations) { DestinationRow(destination: $0, onOpen: onShowConnection) }
                }
            }
        }
    }

    /// 原因相同的失败合成一条。
    private func problem(_ group: [AppDestination]) -> some View {
        let entry = group[0].latest, outcome = ConnectionOutcome(entry)
        let reason = outcome.explanation ?? outcome.title
        // 走错路的连接多半照样能用,不能说没连成。
        let text = entry.insight?.detour == nil
            ? String(localized: "\(group.count) 个目标没连成。\(reason)") : String(localized: "\(group.count) 个目标没按规则走。\(reason)")
        return Verdict(text: text, color: Theme.blockFill) {
            if entry.insight?.detour != nil, entry.rule == .direct {
                RouteFixButton(
                    store: store, processID: processID, appName: name,
                    targets: group.map { RouteTarget($0.latest) }, action: .proxied
                )
            } else if entry.insight?.failure?.step == .proxyConnect || entry.insight?.failure?.step == .proxyHandshake {
                Button("查看代理", action: onManageProxies).buttonStyle(SkyButtonStyle(height: 28))
            }
        }
    }
}

private struct DestinationRow: View {
    let destination: AppDestination
    let onOpen: (ConnectionLogEntry) -> Void
    @State private var isHovering = false

    var body: some View {
        let entry = destination.latest
        Button { onOpen(entry) } label: {
            VStack(spacing: 3) {
                HStack(spacing: 10) {
                    Text(verbatim: "\(entry.displayHost):\(entry.port)")
                        .font(.system(size: 12, design: .monospaced)).truncationMode(.middle)
                    Spacer(minLength: 0)
                    RouteChip(rule: entry.rule, kind: entry.proxyKind, isBypassed: entry.insight?.detour != nil)
                }
                HStack(spacing: 10) {
                    Text(verbatim: traffic(entry)).foregroundStyle(.theme(Theme.muted)).monospacedDigit()
                    Spacer(minLength: 0)
                    if entry.problem != nil {
                        Text(verbatim: ConnectionOutcome(entry).title).foregroundStyle(.theme(Theme.block))
                    } else {
                        Text("\(destination.count) 次").foregroundStyle(.theme(Theme.muted))
                    }
                }
            }
            .lineLimit(1)
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(isHovering ? .theme(Theme.hover) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).clickable()
        .onHover { isHovering = $0 }
        .help("查看最近一次的流量过程")
        .overlay(alignment: .bottom) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    private func traffic(_ entry: ConnectionLogEntry) -> String {
        entry.rule == .observe ? String(localized: "不统计流量")
            : "↑ \(TrafficFormat.bytes(destination.bytesUp))   ↓ \(TrafficFormat.bytes(destination.bytesDown))"
    }
}

/// 「排查这个应用」:开始记录 → 重做出错的操作 → 按现在的规则试一次,给出结论。
private struct AppCheckPanel: View {
    var store: Store
    let agent: AgentCenter
    let processID: ProcessID
    let appName: String
    let check: AppCheck?
    let onManageProxies: () -> Void

    var body: some View {
        switch check?.phase {
        case nil:
            startButtons("排查这个应用")
        case .recording:
            Verdict(text: String(localized: "正在记录。现在回到 \(appName)，把出问题的操作再做一遍。"), color: Theme.field) {
                Button("做完了，看结果") { store.dispatch(.finishAppCheck) }.buttonStyle(SkyButtonStyle(prominent: true, height: 28))
            }
        case .comparing:
            Verdict(text: String(localized: "正在按现在的规则试一次…"), color: Theme.field)
        case .done:
            if let check { result(check) }
        }
    }

    /// 自己查,或者交给 AI 查。
    private func startButtons(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Button(title) { store.dispatch(.startAppCheck(processID, now: Date())) }
                .buttonStyle(SkyButtonStyle(height: 28))
                .disabled(store.state.appCheck.map { $0.phase != .done && $0.processID != processID } ?? false)
                .help("记录你重做一遍出错操作时的连接，再按现在的规则试一次。该走代理的不会直连")
            AgentAnalyzeButton(agent: agent, help: "复制提示词，发给你的 AI，让它通过 MCP 排查这个应用") { AgentText.prompt(for: processID, agent) }
        }
    }

    @ViewBuilder private func result(_ check: AppCheck) -> some View {
        if check.checks.isEmpty {
            Verdict(text: emptyText(check), color: Theme.field) { startButtons("再记录一次") }
        } else {
            let conclusion = check.conclusion
            Verdict(text: Self.text(conclusion), color: conclusion.rawValue >= CheckConclusion.unconfirmed.rawValue ? Theme.field : Theme.blockFill) {
                if conclusion != .noAnswer { trials(check) }
                VStack(alignment: .leading, spacing: 8) {
                    if conclusion == .onlyProxyWorks {
                        let targets = check.checks.filter { $0.conclusion == .onlyProxyWorks }.map { RouteTarget($0) }
                        RouteFixButton(store: store, processID: processID, appName: appName, targets: targets, action: .proxied)
                    } else if conclusion == .proxyDown {
                        Button("查看代理", action: onManageProxies).buttonStyle(SkyButtonStyle(prominent: true, height: 28))
                    }
                    startButtons("再记录一次")
                }
            }
        }
        if !check.blockedHosts.isEmpty {
            let hosts = check.blockedHosts.prefix(3).formatted(.list(type: .and, width: .narrow))
            Verdict(
                text: String(localized: "另有 \(check.blockedHosts.count) 个目标被规则拦截，也可能是原因：\(hosts)"),
                color: Theme.observeFill
            )
        }
    }

    private func emptyText(_ check: AppCheck) -> String {
        check.destinationCount == 0
            ? String(localized: "没有记录到它的连接。出错的可能是它的辅助程序，看看「活动」里同一时间还有谁在联网。")
            : String(localized: "记录期间 \(check.destinationCount) 个目标都连通了。如果仍然报错，问题多半不在走法上。")
    }

    private static func text(_ conclusion: CheckConclusion) -> String {
        switch conclusion {
        case .onlyProxyWorks: String(localized: "直连不通，走代理能通。")
        case .proxyDown: String(localized: "代理用不了，所以要走代理的目标都不通。先检查代理。")
        case .proxyCannotReachTarget: String(localized: "代理正常，但它连不到目标。可以换一台代理再试。")
        case .targetUnreachable: String(localized: "直连不通，也没有代理能连到它。问题在对方或你的网络。")
        case .refused: String(localized: "连得上，但对方返回了错误。可能要登录，或对方限制了来源地址。")
        case .unconfirmed: String(localized: "代理接受了连接，但没法确认对方有没有回应。")
        case .worksNow: String(localized: "按现在的规则能通。刚才的失败可能是暂时的，或出在对方。")
        case .notTested: String(localized: "规则已经变了，这次没有试。请再记录一次。")
        case .noAnswer: String(localized: "扩展没有回应。它可能还是旧版本，重启接管后再试。")
        }
    }

    /// 每个目标一组:地址占满一行,下面是试过的走法和结果。
    private func trials(_ check: AppCheck) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(check.checks) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "\(item.displayHost):\(item.port)")
                        .font(.system(size: 12, design: .monospaced)).truncationMode(.middle).help("\(item.host):\(String(item.port))")
                    if let result = item.result, let trial = result.trial {
                        row(result.rule, trial)
                        if let proxied = result.proxied { row(.proxied, proxied) }
                    } else {
                        Text(item.result == nil ? "没有回应" : "没有试").foregroundStyle(.theme(Theme.muted))
                    }
                }
            }
        }
        .lineLimit(1)
    }

    private func row(_ rule: ProxyRule, _ trial: RouteTrial) -> some View {
        let isBad = trial.failure != nil || (trial.httpStatus ?? 0) >= 400
        return HStack(spacing: 8) {
            Text(verbatim: RuleMenuText.title(rule)).foregroundStyle(.theme(Theme.muted))
            Spacer(minLength: 8)
            Text(verbatim: Self.text(trial))
                .foregroundStyle(.theme(isBad ? Theme.block : trial.replied || rule == .direct ? Theme.ok : Theme.muted))
        }
    }

    private static func text(_ trial: RouteTrial) -> String {
        if trial.failure != nil { return String(localized: "不通") }
        if let status = trial.httpStatus, status >= 400 { return String(localized: "回了 \(String(status))") }
        return trial.replied ? String(localized: "通，\(trial.millis) 毫秒") : String(localized: "能连上")
    }
}
