import Core

/// 向本机端口发一段问候并取回应答;连不上或超时为 nil。真实现在 App 里(NWConnection)。
public protocol LocalProxyProbing: Sendable {
    func reply(to greeting: [UInt8], port: UInt16) async -> [UInt8]?
}

/// 找出这台 Mac 上已经在跑的代理,首次引导据此给出「一点就用」的选项。
/// 只连 127.0.0.1 的常用端口、只发一次 SOCKS5 问候,不访问外网。
public enum LocalProxyScan {
    public struct Found: Sendable, Hashable, Identifiable {
        public let kind: ProxyKind
        public let host: String
        public let port: UInt16
        public var id: Self { self }

        public init(kind: ProxyKind, host: String, port: UInt16) {
            self.kind = kind
            self.host = host
            self.port = port
        }
    }

    /// 常见代理软件的默认端口,越常用越靠前。
    static let commonPorts: [UInt16] = [7890, 7897, 7891, 1080, 1087, 6153, 10808, 2080]
    /// SOCKS5,一种认证方式:无认证。任何 SOCKS5 服务都会以 0x05 开头应答(即使拒绝)。
    static let greeting: [UInt8] = [5, 1, 0]

    public static func find(systemProxy: ProxyEnvironment.SystemProxy, using probe: any LocalProxyProbing) async -> [Found] {
        let open = await withTaskGroup(of: UInt16?.self) { group in
            for port in commonPorts {
                group.addTask { await probe.reply(to: greeting, port: port)?.first == 5 ? port : nil }
            }
            return await group.reduce(into: Set<UInt16>()) { if let port = $1 { $0.insert(port) } }
        }
        let scanned = commonPorts.filter(open.contains).map { Found(kind: .socks5, host: "127.0.0.1", port: $0) }
        var result: [Found] = []
        for found in declared(systemProxy) + scanned
        where !result.contains(where: { $0.host == found.host && $0.port == found.port }) {
            result.append(scanned.first { $0.host == found.host && $0.port == found.port } ?? found)
        }
        return result
    }

    /// 系统代理摘要(`HTTPS 127.0.0.1:7890 · SOCKS …`,见 ``SystemProxyParser``)里带端口的地址。
    private static func declared(_ system: ProxyEnvironment.SystemProxy) -> [Found] {
        guard case .manual(let summary) = system else { return [] }
        return summary.split(separator: "·").compactMap { part in
            let words = part.split(separator: " ")
            guard words.count == 2, let address = ProxyAddress(parsing: String(words[1])) else { return nil }
            return Found(kind: words[0] == "SOCKS" ? .socks5 : .httpConnect, host: address.host, port: address.port)
        }
    }
}
