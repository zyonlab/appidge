import Foundation
import Network

/// 给 AI 看的目标:只到主域名,IP 只说是哪一类。
enum HostMask {
    static func mask(_ host: String) -> String {
        if host == "*" { return "*" }
        if let address = IPv4Address(host) { return kind(address) + " IPv4 address" }
        if let address = IPv6Address(host) { return kind(address) + " IPv6 address" }
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 1, labels.allSatisfy(isPlain) else { return labels == ["localhost"] ? "localhost" : "hidden" }
        // 「com.cn」「co.uk」这类两段后缀要多留一段,否则看不出是哪家。
        let isTwoPartSuffix = labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3
        let kept = min(labels.count, isTwoPartSuffix ? 3 : 2)
        return (labels.count > kept ? "*." : "") + labels.suffix(kept).joined(separator: ".")
    }

    /// 应用实际连的是域名还是哪种 IP;IPv6 不通这类问题要靠它看出来。
    static func addressType(_ host: String) -> String {
        IPv4Address(host) != nil ? "ipv4" : IPv6Address(host) != nil ? "ipv6" : "hostname"
    }

    /// File paths carry the Mac account name: this user's home becomes `~`, other accounts become `/Users/*`.
    static func hideUser(_ text: String, home: String = NSHomeDirectory()) -> String {
        guard text.contains("/Users/") else { return text }
        return text.replacing(/(?:\/System\/Volumes\/Data)?(\/Users\/(?!Shared(?:\/|$))[^\/]+)(?=\/|$)/) { match in
            match.output.1 == home ? "~" : "/Users/*"
        }
    }

    /// 来自外部的文字(应用名、AI 写的理由):去掉换行和控制字符,限长。
    static func clean(_ text: String, limit: Int) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        }).prefix(limit))
    }

    private static func isPlain(_ label: String) -> Bool {
        label.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "_" || $0 == "*" }
    }

    private static func kind(_ address: IPv4Address) -> String {
        let bytes = [UInt8](address.rawValue)
        if address.isLoopback { return "loopback" }
        let isPrivate = bytes[0] == 10 || (bytes[0] == 172 && 16...31 ~= bytes[1]) || (bytes[0] == 192 && bytes[1] == 168) || address.isLinkLocal
        return isPrivate ? "local network" : "public"
    }

    private static func kind(_ address: IPv6Address) -> String {
        if address.isLoopback { return "loopback" }
        return address.isLinkLocal || address.rawValue[address.rawValue.startIndex] & 0xFE == 0xFC ? "local network" : "public"
    }
}
