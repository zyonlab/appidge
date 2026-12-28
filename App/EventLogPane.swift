import SwiftUI
import AppKit
import Core
import AppFeature

/// 「活动」底部的事件日志:只记变化(新应用联网、被拦截、大量发送),不重复活动表里的每条连接。
/// 默认收成一行,显示最近一件事;逐条连接的原始日志仍在磁盘上,用右侧按钮定位。
struct EventLogPane: View {
    var store: Store
    /// 右侧被详情抽屉盖住多宽。
    let covered: CGFloat
    /// Filled in from an event; the main window shows it in the rule form, and only confirming there adds it.
    @Binding var draft: ProxyMatchRule?
    /// 点一条事件 → 活动表只看这个应用。
    let onShowApp: (String) -> Void
    @AppStorage("eventLogExpanded") private var isExpanded = false
    @State private var height: CGFloat = 196
    /// 拖拽起点的基准高度(translation 是相对起点的累计量)。
    @State private var dragBase: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            if isExpanded { resizeHandle }
            header
            if isExpanded {
                Rectangle().fill(.theme(Theme.line)).frame(height: 1)
                list.frame(height: height)
            }
        }
        .background(.theme(Theme.bar))
        .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    private func toggle() {
        if isExpanded, let newest = store.journal.events.first { ReminderSettings.seen = newest.id }
        isExpanded.toggle()
    }

    private var resizeHandle: some View {
        Capsule()
            .fill(.theme(Theme.muted).opacity(0.5))
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity, minHeight: 10)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        let base = dragBase ?? height
                        dragBase = base
                        height = min(420, max(108, base - value.translation.height))
                    }
                    .onEnded { _ in dragBase = nil }
            )
            .help("拖动调整日志区高度")
    }

    private var header: some View {
        HStack(spacing: 8) {
            // 展开收起不加动画:抽屉高度逐帧变化会让上面整张表逐帧重排。
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .animation(Motion.slide) { $0.rotationEffect(.degrees(isExpanded ? 90 : 0)) }
                        .frame(width: 12)
                    Text("事件日志").fontWeight(.semibold)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).clickable()
            LiveLine(store: store) { store in
                let count = EventText.pendingCount(store)
                return LiveCellContent(
                    count == 0 ? "" : String(localized: "\(count) 条值得看"), color: Theme.observe, pill: Theme.observeFill
                )
            }
            .frame(width: 104, height: 26)
            if isExpanded {
                Spacer()
            } else {
                LiveLine(store: store) { store in
                    if store.state.isIncognito { return LiveCellContent(String(localized: "无痕中，不记录新事件"), color: Theme.muted) }
                    return store.journal.events.first.map { EventText.line($0, store.state, showsTime: true) }
                        ?? LiveCellContent(EventText.empty(store.journal), color: Theme.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
            }
            Button(action: revealRawLog) { Label("原始日志", systemImage: "folder") }
                .buttonStyle(.plain).clickable()
                .foregroundStyle(.theme(Theme.muted))
                .help("在访达中打开逐条连接的原始日志（JSONL）")
        }
        .padding(.horizontal, 12)
        .frame(height: 33)
    }

    private var list: some View {
        LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: [
                LiveColumn(id: "time", title: "", width: 84, minWidth: 84, maxWidth: 84) { event, _ in
                    LiveCellContent(EventText.time(event.date), color: Theme.muted)
                },
                LiveColumn(id: "event", title: "", width: 700, minWidth: 200, isVolatile: true) { event, store in
                    EventText.line(event, store.state, showsTime: false)
                },
                LiveColumn(id: "action", title: "", width: 96, minWidth: 96, maxWidth: 96, isVolatile: true) { event, store in
                    if EventText.isBlocked(event, store.state) {
                        var done = LiveCellContent(String(localized: "已拦截"), color: Theme.block, icon: SymbolCache.image("nosign"), iconTint: Theme.block)
                        done.isClickable = false
                        return done
                    }
                    return EventText.canWriteRule(event) ? LiveCellContent(String(localized: "写规则…"), pill: Theme.field) : LiveCellContent("")
                } onClick: { event, store in
                    guard EventText.canWriteRule(event), !EventText.isBlocked(event, store.state) else { return }
                    draft = EventText.draft(event)
                }
            ],
            rows: { store, _, _ in store.journal.events },
            allowsMultipleSelection: false,
            showsHeader: false,
            emptyMessage: String(localized: "还没有事件。新应用联网、连接被拦截、AI 工具发遥测、签名变化和大量上传会记在这里。"),
            covered: covered,
            onOpen: { onShowApp($0.processID.value) },
            rowHeight: 34
        ))
    }

    /// 在访达中定位磁盘日志文件;还没生成时打开所在目录。
    private func revealRawLog() {
        let file = ConnectionLogFileStore.defaultFileURL
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            let directory = file.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        }
    }
}

/// 事件的文案。
@MainActor
enum EventText {
    /// 还没有事件时说清楚:是真没发生,还是第一天只认识应用。
    static func empty(_ journal: TrafficJournal) -> String {
        guard let end = journal.learningEnds(now: Date()) else { return String(localized: "新应用联网、拦截和大量发送会记在这里") }
        return String(localized: "正在认识你的应用，\(end.formatted(date: .abbreviated, time: .shortened)) 后有新应用联网会记在这里")
    }

    static func line(_ event: JournalEvent, _ state: AppState, showsTime: Bool) -> LiveCellContent {
        var segments: [LiveCellContent.Segment] = []
        if showsTime { segments.append(.init(text: time(event.date) + "  ", color: Theme.muted)) }
        let known = state.catalog[event.processID]
        if let launcher = event.launcher { segments.append(.init(text: "\(launcher) › ", color: Theme.muted)) }
        segments.append(.init(text: appName(event, state) + "  ", color: Theme.ink))
        segments.append(.init(text: detail(event), color: Theme.muted))
        if event.kind == .proxyDown {
            return LiveCellContent(segments: segments, icon: SymbolCache.image("arrow.triangle.branch"), iconTint: Theme.muted)
        }
        return LiveCellContent(segments: segments, icon: AppIconCache.iconOrPlaceholder(known?.executablePath))
    }

    static func appName(_ event: JournalEvent, _ state: AppState) -> String {
        event.kind == .proxyDown ? String(localized: "代理")
            : state.catalog[event.processID]?.displayName ?? event.fallbackName ?? event.processID.value
    }

    static func detail(_ event: JournalEvent) -> String {
        switch event.kind {
        case .firstSeen: String(localized: "第一次联网，连的是 \(event.host)")
        case .blocked: String(localized: "连接 \(event.host) 被拦截，当天 \(event.count) 次")
        case .largeSend: sent(event)
        case .newTarget:
            if event.count == 1 {
                String(localized: "第一次连 \(event.target)")
            } else {
                String(localized: "当天第一次连 \(event.count) 个目标，最近是 \(event.target)")
            }
        case .telemetry: String(localized: "在发遥测：\(event.host)，当天 \(event.count) 次")
        case .signerChanged: String(localized: "签名和上次不同：\(signer(event, 0)) → \(signer(event, 1))")
        case .unidentified: String(localized: "没有开发者签名")
        case .proxyDown:
            if event.host.isEmpty {
                String(localized: "代理在运行，但连出去都没有回应。")
            } else {
                String(localized: "\(event.host) 连不上。")
            }
        }
    }

    private static func sent(_ event: JournalEvent) -> String {
        if let times = event.timesUsual, times >= TrafficJournal.unusualFactor {
            String(localized: "当天往 \(event.host) 发出 \(TrafficFormat.bytes(event.bytes))，全天上传是平时的 \(Int(times)) 倍")
        } else {
            String(localized: "当天往 \(event.host) 发出 \(TrafficFormat.bytes(event.bytes))")
        }
    }

    private static func signer(_ event: JournalEvent, _ index: Int) -> String {
        let team = event.signers.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? ""
        return team.isEmpty ? String(localized: "没有签名") : team
    }

    static func canWriteRule(_ event: JournalEvent) -> Bool {
        switch event.kind {
        case .largeSend, .newTarget, .telemetry, .signerChanged, .unidentified: true
        case .firstSeen, .blocked, .proxyDown: false
        }
    }

    /// Starts at "proxy": what to do with it is the person's choice.
    static func draft(_ event: JournalEvent) -> ProxyMatchRule {
        ProxyMatchRule(id: RuleID("draft"), appPattern: event.processID.value, hostPattern: event.target.isEmpty ? "*" : event.target,
                       portRange: nil, action: .proxied)
    }

    private static let clock = formatter("Hmm")
    private static let dated = formatter("MdHmm")

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static func time(_ date: Date) -> String {
        (Calendar.current.isDateInToday(date) ? clock : dated).string(from: date)
    }

    /// 现在的规则表会不会拦下它。
    static func isBlocked(_ event: JournalEvent, _ state: AppState) -> Bool {
        guard event.kind != .proxyDown else { return false }
        return RuleInspection.firstMatch(app: event.processID.value, host: event.target, port: event.port, in: state.rules)
            .map { state.rules[$0].action == .block } ?? false
    }

    static func pendingCount(_ store: Store) -> Int {
        let seen = ReminderSettings.seen
        return store.journal.events.prefix { Calendar.current.isDateInToday($0.date) }
            .count { isNotable($0) && $0.id > seen && !isBlocked($0, store.state) }
    }

    static func isNotable(_ event: JournalEvent) -> Bool { event.reminder.map(ReminderSettings.isOn) ?? false
    }
}
