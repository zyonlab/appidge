import SwiftUI
import AppFeature

/// 流量总量的文案,应用页、菜单面板、状态栏共用。
enum UsageText {
    static func title(_ period: UsagePeriod) -> String {
        switch period {
        case .today: String(localized: "今天")
        case .month: String(localized: "本月")
        case .all: String(localized: "累计")
        }
    }

    static func amount(_ amount: TrafficAmount) -> String {
        "↑ \(TrafficFormat.bytes(amount.up))   ↓ \(TrafficFormat.bytes(amount.down))"
    }

    /// 「今天 1.2 GB · 代理 800 MB」,上传加下载。
    static func brief(_ usage: TrafficUsage) -> String {
        String(localized: "今天 \(TrafficFormat.bytes(usage.all.total)) · 代理 \(TrafficFormat.bytes(usage.proxied.total))")
    }
}

/// 「总计 ↑ ↓ / 走代理 ↑ ↓」两行,列对齐。
struct UsageGrid: View {
    let rows: [(title: String, usage: TrafficAmount)]

    init(_ usage: TrafficUsage, title: String) {
        rows = [(title, usage.all), (String(localized: "其中走代理"), usage.proxied)]
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach(rows, id: \.title) { row in
                GridRow {
                    Text(verbatim: row.title).foregroundStyle(.theme(Theme.muted))
                    Text(verbatim: "↑ \(TrafficFormat.bytes(row.usage.up))").frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: "↓ \(TrafficFormat.bytes(row.usage.down))").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .monospacedDigit()
    }
}
