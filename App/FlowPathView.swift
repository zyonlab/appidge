import SwiftUI
import Core
import AppFeature

/// 「流量过程」:应用 → 规则 → 出口 → 目标,竖排。断在哪一站,那一站就是红的。
/// 打开时从应用一路走到断点,播一次;文字一开始就在,不用等动画。
struct FlowPathView: View {
    var store: Store
    let entry: ConnectionLogEntry
    /// 已经播过的那条连接;同一条连接的流量刷新不重播。
    @State private var played: ConnectionLogEntry.ID?

    private func step(_ index: Int) -> Animation? { played == entry.id ? Motion.pop?.delay(Double(index) * 0.08) : nil }

    var body: some View {
        let stops = entry.flowPath
        VStack(alignment: .leading, spacing: 0) {
            ForEach(stops.indices, id: \.self) { index in
                row(stops[index], index, next: index + 1 < stops.count ? stops[index + 1] : nil)
            }
        }
        .onAppear { played = entry.id }
        .onChange(of: entry.id) { _, id in
            played = nil
            Task { played = id }
        }
    }

    private func row(_ stop: FlowStop, _ index: Int, next: FlowStop?) -> some View {
        let isShown = played == entry.id
        return HStack(alignment: .top, spacing: 11) {
            VStack(spacing: 3) {
                icon(stop).frame(width: 20, height: 20)
                    .animation(step(index)) { $0.scaleEffect(isShown ? 1 : 0.3).opacity(isShown ? 1 : 0) }
                if let next {
                    FlowLine(isBroken: next.state != .passed, color: color(stop))
                        .animation(step(index)) { $0.scaleEffect(y: isShown ? 1 : 0, anchor: .top) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(verbatim: title(stop)).fontWeight(.semibold).textSelection(.enabled).truncationMode(.middle)
                        .foregroundStyle(.theme(stop.state == .broken ? Theme.block : stop.state == .unreached ? Theme.muted : Theme.ink))
                    Spacer(minLength: 0)
                    if stop.kind == .target, stop.state == .passed, let millis = entry.insight?.connectMillis {
                        Text("\(millis) 毫秒").monospacedDigit().foregroundStyle(.theme(Theme.muted)).help("连上用的时间")
                    }
                }
                .lineLimit(1)
                Text(verbatim: subtitle(stop))
                    .foregroundStyle(.theme(stop.state == .broken ? Theme.block : isSlow(stop) ? Theme.observe : Theme.muted))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, next == nil ? 0 : 15)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func icon(_ stop: FlowStop) -> some View {
        if stop.kind == .app {
            AppIconView(path: store.state.catalog[entry.processID]?.executablePath, side: 20)
        } else {
            Image(systemName: symbol(stop)).font(.system(size: 15, weight: .medium)).foregroundStyle(.theme(color(stop)))
        }
    }

    private func symbol(_ stop: FlowStop) -> String {
        switch stop.state {
        case .broken: return "xmark.circle"
        case .unreached: return "circle"
        case .pending: return "hourglass"
        case .unknown: return "questionmark.circle"
        case .stopped, .passed: break
        }
        return switch stop.kind {
        case .app: "app"
        case .decision: RouteText.symbol(entry.rule)
        case .proxy, .detour: "arrow.triangle.branch"
        case .target: "globe"
        }
    }

    private func color(_ stop: FlowStop) -> NSColor {
        switch stop.state {
        case .passed: Theme.ok
        case .broken, .stopped: Theme.block
        case .pending, .unknown: Theme.observe
        case .unreached: Theme.muted
        }
    }

    private func title(_ stop: FlowStop) -> String {
        switch stop.kind {
        case .app: entry.appName(in: store.state.catalog)
        case .decision where entry.rule == .block: String(localized: "按规则拦截")
        case .decision: RuleMenuText.title(entry.rule)
        case .proxy(let address): UpstreamLabelFormat.display(label: address, kind: entry.upstreamKind) ?? address
        case .detour(let address): address
        case .target: "\(entry.displayHost):\(entry.port)"
        }
    }

    private func subtitle(_ stop: FlowStop) -> String {
        switch stop.kind {
        case .app: String(localized: "发起连接，\(entry.openedAt.formatted(date: .omitted, time: .standard))")
        case .decision: RouteReason.text(entry, state: store.state) ?? String(localized: "依据没有记录")
        case .detour: String(localized: "系统代理，不该经过这里")
        case .proxy: proxySubtitle(stop.state)
        case .target: targetSubtitle(stop.state)
        }
    }

    private func proxySubtitle(_ state: FlowStop.State) -> String {
        if state == .broken, let failure = entry.insight?.failure { return FailureText.title(failure) }
        guard let kind = entry.proxyKind else { return String(localized: "代理服务器") }
        return String(localized: "\(kind == .socks5 ? "SOCKS5" : "HTTP CONNECT") 代理")
    }

    private func targetSubtitle(_ state: FlowStop.State) -> String {
        switch state {
        case .passed:
            if entry.rule == .observe { return String(localized: "由系统直接连接") }
            if let reply = entry.insight?.firstByteMillis { return String(localized: "回复用了 \(FlowPathText.duration(reply))") }
            return entry.bytesDown > 0 ? String(localized: "已收到回复") : String(localized: "连上了，还没有回复")
        case .broken: return entry.insight?.failure.map(FailureText.title) ?? String(localized: "没有连上")
        case .unknown: return entry.insight?.detour == nil ? String(localized: "没有收到回复") : String(localized: "不确定有没有到达")
        case .pending: return String(localized: "正在连接")
        case .unreached, .stopped: return entry.rule == .block ? String(localized: "没有发出任何数据") : String(localized: "没有到达")
        }
    }

    private func isSlow(_ stop: FlowStop) -> Bool { stop.kind == .target && entry.isSlowToReply }
}

enum FlowPathText {
    static func duration(_ millis: Int) -> String {
        guard millis >= 1000 else { return String(localized: "\(millis) 毫秒") }
        return String(localized: "\((Double(millis) / 1000).formatted(.number.precision(.fractionLength(1)))) 秒")
    }
}

/// 两站之间的连线:走通是实线,没走到是虚线。
private struct FlowLine: View {
    let isBroken: Bool
    let color: NSColor

    var body: some View {
        VerticalLine()
            .stroke(.theme(isBroken ? Theme.muted : color), style: StrokeStyle(lineWidth: 2, dash: isBroken ? [3, 4] : []))
            .opacity(0.6)
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .padding(.bottom, 3)
    }

    private struct VerticalLine: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            }
        }
    }
}

/// 一句话结论,下面可以带一个动作。
struct Verdict<Action: View>: View {
    let text: String
    let color: NSColor
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            action()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .background(.theme(color), in: RoundedRectangle(cornerRadius: 11))
    }
}

extension Verdict where Action == EmptyView {
    init(text: String, color: NSColor) { self.init(text: text, color: color) { EmptyView() } }
}

/// Where an app connects to, and what started it: together they decide which rule applies.
struct RouteTarget {
    let host: String
    let port: UInt16
    let launchers: [String]?

    init(_ entry: ConnectionLogEntry) { (host, port, launchers) = (entry.host, entry.port, entry.launchers) }
    init(_ check: TargetCheck) { (host, port, launchers) = (check.host, check.port, check.launchers) }
}

/// 「让某应用走代理 / 直连」。这些目标已经会这么走时,改成提示回去再试。
struct RouteFixButton: View {
    var store: Store
    let processID: ProcessID
    let appName: String
    let targets: [RouteTarget]
    let action: ProxyRule

    private var isDone: Bool {
        let rules = store.state.rules
        return targets.allSatisfy { target in
            let match = RuleInspection.firstMatch(
                app: processID.value, launchers: target.launchers ?? [], host: target.host, port: target.port, in: rules
            )
            return (match.map { rules[$0].action } ?? .direct) == action
        }
    }

    var body: some View {
        if isDone {
            Label(action == .proxied ? "现在会走代理，回应用里再试一次" : "现在会直连，回应用里再试一次", systemImage: "checkmark.circle")
                .labelStyle(TightLabelStyle()).foregroundStyle(.theme(Theme.ok))
                .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
        } else {
            Button {
                Motion.tap()
                withAnimation(Motion.pop) { store.dispatch(.assignRule(processID: processID, rule: action)) }
            } label: {
                Text(action == .proxied ? "让 \(appName) 走代理" : "让 \(appName) 直连").lineLimit(1)
            }
            .buttonStyle(SkyButtonStyle(prominent: true, height: 28))
            .help("加一条置顶规则，立即生效；可以在「规则」页改回来")
        }
    }
}

/// 盖在表格右侧的抽屉,活动页和应用页共用。
enum SideDrawerMetrics { static let width: CGFloat = 348 }

struct SideDrawer<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView { content().padding(16).frame(maxWidth: .infinity, alignment: .leading) }
            .scrollIndicators(.never)
            .overlay(alignment: .topTrailing) {
                Button(action: onClose) { Label("关闭详情", systemImage: "xmark") }
                    .buttonStyle(SkyIconButtonStyle())
                    .foregroundStyle(.theme(Theme.muted))
                    .padding(8)
                    .help("关闭详情")
            }
            .frame(width: SideDrawerMetrics.width)
            .frame(maxHeight: .infinity, alignment: .top)
            // 阴影只给底板;加在整个抽屉上,文字和胶囊也会各带一圈影子。
            .background { Rectangle().fill(.theme(Theme.drawer)).shadow(color: .black.opacity(0.2), radius: 10, x: -4) }
            .overlay(alignment: .leading) { Rectangle().fill(.theme(Theme.line)).frame(width: 1) }
            // Esc 收起;隐藏按钮只借它的键位。
            .background { Button("关闭详情", action: onClose).keyboardShortcut(.cancelAction).hidden() }
            .transition(.move(edge: .trailing))
            .zIndex(1)
    }
}
