import SwiftUI
import AppKit
import Core
import AppFeature

/// The log at the bottom of Activity: every connection as one line, with what changed (new apps, rules, proxy, takeover)
/// in between; "important" leaves only the changes. Collapsed, it shows the latest change. The raw log file has everything.
struct EventLogPane: View {
    var store: Store
    /// 右侧被详情抽屉盖住多宽。
    let covered: CGFloat
    /// Filled in from an event; the main window shows it in the rule form, and only confirming there adds it.
    @Binding var draft: ProxyMatchRule?
    /// 点一条事件 → 活动表只看这个应用。
    let onShowApp: (String) -> Void
    private static let headerHeight: CGFloat = 33
    /// What the person chose; the header follows it at once.
    @State private var isExpanded: Bool
    /// The list exists from the start of the slide up to the end of the slide down.
    @State private var isMounted: Bool
    /// The table above has given up its space. It is resized once, while the pane covers the difference, never during the slide.
    @State private var isSettled: Bool
    @State private var isShowingGuide = false
    @State private var showsAll = ReminderSettings.defaults.object(forKey: Self.showsAllKey) as? Bool ?? true
    @State private var height: CGFloat = 196
    /// 拖拽起点的基准高度(translation 是相对起点的累计量)。
    @State private var dragBase: CGFloat?

    init(store: Store, covered: CGFloat, draft: Binding<ProxyMatchRule?>, onShowApp: @escaping (String) -> Void) {
        (self.store, self.covered, _draft, self.onShowApp) = (store, covered, draft, onShowApp)
        let isExpanded = UserDefaults.standard.bool(forKey: Self.expandedKey)
        _isExpanded = State(initialValue: isExpanded)
        _isMounted = State(initialValue: isExpanded)
        _isSettled = State(initialValue: isExpanded)
    }

    private static let showsAllKey = "eventLogShowsAll"
    private static let expandedKey = "eventLogExpanded"

    /// The pane hangs from the bottom edge and slides as one picture; only its offset is animated.
    var body: some View {
        Color.clear
            .frame(height: Self.headerHeight + (isSettled ? height : 0))
            .overlay(alignment: .bottom) {
                pane
                    .frame(height: Self.headerHeight, alignment: .top)
                    .offset(y: isExpanded ? -height : 0)
            }
    }

    private var pane: some View {
        VStack(spacing: 0) {
            header.overlay(alignment: .top) { resizeHandle.shown(isExpanded) }
            if isMounted {
                Rectangle().fill(.theme(Theme.line)).frame(height: 1)
                if store.state.isIncognito { incognitoNote }
                list
            }
        }
        .frame(height: isMounted ? Self.headerHeight + height : Self.headerHeight, alignment: .top)
        // Reaches below the window edge, so the small overshoot of the spring doesn't open a gap.
        .background { Rectangle().fill(.theme(Theme.bar)).padding(.bottom, -24) }
        .overlay(alignment: .top) { Rectangle().fill(.theme(Theme.line)).frame(height: 1) }
    }

    private static func scopeTitle(_ showsAll: Bool) -> String {
        if showsAll { return String(localized: "全部") }
        return String(localized: "重要")
    }

    private func toggle() {
        let opens = !isExpanded
        if !opens, let newest = store.journal.events.first { ReminderSettings.seen = newest.id }
        UserDefaults.standard.set(opens, forKey: Self.expandedKey)
        Motion.tap()
        if opens { isMounted = true } else { isSettled = false }
        guard let slide = Motion.slide else {
            (isExpanded, isMounted, isSettled) = (opens, opens, opens)
            return
        }
        // One step later: otherwise the changes above would be animated along with it.
        Task { @MainActor in
            withAnimation(slide, completionCriteria: .logicallyComplete) { isExpanded = opens } completion: {
                // Toggled again meanwhile: the later slide decides.
                guard isExpanded == opens else { return }
                (isMounted, isSettled) = (opens, opens)
            }
        }
    }

    private var incognitoNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
            Text("无痕开着，连接只显示不保存，也不记事件。")
            Spacer(minLength: 8)
            Button("关闭无痕") { IncognitoMode.binding(store).wrappedValue = false }.buttonStyle(SkyButtonStyle(height: 24))
        }
        .font(.system(size: 13))
        .padding(.leading, 14).padding(.trailing, 12 + covered)
        .frame(height: 36)
        .background(.theme(Theme.observeFill))
    }

    private var resizeHandle: some View {
        Capsule()
            .fill(.theme(Theme.muted).opacity(0.5))
            .frame(width: 36, height: 4)
            .frame(width: 120, height: 12)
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
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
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
            // Both are always there: a view inserted during the slide would appear at its end position, apart from the pane.
            ZStack(alignment: .trailing) {
                LiveLine(store: store) { store in
                    if store.state.isIncognito { return LiveCellContent(String(localized: "无痕中，不记录新事件"), color: Theme.muted) }
                    return store.journal.events.first.map { EventText.line($0, store.state, showsTime: true) }
                        ?? LiveCellContent(String(localized: "还没有事件"), color: Theme.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
                .shown(!isExpanded)
                HStack(spacing: 12) {
                    SkySegments(options: [true, false], title: Self.scopeTitle, selection: showsAll) {
                        showsAll = $0
                        ReminderSettings.defaults.set($0, forKey: Self.showsAllKey)
                    }
                    Spacer(minLength: 0)
                    Button { isShowingGuide = true } label: { Label("试一条", systemImage: "play.circle") }
                        .buttonStyle(.plain).clickable()
                        .foregroundStyle(.theme(Theme.muted))
                        .help("一步步触发一条真实的事件，看看日志怎么记")
                        .popover(isPresented: $isShowingGuide, arrowEdge: .top) {
                            LiveScope(store: store) { EventTestGuide(store: store) }
                        }
                }
                .shown(isExpanded)
            }
            Button(action: revealRawLog) { Label("原始日志", systemImage: "folder") }
                .buttonStyle(.plain).clickable()
                .foregroundStyle(.theme(Theme.muted))
                .help("在访达中打开逐条连接的原始日志（JSONL）")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.headerHeight)
    }

    private var list: some View {
        LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: [
                LiveColumn(id: "time", title: "", width: 84, minWidth: 84, maxWidth: 84) { row, _ in
                    LiveCellContent(EventText.time(row.date, showsSeconds: true), color: Theme.muted)
                },
                LiveColumn(id: "event", title: "", width: 700, minWidth: 200, isVolatile: true) { row, store in
                    row.line(store.state)
                },
                LiveColumn(id: "action", title: "", width: 96, minWidth: 96, maxWidth: 96, isVolatile: true) { row, store in
                    guard let event = row.event else { return LiveCellContent("") }
                    if EventText.isBlocked(event, store.state) {
                        var done = LiveCellContent(String(localized: "已拦截"), color: Theme.block, icon: SymbolCache.image("nosign"), iconTint: Theme.block)
                        done.isClickable = false
                        return done
                    }
                    return EventText.canWriteRule(event) ? LiveCellContent(String(localized: "写规则…"), pill: Theme.field) : LiveCellContent("")
                } onClick: { row, store in
                    guard let event = row.event, EventText.canWriteRule(event), !EventText.isBlocked(event, store.state) else { return }
                    draft = EventText.draft(event)
                }
            ],
            rows: { [showsAll] store, _, _ in showsAll ? EventLogRow.all(store) : EventLogRow.important(store) },
            allowsMultipleSelection: false,
            showsHeader: false,
            emptyMessage: String(localized: "还没有记录。连接、新应用、规则和代理的变动会一条条出现在这里。"),
            covered: covered,
            onOpen: { onShowApp($0.app.value) },
            rowHeight: 34,
            rowsRiseInTurn: true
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

private extension View {
    /// Fades instead of being added and removed; while faded out it can't be clicked or read aloud.
    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0).allowsHitTesting(isShown).accessibilityHidden(!isShown)
    }
}

/// 事件的文案。
@MainActor
enum EventText {
    static func line(_ event: JournalEvent, _ state: AppState, showsTime: Bool) -> LiveCellContent {
        var segments: [LiveCellContent.Segment] = []
        if showsTime { segments.append(.init(text: time(event.date) + "  ", color: Theme.muted)) }
        let known = state.catalog[event.processID]
        if let launcher = event.launcher { segments.append(.init(text: "\(launcher) › ", color: Theme.muted)) }
        segments.append(.init(text: appName(event, state) + "  ", color: Theme.ink))
        segments.append(.init(text: detail(event), color: Theme.muted))
        if event.kind == .note {
            return LiveCellContent(segments: segments, icon: SymbolCache.image("info.circle"), iconTint: Theme.muted)
        }
        if event.kind == .proxyDown {
            return LiveCellContent(segments: segments, icon: SymbolCache.image("arrow.triangle.branch"), iconTint: Theme.muted)
        }
        return LiveCellContent(segments: segments, icon: AppIconCache.iconOrPlaceholder(known?.executablePath))
    }

    static func appName(_ event: JournalEvent, _ state: AppState) -> String {
        event.kind == .note ? "appidge" : event.kind == .proxyDown ? String(localized: "代理")
            : state.catalog[event.processID]?.displayName ?? event.fallbackName ?? event.processID.value
    }

    static func detail(_ event: JournalEvent) -> String {
        switch event.kind {
        case .firstSeen: firstSeen(event)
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
            unreachable(event.host)
        case .note: event.note.map { note(event, $0) } ?? ""
        }
    }

    private static func firstSeen(_ event: JournalEvent) -> String {
        if event.host.isEmpty { return String(localized: "第一次联网") }
        return String(localized: "第一次联网，连的是 \(event.host)")
    }

    private static func unreachable(_ proxy: String) -> String {
        if proxy.isEmpty { return String(localized: "代理在运行，但连出去都没有回应。") }
        return String(localized: "\(proxy) 连不上。")
    }

    private static func note(_ event: JournalEvent, _ note: JournalEvent.Note) -> String {
        switch note {
        case .takeoverOn: String(localized: "开始接管")
        case .takeoverOff: String(localized: "停止接管，应用全部直连")
        case .takeoverBroken: String(localized: "网络扩展出问题了")
        case .proxyBack:
            if event.host.isEmpty { String(localized: "代理恢复了") } else { String(localized: "代理恢复了：\(event.host)") }
        case .proxyChanged:
            if event.host.isEmpty { String(localized: "没有选用代理") } else { String(localized: "换用代理 \(event.host)") }
        case .rulesAdded: rulesAdded(event)
        case .rulesRemoved: String(localized: "删了 \(event.count) 条规则")
        case .rulesChanged: String(localized: "改了规则")
        }
    }

    private static func rulesAdded(_ event: JournalEvent) -> String {
        if event.count == 1 { return String(localized: "加了规则：\(rule(event))") }
        return String(localized: "加了 \(event.count) 条规则")
    }

    private static func rule(_ event: JournalEvent) -> String {
        let app = event.host == "*" ? String(localized: "任意应用") : event.host
        return event.target == "*" ? app : "\(app) → \(event.target)"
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
        case .firstSeen, .blocked, .proxyDown, .note: false
        }
    }

    /// Starts at "proxy": what to do with it is the person's choice.
    static func draft(_ event: JournalEvent) -> ProxyMatchRule {
        ProxyMatchRule(id: RuleID("draft"), appPattern: event.processID.value, hostPattern: event.target.isEmpty ? "*" : event.target,
                       portRange: nil, action: .proxied)
    }

    private static let clock = formatter("Hmm")
    private static let precise = formatter("Hmmss")
    private static let dated = formatter("MdHmm")

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    static func time(_ date: Date, showsSeconds: Bool = false) -> String {
        guard Calendar.current.isDateInToday(date) else { return dated.string(from: date) }
        return (showsSeconds ? precise : clock).string(from: date)
    }

    /// 现在的规则表会不会拦下它。
    static func isBlocked(_ event: JournalEvent, _ state: AppState) -> Bool {
        guard event.kind != .proxyDown, event.kind != .note else { return false }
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
