import Darwin
import EngineKit
import Foundation
import Network

/// UDP 转发:应用一端用内存里的假 flow,另一端是真的本机 UDP 回声。核对内容不丢不乱,再报吞吐和 CPU。
enum UDPBench {
    static let payloadSize = 1200, batchSize = 16

    static func run(port: UInt16) async -> Bool {
        echo(port: port)
        let relay = NWConnection(host: "127.0.0.1", port: .init(integerLiteral: port), using: .udp)
        guard (try? await ProxyTunnel.connectDirect(NWConnectionByteStream(connection: relay, queue: UDPRelayPump.makeQueue()), limit: .seconds(2))) != nil else { return false }
        let app = LoopFlow(total: 160_000)
        let start = Date(), cpu = cpuSeconds()
        let pump = UDPRelayPump(app: app, relay: relay, onTraffic: { _, _ in }, onEnd: { _ in })
        pump.start()
        let last = await app.waitUntilQuiet()
        let seconds = last.timeIntervalSince(start), received = app.received
        let gigabytes = Double(received * payloadSize) / 1e9
        let passed = app.corrupt == 0 && app.disordered == 0 && Double(received) > 0.99 * Double(app.total)
        print(passed ? "ok  " : "FAIL", "udp echo →", String(
            format: "%.1f%% back, %d corrupt, %d out of order, %.0f k packets/s, cpu %.2f s/GB, %.1f packets per write", Double(received) / Double(app.total) * 100,
            app.corrupt, app.disordered, Double(received) / seconds / 1e3, (cpuSeconds() - cpu) / gigabytes, Double(received) / Double(max(app.writes, 1))
        ))
        relay.cancel()
        return passed
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// 原样发回(SOCKS5 头里的地址就当来源)。CPU 也算在本进程里,新旧对比时两边一样多。
    private static func echo(port: UInt16) {
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        var size: Int32 = 4 << 20
        setsockopt(socket, SOL_SOCKET, SO_RCVBUF, &size, 4)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 2048), from = sockaddr_storage()
            while true {
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        let count = recvfrom(socket, &buffer, buffer.count, 0, $0, &length)
                        if count > 0 { sendto(socket, buffer, count, 0, $0, length) }
                    }
                }
            }
        }
    }
}

/// 假的应用:在途不超过 256 个包,收到多少再发多少。
private final class LoopFlow: DatagramEndpoint, @unchecked Sendable {
    let total: Int
    private let queue = DispatchQueue(label: "bench.app")
    private let target = NWEndpoint.hostPort(host: "1.2.3.4", port: 53)
    private var sent = 0, waiting: (@Sendable ([(Data, NWEndpoint)]?, (any Error)?) -> Void)?
    private var lastArrival = Date()
    private(set) var received = 0, writes = 0, corrupt = 0, disordered = 0
    private var previous: UInt8 = 0xFF

    init(total: Int) { self.total = total }

    func read(_ completion: @escaping @Sendable ([(Data, NWEndpoint)]?, (any Error)?) -> Void) {
        queue.async { [self] in
            waiting = completion
            send()
        }
    }

    private func send() {
        guard let completion = waiting, sent < total, sent - received <= 256 - UDPBench.batchSize else { return }
        waiting = nil
        let batch = (0..<UDPBench.batchSize).map { index in
            (Data(repeating: UInt8((sent + index) & 0xFF), count: UDPBench.payloadSize), target)
        }
        sent += batch.count
        completion(batch, nil)
    }

    func write(_ datagrams: [(Data, NWEndpoint)], _ completion: @escaping @Sendable ((any Error)?) -> Void) {
        queue.async { [self] in
            for (data, endpoint) in datagrams where data.count != UDPBench.payloadSize || data.first != data.last || endpoint != target { corrupt += 1 }
            for (data, _) in datagrams {
                // 编号只该往前走(中间丢了几个不算乱)。
                if (data.first ?? 0) &- previous > 127 || data.first == previous { disordered += 1 }
                previous = data.first ?? 0
            }
            received += datagrams.count
            writes += 1
            lastArrival = Date()
            completion(nil)
            send()
        }
    }

    /// 收齐,或 0.5 秒没有新的包(丢了的不会再来)。
    func waitUntilQuiet() async -> Date {
        while true {
            try? await Task.sleep(for: .milliseconds(20))
            let (done, last) = queue.sync { (received >= total, lastArrival) }
            if done || Date().timeIntervalSince(last) > 0.5 { return last }
        }
    }
}
