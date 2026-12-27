import Foundation
import Core

/// 从一行文字里认出代理地址(`socks5://user:pass@host:port`、`http://…` 或 `host:port`)。
public struct ProxyAddress: Equatable, Sendable {
    public var kind: ProxyKind
    public var host: String
    public var port: UInt16
    public var username: String?
    public var password: String?

    public init(kind: ProxyKind, host: String, port: UInt16, username: String? = nil, password: String? = nil) {
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    /// 认不全(缺端口、协议不支持)返回 nil。`https://` 代理要先与代理本身建 TLS,扩展不支持,所以不认。
    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed.contains("://") ? trimmed : "socks5://" + trimmed),
              let host = parts.host, !host.isEmpty, let port = parts.port.flatMap(UInt16.init(exactly:)), port > 0
        else { return nil }
        switch parts.scheme?.lowercased() {
        case "socks5", "socks5h": kind = .socks5
        case "http": kind = .httpConnect
        default: return nil
        }
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port
        username = parts.user
        password = parts.password
    }
}
