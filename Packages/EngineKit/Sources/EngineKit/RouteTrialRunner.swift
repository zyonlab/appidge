import Foundation
import IPCContract

/// 试一条路能不能通到目标。代理常常还没连上目标就先答应,所以要真的问一句、等到对方回话才算数。
public enum RouteTrialRunner {
    public static func run(
        host: String, port: UInt16, serverName: String?, replyLimit: Duration = .seconds(8),
        dial: () async throws -> any DialableStream
    ) async -> RouteTrialDTO {
        let clock = ContinuousClock(), start = clock.now
        func millis() -> Int { Int((clock.now - start) / .milliseconds(1)) }
        let stream: any DialableStream
        do {
            stream = try await dial()
        } catch {
            return RouteTrialDTO(failure: FailureClassifier.classify(error, step: .directConnect), millis: millis())
        }
        defer { stream.close() }
        guard let question = question(host: serverName ?? host, port: port) else { return RouteTrialDTO(millis: millis()) }
        do {
            let reply = try await withDeadline(replyLimit, cancel: { stream.close() }, {
                try await stream.write(question.bytes)
                return try await stream.read(exactly: question.replyLength)
            })
            return RouteTrialDTO(replied: true, httpStatus: port == 80 ? HTTPStatusLine.parse(Data(reply)) : nil, millis: millis())
        } catch {
            return RouteTrialDTO(failure: FailureClassifier.classify(error, step: .transfer), millis: millis())
        }
    }

    /// 只有网页端口知道该问什么;其余端口连上就算。
    private static func question(host: String, port: UInt16) -> (bytes: [UInt8], replyLength: Int)? {
        switch port {
        case 80: (Array("HEAD / HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8), 12)
        case 443: (TLSClientHello.bytes(serverName: host), 1)
        default: nil
        }
    }
}

/// 最小的 TLS 1.2 开场白。只为让对方开口:回证书还是回「不支持」都说明路是通的。
enum TLSClientHello {
    static func bytes(serverName: String) -> [UInt8] {
        func sized(_ body: [UInt8]) -> [UInt8] { [UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body }
        func item(_ type: UInt8, _ body: [UInt8]) -> [UInt8] { [0, type] + sized(body) }
        var extensions = item(10, sized([0, 0x1D, 0, 0x17, 0, 0x18])) // x25519, P-256, P-384
            + item(11, [1, 0])
            + item(13, sized([4, 3, 8, 4, 4, 1, 5, 3, 8, 5, 5, 1])) // ECDSA / RSA-PSS / RSA
        let isAddress = serverName.contains(":") || serverName.allSatisfy { $0.isNumber || $0 == "." }
        if !isAddress { extensions += item(0, sized([0] + sized(Array(serverName.utf8)))) }
        let ciphers: [UInt8] = [0xC0, 0x2B, 0xC0, 0x2F, 0xC0, 0x2C, 0xC0, 0x30, 0xCC, 0xA9, 0xCC, 0xA8, 0, 0x9C, 0, 0x2F]
        let random = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let hello: [UInt8] = [3, 3] + random + [0] + sized(ciphers) + [1, 0] + sized(extensions)
        return [0x16, 3, 1] + sized([1, 0] + sized(hello))
    }
}
