import Foundation

/// 从 TLS 首包(ClientHello)里读出要访问的域名(SNI)。应用直接连 IP 时,这是唯一能看到域名的地方。
/// 只读明文握手头,不解密;读不出就返回 nil。
public enum TLSServerName {
    public static func parse(_ packet: Data) -> String? {
        var reader = ByteReader(packet.prefix(16 * 1024))
        // 记录头:握手(0x16) + 版本 + 长度;握手头:ClientHello(1) + 3 字节长度;随后版本 2 + 随机数 32。
        guard reader.byte() == 0x16, reader.skip(4), reader.byte() == 1, reader.skip(3 + 2 + 32),
              let session = reader.byte(), reader.skip(session),
              let ciphers = reader.short(), reader.skip(ciphers),
              let compression = reader.byte(), reader.skip(compression), reader.short() != nil else { return nil }
        while let type = reader.short(), let length = reader.short() {
            guard type == 0 else {
                guard reader.skip(length) else { return nil }
                continue
            }
            // server_name:列表长度 2 + 类型 1(0 = 主机名)+ 长度 2 + 名字。
            guard reader.short() != nil, reader.byte() == 0, let size = reader.short(), (1...253).contains(size),
                  let name = reader.take(size), name.allSatisfy(isHostByte) else { return nil }
            return String(bytes: name, encoding: .utf8)
        }
        return nil
    }

    private static func isHostByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "_"): true
        default: false
        }
    }
}

private struct ByteReader {
    private var rest: Data.SubSequence
    init(_ data: Data) { rest = data }

    mutating func byte() -> Int? { rest.popFirst().map(Int.init) }
    mutating func short() -> Int? {
        guard let high = byte(), let low = byte() else { return nil }
        return high << 8 | low
    }
    mutating func take(_ count: Int) -> Data? {
        guard rest.count >= count else { return nil }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }
    mutating func skip(_ count: Int) -> Bool { take(count) != nil }
}
