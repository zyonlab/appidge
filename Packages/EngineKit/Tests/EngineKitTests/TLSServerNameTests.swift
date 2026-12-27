import Foundation
import Testing
@testable import EngineKit

@Suite("TLSServerName — 从首包读出域名")
struct TLSServerNameTests {
    static func hello(_ name: String, padding: Int = 0) -> [UInt8] {
        func u16(_ value: Int) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
        let host = Array(name.utf8)
        let entry = [UInt8(0)] + u16(host.count) + host
        let sni = u16(0) + u16(entry.count + 2) + u16(entry.count) + entry
        let extensions = u16(21) + u16(padding) + [UInt8](repeating: 0, count: padding) + sni
        let body = [3, 3] + [UInt8](repeating: 7, count: 32) + [0] + u16(2) + [0x13, 0x01] + [1, 0] + u16(extensions.count) + extensions
        let handshake = [1, 0] + u16(body.count) + body
        return [0x16, 3, 1] + u16(handshake.count) + handshake
    }

    @Test("读出 SNI,前面有别的扩展也行")
    func parses() {
        #expect(TLSServerName.parse(Data(Self.hello("www.example.com"))) == "www.example.com")
        #expect(TLSServerName.parse(Data(Self.hello("a.b", padding: 900))) == "a.b")
        #expect(TLSServerName.parse(Data([9, 9] + Self.hello("a.b")).dropFirst(2)) == "a.b", "切片下标不从 0 开始")
    }

    @Test("不是 TLS、被截断、名字不合法都返回 nil,绝不越界")
    func rejects() {
        #expect(TLSServerName.parse(Data("GET / HTTP/1.1".utf8)) == nil)
        #expect(TLSServerName.parse(Data()) == nil)
        #expect(TLSServerName.parse(Data(Self.hello("bad name\n"))) == nil)
        let full = Self.hello("www.example.com")
        for length in 0..<full.count { #expect(TLSServerName.parse(Data(full.prefix(length))) == nil) }
    }

    @Test("随机改字节不崩")
    func fuzz() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            var bytes = Self.hello("www.example.com", padding: 8)
            for _ in 0..<4 { bytes[Int.random(in: 5..<bytes.count, using: &generator)] = .random(in: 0...255, using: &generator) }
            _ = TLSServerName.parse(Data(bytes))
        }
    }
}

@Suite("HTTPStatusLine — 明文回复的状态码")
struct HTTPStatusLineTests {
    @Test("只认完整的 HTTP/1.x 状态行")
    func parses() {
        #expect(HTTPStatusLine.parse(Data("HTTP/1.1 400 Bad Request\r\n".utf8)) == 400)
        #expect(HTTPStatusLine.parse(Data("HTTP/1.0 200".utf8)) == 200)
        for other in ["", "HTTP/1.1 40", "HTTP/1.1 4x0 ", "HTTP/1.1 999", "GET / HTTP/1.1", "SSH-2.0-OpenSSH"] {
            #expect(HTTPStatusLine.parse(Data(other.utf8)) == nil)
        }
    }
}
