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
            Button { isExpanded.toggle() } label: {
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
                LiveColumn(id: "action", title: "", width: 88, minWidth: 88, maxWidth: 88, isVolatile: true) { event, store in
                    guard event.isNotable else { return LiveCellContent("") }
                    if EventText.isBlocked(event, store.state) {
                        var done = LiveCellContent(String(localized: "已拦截"), color: Theme.block, icon: SymbolCache.image("nosign"), iconTint: Theme.block)
                        done.isClickable = false
                        return done
                    }
                    return LiveCellContent(String(localized: "拦截"), icon: SymbolCache.image("nosign"), iconTint: Theme.block, pill: Theme.field)
                } onClick: { event, store in
                    guard event.isNotable, !EventText.isBlocked(event, store.state) else { return }
                    store.dispatch(.addMatchRule(ProxyMatchRule(
                        id: RuleID(UUID().uuidString), appPattern: event.processID.value, hostPattern: event.host,
                        portRange: nil, action: .block
                    )))
                }
            ],
            rows: { store, _, _ in store.journal.events },
            allowsMultipleSelection: false,
            showsHeader: false,
            emptyMessage: String(localized: "还没有事件。新应用第一次联网、连接被拦截、往一处发出超过 50 MB 时会记在这里。"),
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
        segments.append(.init(text: (known?.displayName ?? event.fallbackName ?? event.processID.value) + "  ", color: Theme.ink))
        segments.append(.init(text: detail(event), color: Theme.muted))
        return LiveCellContent(segments: segments, icon: AppIconCache.iconOrPlaceholder(known?.executablePath))
    }

    private static func detail(_ event: JournalEvent) -> String {
        switch event.kind {
        case .firstSeen: String(localized: "第一次联网，连的是 \(event.host)")
        case .blocked: String(localized: "连接 \(event.host) 被拦截，当天 \(event.count) 次")
        case .largeSend: String(localized: "当天往 \(event.host) 发出 \(TrafficFormat.bytes(event.bytes))")
        }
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
        RuleInspection.firstMatch(app: event.processID.value, host: event.host, port: event.port, in: state.rules)
            .map { state.rules[$0].action == .block } ?? false
    }

    static func pendingCount(_ store: Store) -> Int {
        store.journal.events.count { $0.isNotable && !isBlocked($0, store.state) }
    }
}
