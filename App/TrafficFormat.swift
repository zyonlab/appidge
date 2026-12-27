import Foundation

/// 流量数字的展示格式化,菜单栏和活动监视器共用一处。用系统 `ByteCountFormatter`(binary
/// 风格,KB/MB/…),速率在其后缀 `/s`。纯展示,无状态。
enum TrafficFormat {
    static func bytes(_ count: Int64) -> String {
        let n = max(0, count)
        // `ByteCountFormatter` 对 0 会输出本地化的「Zero KB」——特判成「0 KB」,与其它值(带空格的
        // 「10 KB」/「393 bytes」)风格一致。这是所有流量数字的单一格式化入口,一处改、全局生效。
        if n == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: n, countStyle: .binary)
    }

    @MainActor private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    /// 时:分:秒(随系统 12/24 小时制)。复用一个格式化器。
    @MainActor static func time(_ date: Date) -> String { clock.string(from: date) }

    /// 每秒字节数的短写法:「0」「35K/s」「1.2M/s」。只留两三位有效数字,既省地方,数字也不会乱跳。
    static func rate(_ bytesPerSecond: Double) -> String {
        var value = max(0, bytesPerSecond) / 1024
        guard value >= 0.05 else { return "0" }
        for unit in ["K", "M"] {
            if value < 999.5 { return short(value) + unit + "/s" }
            value /= 1024
        }
        return short(value) + "G/s"
    }

    private static func short(_ value: Double) -> String {
        value < 9.95 ? String(format: "%.1f", value) : String(Int(value.rounded()))
    }

    /// 分钟粒度的存活时长:「刚刚 / 12 分 / 3 时 05 分 / 2 天」。不逐秒走动,静止时界面零重绘。
    static func age(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60
        if minutes == 0 { return String(localized: "刚刚") }
        if minutes < 60 { return String(localized: "\(minutes) 分") }
        if minutes < 24 * 60 { return String(localized: "\(minutes / 60) 时 \(minutes % 60) 分") }
        return String(localized: "\(minutes / (24 * 60)) 天")
    }
}
