import SwiftUI
import Core
import AppFeature

/// 「活动」右侧抽屉:选中连接的进程、目标、路由与流量,并可就地据此建一条精确规则。
struct ConnectionDetail: View {
    var store: Store
    let entry: ConnectionLogEntry
    let onClose: () -> Void
    private var outcome: ConnectionOutcome { ConnectionOutcome(entry) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("进程") {
                    row("应用") {
                        HStack(spacing: 7) {
                            AppIconView(path: store.state.catalog[entry.processID]?.executablePath, side: 18)
                            Text(entry.appName(in: store.state.catalog))
                        }
                    }
                    row("标识") { value(entry.processID.value, monospaced: true) }
                }
                section("目标") {
                    if let name = entry.insight?.serverName { row("域名") { value(name, monospaced: true) } }
                    row("主机") { value(entry.host, monospaced: true) }
                    row("端口") { value(entry.insight?.isUDP == true ? "\(entry.port) · UDP" : String(entry.port)) }
                }
                section("路由") {
                    row("决策") { RouteChip(rule: entry.rule, kind: entry.proxyKind) }
                    if let reason = RouteReason.text(entry, state: store.state) { row("原因") { value(reason) } }
                    if let upstream = UpstreamLabelFormat.display(label: entry.upstreamLabel, kind: entry.upstreamKind) {
                        row("上游") { value(upstream, monospaced: true) }
                    }
                    row("状态") { status }
                    if let text = outcome.explanation { explanation(text) }
                    if let side = entry.insight?.endedBy {
                        row("先断开的一边") { value(side == .app ? String(localized: "应用") : String(localized: "对方")) }
                    }
                }
                section("流量") {
                    // 观测行不接管数据通路,字节数测不到。
                    row("发送") { value(entry.rule == .observe ? "—" : TrafficFormat.bytes(entry.bytesUp)) }
                    row("接收") { value(entry.rule == .observe ? "—" : TrafficFormat.bytes(entry.bytesDown)) }
                    if let timing { row("耗时") { value(timing) } }
                    row("建立") { value(entry.openedAt.formatted(date: .abbreviated, time: .standard)) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading("为这条连接建规则")
                    HStack(spacing: 6) {
                        ForEach([ProxyRule.proxied, .direct, .block], id: \.self) { action in
                            Button { store.dispatch(.addMatchRule(entry.exactRule(action))) } label: {
                                Text(RuleMenuText.title(action)).frame(maxWidth: .infinity)
                                    .foregroundStyle(.theme(action == .block ? Theme.block : Theme.ink))
                            }
                            .buttonStyle(SkyButtonStyle(height: 28))
                        }
                    }
                }
            }
            .padding(16)
        }
        .scrollIndicators(.never)
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) { Label("关闭详情", systemImage: "xmark") }
                .buttonStyle(SkyIconButtonStyle())
                .foregroundStyle(.theme(Theme.muted))
                .padding(8)
                .help("关闭详情")
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).fontWeight(.semibold).foregroundStyle(.theme(Theme.muted))
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            heading(title)
            VStack(spacing: 0) { rows() }
                .padding(.horizontal, 12)
                .background(.theme(Theme.field), in: RoundedRectangle(cornerRadius: 10))
        }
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

    private var status: some View {
        Label(outcome.title, systemImage: outcome.symbol)
            .labelStyle(TightLabelStyle()).foregroundStyle(.theme(outcome.color))
    }

    /// 出了问题时整句说明,允许换行。
    private func explanation(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.theme(outcome.color))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 9)
    }

    /// 「连接 12 毫秒，首个回复 80 毫秒」。
    private var timing: String? {
        guard let connect = entry.insight?.connectMillis else { return nil }
        guard let first = entry.insight?.firstByteMillis else { return String(localized: "连接 \(connect) 毫秒") }
        return String(localized: "连接 \(connect) 毫秒，首个回复 \(first) 毫秒")
    }
}
