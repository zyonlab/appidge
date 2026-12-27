import Foundation

/// 没加密的 HTTP 回复开头 `HTTP/1.1 400 Bad Request` 里的状态码;不是就返回 nil。
public enum HTTPStatusLine {
    public static func parse(_ data: Data) -> Int? {
        let head = Array(data.prefix(12))
        guard head.count == 12, head.starts(with: Array("HTTP/1.".utf8)), head[8] == UInt8(ascii: " ") else { return nil }
        let digits = head[9...].map { Int($0) - 48 }
        guard digits.allSatisfy({ (0...9).contains($0) }), (1...5).contains(digits[0]) else { return nil }
        return digits.reduce(0) { $0 * 10 + $1 }
    }
}
