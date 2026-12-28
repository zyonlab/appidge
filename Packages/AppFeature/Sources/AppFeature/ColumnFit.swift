/// 把一组列宽铺进给定宽度:放不下时按各列的余量(首选宽 − 最小宽)收窄,有富余时按首选宽放大。
/// 连最小宽都放不下时停在最小宽,由表格横向滚动。
public enum ColumnFit {
    public struct Column: Equatable, Sendable {
        public var preferred: Double
        public var min: Double
        public var max: Double

        public init(preferred: Double, min: Double, max: Double) {
            self.preferred = preferred
            self.min = min
            self.max = max
        }
    }

    public static func widths(_ columns: [Column], available: Double) -> [Double] {
        var widths = columns.map { Swift.min(Swift.max($0.preferred, $0.min), $0.max) }
        let extra = available - widths.reduce(0, +)
        if extra < 0 {
            let slack = zip(widths, columns).map { $0 - $1.min }
            let total = slack.reduce(0, +)
            guard total > 0 else { return widths }
            let ratio = Swift.min(1, -extra / total)
            return zip(widths, slack).map { $0 - $1 * ratio }
        }
        // 有上限的列到顶后,剩下的再分给别的列;每轮至少有一列到顶,所以必然结束。
        var left = extra
        var growing = Set(columns.indices.filter { widths[$0] < columns[$0].max })
        while left > 0.01, !growing.isEmpty {
            let share = left / growing.reduce(0) { $0 + widths[$1] }
            let capped = growing.filter { widths[$0] * (1 + share) >= columns[$0].max }
            for index in capped.isEmpty ? growing : capped {
                let next = Swift.min(widths[index] * (1 + share), columns[index].max)
                left -= next - widths[index]
                widths[index] = next
            }
            if capped.isEmpty { break }
            growing.subtract(capped)
        }
        return widths
    }
}
