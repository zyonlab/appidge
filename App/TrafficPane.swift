import SwiftUI
import AppKit
import Core
import AppFeature

/// 主窗口「活动」底部面板:**可折叠事件日志**(对齐 Proxifier 的 Log 面板 / 苹果 Console.app)。
/// 取代旧的带宽曲线——遍历 `store.state.connectionLog`,每行一条事件(时间 · 进程 · → 目标 · 走法 · 状态)。
/// 头部带折叠三角 + 「日志 N」计数 + 「清除」+「在访达中显示」(打开磁盘日志目录)。
/// 走法文案复用 ``RouteText``。日志行走 ``LiveTable``:只排版屏幕上看得见的那十几行,不再每次重建整段富文本。
struct TrafficPane: View {
    var store: Store
    @State private var expanded = false
    /// 展开态日志区的高度(可拖顶部把手调整)。折叠时不用——整个抽屉只剩头部,不留空白。
    @State private var height: CGFloat = 190
    /// 拖拽起点的基准高度(DragGesture.translation 是相对起点的累计量,需基于起点算)。
    @State private var dragBaseHeight: CGFloat?

    private let minHeight: CGFloat = 110
    private let maxHeight: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if expanded { resizeHandle }
            header
            Divider()
            if expanded {
                logList.frame(height: height)
            }
        }
        .background(.background)
    }

    /// 顶部拖拽把手:仅展开时出现,上下拖调整日志区高度(夹在 min…max)。给底部抽屉一个可调高度,
    /// 找回旧 VSplitView 的可调性,同时不带它折叠留白的毛病。
    private var resizeHandle: some View {
        Capsule()
            .fill(.quaternary)
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let base = dragBaseHeight ?? height
                        if dragBaseHeight == nil { dragBaseHeight = base }
                        height = min(maxHeight, max(minHeight, base - value.translation.height))
                    }
                    .onEnded { _ in dragBaseHeight = nil }
            )
            .help("拖动调整日志区高度")
    }

    /// 折叠头:三角 + 标题 + 计数徽标,右侧「在访达中显示」「清除」。整条(除按钮外)可点击折叠/展开。
    private var header: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .font(.caption.weight(.semibold))
                    Text("事件日志").font(.callout.weight(.medium))
                    LiveText(store: store, color: .secondaryLabelColor) { "\($0.state.connectionLog.count)" }
                        .frame(width: 32, height: 14)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                revealLogInFinder()
            } label: {
                Label("在访达中显示", systemImage: "folder")
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .help("在访达中打开磁盘上的连接日志文件(JSONL)")

            Button(role: .destructive) {
                store.dispatch(.clearConnectionLog)
            } label: {
                Label("清除", systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .help("清空连接日志(不影响已生效的规则 / 累计流量)")
        }
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var logList: some View {
        LiveTable(store: store, configuration: LiveTableConfiguration(
            columns: [LiveColumn(id: "line", title: "", width: 800, minWidth: 200) { entry, store in
                LogLine.content(entry, state: store.state)
            }],
            rows: { store, _, _ in
                ConnectionListQuery().rows(from: store.state.connectionLog, catalog: store.state.catalog)
            },
            showsHeader: false,
            emptyMessage: String(localized: "还没有事件——扩展被批准并有流量后,每条连接会实时出现在这里。")
        ))
    }

    /// 在访达中定位磁盘日志文件。文件还没生成时(首次运行 / 已清除)回落到选中其所在目录。
    private func revealLogInFinder() {
        let fileURL = ConnectionLogFileStore.defaultFileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        } else {
            let dir = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([dir])
        }
    }
}

/// 一条事件日志的内容:时间 · 进程 · → 目标 · 走法 · 上游 · 状态 · 原因。
@MainActor
enum LogLine {
    static func content(_ entry: ConnectionLogEntry, state: AppState) -> LiveCellContent {
        var segments: [LiveCellContent.Segment] = []
        func add(_ text: String, _ color: NSColor) { segments.append(.init(text: text + "  ", color: color)) }
        // 非彩色字段统一成灰,只让走法与状态的语义色跳出来。
        add(TrafficFormat.time(entry.openedAt), .tertiaryLabelColor)
        add(entry.appName(in: state.catalog), .tertiaryLabelColor)
        add("→ \(entry.host):\(entry.port)", .tertiaryLabelColor)
        add(RouteText.text(rule: entry.rule, kind: entry.proxyKind), RouteText.nsColor(entry.rule))
        if let upstream = UpstreamLabelFormat.display(label: entry.upstreamLabel, kind: entry.upstreamKind) {
            add("· " + upstream, .secondaryLabelColor)
        }
        let (text, color) = statusPresentation(entry)
        add(text, color)
        if let reason = reason(entry, state: state) { add("· " + reason, .tertiaryLabelColor) }
        return LiveCellContent(segments: segments, monospaced: true)
    }

    /// 为一行事件推导「为什么这么走」的原因文案。**按当前 `state` 的规则重新推导**,是一个
    /// 近似:扩展在记录这条连接的那一刻做出的真实决策,若之后规则表 / 排除集被改过,可能与这里
    /// 显示的不同(拿不到当时快照,只能用当前规则反推)。都推不出时返回 nil(不臆测)。
    ///
    /// 推导顺序刻意与扩展 `effectiveRule` 的真实优先级一致(见 `EngineKit.ProcessOriginExclusion`
    /// 的接线注释:回环/上游排除 → 来源进程排除 → 每进程规则表):先看两档来源排除,再看用户规则表,
    /// 最后回落默认直连。用户规则的匹配逻辑镜像 `EngineKit.RuleMatcher.firstMatchRule`(App target
    /// 不链接 EngineKit、且 B2 不变量禁止跨包依赖其匹配层,故按 Core 模型**镜像不复用**——语义须与
    /// 之一致,与 `Core.EffectiveAppRule` 镜像 `RuleMatcher.firstAppLevelMatch` 同理)。
    static func reason(_ entry: ConnectionLogEntry, state: AppState) -> String? {
        let identifier = entry.processID.value
        let path = state.catalog[entry.processID]?.executablePath

        // 1) 环自愈完全旁路(最保守,扩展里最先判)。
        if isExcludedOrigin(identifier: identifier, path: path, by: state.loopAutoExclusions) {
            return String(localized: "自动 · 回环旁路")
        }
        // 2) 本地代理来源强制直连。
        if isExcludedOrigin(identifier: identifier, path: path, by: state.dynamicOriginExclusion) {
            return String(localized: "自动 · 本地代理直连")
        }
        // 3) 用户规则表:进程 × 主机 × 端口首个命中的**启用**规则(停用的从不进 wire,故跳过)。
        // 静态部分(「命中规则」/「任意端口」)走 String Catalog;模式串是动态数据,以插值 %@ 传入。
        if let rule = firstEnabledRuleMatch(state.rules, app: identifier, host: entry.host, port: entry.port) {
            if let range = rule.portRange {
                let portText = portLabel(range)
                return String(localized: "命中规则 \(rule.appPattern) · \(rule.hostPattern) · \(portText)")
            } else {
                return String(localized: "命中规则 \(rule.appPattern) · \(rule.hostPattern) · 任意端口")
            }
        }
        // 4) 规则表不命中、实际又走了直连 → 默认直连。
        if entry.rule == .direct {
            return String(localized: "默认直连")
        }
        // 其余(如经每进程赋值走代理/观测但规则表无命中)无法从规则表可靠反推,不臆测。
        return nil
    }

    /// 来源进程是否落在某档排除集里:签名标识精确命中(集合建时已滤掉 `a.out` 这类歧义标识),
    /// 或可执行文件路径命中——任一即算(镜像扩展侧两路信号 `ProcessOriginExclusion.shouldBypass`)。
    private static func isExcludedOrigin(identifier: String, path: String?, by discovery: OriginExclusionDiscovery) -> Bool {
        if discovery.identifiers.contains(identifier) { return true }
        if let path, discovery.executablePaths.contains(path) { return true }
        return false
    }

    /// 规则表从上到下,返回首个「进程 × 主机 × 端口」三维都命中的**启用**规则;都不命中返回 nil。
    /// `EngineKit.RuleMatcher.firstMatchRule` 的镜像(见 `eventReason` 注释:为什么镜像不复用)。
    private static func firstEnabledRuleMatch(_ rules: [ProxyMatchRule], app: String, host: String, port: UInt16) -> ProxyMatchRule? {
        for rule in rules where rule.isEnabled
            && EventGlob.matches(pattern: rule.appPattern, text: app)
            && EventGlob.matches(pattern: rule.hostPattern, text: host)
            && (rule.portRange?.contains(port) ?? true) {
            return rule
        }
        return nil
    }

    /// 端口区间的紧凑文案:单端口显示数字,区间用连字符。
    private static func portLabel(_ range: ClosedRange<UInt16>) -> String {
        range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
    }

    /// 状态文案 + 语义色(与连接表 / Inspector 同口径):观测→已放行;opened→活跃;closed→已关闭;failed→失败。
    private static func statusPresentation(_ entry: ConnectionLogEntry) -> (String, NSColor) {
        if entry.rule == .observe { return (String(localized: "已放行"), .systemOrange) }
        switch entry.phase {
        case .opened: return (String(localized: "活跃"), .systemGreen)
        // 「已关闭」不是语义色、归入统一灰(与时间/进程/目标/原因同一门 tertiary);活跃/失败仍上色。
        case .closed: return (String(localized: "已关闭"), .tertiaryLabelColor)
        case .failed: return (String(localized: "失败"), .systemRed)
        }
    }
}

/// 极简 glob(只支持 `*`——匹配任意长度任意字符含点,大小写不敏感)。经典贪心回溯,零依赖。
/// `EngineKit.Glob` / `Core` 内 `Glob` 的**镜像**(见 `TrafficPane.eventReason` 注释:App target
/// 不链接 EngineKit,故镜像不复用;语义须与它们一致)。仅供本文件的原因推导用。
private enum EventGlob {
    static func matches(pattern: String, text: String) -> Bool {
        let pattern = Array(pattern.lowercased())
        let text = Array(text.lowercased())

        var textIndex = 0
        var patternIndex = 0
        var starPatternIndex = -1
        var starTextMark = 0

        while textIndex < text.count {
            if patternIndex < pattern.count, pattern[patternIndex] == text[textIndex] {
                textIndex += 1
                patternIndex += 1
            } else if patternIndex < pattern.count, pattern[patternIndex] == "*" {
                starPatternIndex = patternIndex
                starTextMark = textIndex
                patternIndex += 1
            } else if starPatternIndex != -1 {
                patternIndex = starPatternIndex + 1
                starTextMark += 1
                textIndex = starTextMark
            } else {
                return false
            }
        }

        while patternIndex < pattern.count, pattern[patternIndex] == "*" {
            patternIndex += 1
        }
        return patternIndex == pattern.count
    }
}
