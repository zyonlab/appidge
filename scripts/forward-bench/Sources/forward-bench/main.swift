import Darwin
import EngineKit
import Foundation
import IPCContract
import Network

// 由 run.sh / bench.py 驱动。用的就是扩展里拨号、转发、计量的那份代码,只把系统给的 flow 换成普通 TCP 连接。
setvbuf(stdout, nil, _IONBF, 0)

/// 每种坏法各拨一次,核对断在哪一步、多久返回。端口含义见 bench.py。
func checkDialing(portBase: UInt16) async -> Bool {
    func server(_ offset: UInt16) -> ProxyServerDTO {
        ProxyServerDTO(id: "\(offset)", host: "127.0.0.1", port: portBase + offset, kind: .socks5)
    }
    let limits = ProxyTunnel.Limits(connect: .seconds(2), handshake: .seconds(2))
    @Sendable func dial(_ server: ProxyServerDTO) async throws -> UInt16 {
        let stream = NWConnectionByteStream(proxyServer: server)
        try await ProxyTunnel.establish(through: server, toHost: "example.com", port: 443, over: stream, limits: limits)
        stream.close()
        return server.port
    }
    func check(_ name: String, _ expected: String, _ body: () async throws -> String) async -> Bool {
        let start = Date()
        let result: String
        do { result = try await body() } catch {
            let failure = FailureClassifier.classify(error, step: .proxyConnect)
            result = "\(failure.step)/\(failure.cause)"
        }
        let passed = result == expected
        print(passed ? "ok  " : "FAIL", name, "→", result, String(format: "(%.2f s)", Date().timeIntervalSince(start)),
              passed ? "" : "expected \(expected)")
        return passed
    }
    var passed = await check("proxy not running", "proxyConnect/refused") { "\(try await dial(server(1)))" }
    passed = await check("proxy silent", "proxyHandshake/timeout") { "\(try await dial(server(2)))" } && passed
    for _ in 0..<5 {
        passed = await check("target refused by proxy", "proxyTarget/refused") { "\(try await dial(server(3)))" } && passed
    }
    for broken: UInt16 in [1, 2] {
        passed = await check("failover past proxy \(broken)", "used second") {
            let used = try await FailoverConnector.connect(proxies: [server(broken), server(4)], attempt: dial)
            return used == portBase + 4 ? "used second" : "used \(used)"
        } && passed
    }
    return passed
}

/// 给远程代理预备连接:第三次起省掉问好的来回;预备的被代理提前关掉也照样连得上。
func checkWarmPool(portBase: UInt16) async -> Bool {
    func millis(_ offset: UInt16) async -> [Double]? {
        let server = ProxyServerDTO(id: "\(offset)", host: "127.0.0.1", port: portBase + offset, kind: .socks5)
        let pool = WarmPool<NWConnectionByteStream>(isUsable: \.isUsable) { NWConnectionByteStream(proxyServer: $0) }
        var times: [Double] = []
        for _ in 0..<4 {
            let start = Date()
            guard let stream = try? await pool.dial(server, toHost: "example.com", port: 443) else { return nil }
            times.append(Date().timeIntervalSince(start) * 1e3)
            stream.close()
            try? await Task.sleep(for: .milliseconds(300))
        }
        pool.removeAll()
        return times
    }
    let (kept, dropped) = await (millis(5), millis(6))
    let passed = (kept.map { $0[2] < $0[0] * 0.7 && $0[3] < $0[0] * 0.7 } ?? false) && dropped != nil
    func text(_ times: [Double]?) -> String { times?.map { String(format: "%.0f", $0) }.joined(separator: " ") ?? "failed" }
    print(passed ? "ok  " : "FAIL", "spare connections to a distant proxy → \(text(kept)) ms; proxy drops them → \(text(dropped)) ms")
    return passed
}

/// 小数据立刻发出,不攒着等确认:连写 1000 小段,对方收到的包数应该差不多(攒着发只有几十到几百个)。
func checkSmallWrites(port: UInt16) async -> Bool {
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(listener) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    listen(listener, 1)
    let stream = NWConnectionByteStream(host: "127.0.0.1", port: port)
    defer { stream.close() }
    guard (try? await ProxyTunnel.connectDirect(stream, limit: .seconds(2))) != nil else { return false }
    let peer = accept(listener, nil, nil)
    defer { close(peer) }
    for _ in 0..<1000 { stream.tunnelConnection.send(content: Data([1]), completion: .idempotent) }
    var received = 0, buffer = [UInt8](repeating: 0, count: 4096)
    while received < 1000 {
        let count = recv(peer, &buffer, buffer.count, 0)
        guard count > 0 else { return false }
        received += count
    }
    var info = tcp_connection_info(), size = socklen_t(MemoryLayout<tcp_connection_info>.size)
    getsockopt(peer, IPPROTO_TCP, TCP_CONNECTION_INFO, &info, &size)
    let passed = info.tcpi_rxpackets > 900
    print(passed ? "ok  " : "FAIL", "small writes leave at once → 1000 writes in \(info.tcpi_rxpackets) packets")
    return passed
}

/// 直连不许经过系统代理;真被系统送进去了,拨号必须失败。要系统里开着代理、又能上网才测得出来,否则跳过。
func checkDirect() async -> Bool {
    func dial(_ parameters: NWParameters) async -> (reached: Bool, proxy: String?) {
        let connection = NWConnection(host: "example.com", port: 443, using: parameters)
        let stream = NWConnectionByteStream(connection: connection)
        defer { stream.close() }
        let reached = (try? await withDeadline(.seconds(5), cancel: { stream.close() }, stream.open)) != nil
        let found = AsyncStream<String> { output in
            connection.reportDetour { output.yield($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { output.finish() }
        }
        return (reached, await found.first { _ in true })
    }
    // 不加限制的连接一定会进系统代理,正好用来试「进了代理就不许用」。
    let plain = await dial(.tcp)
    guard let system = plain.proxy else {
        print("skip direct ignores the system proxy → no system proxy is active")
        return true
    }
    print(plain.reached ? "FAIL" : "ok  ", "a connection that ended up in a proxy (\(system)) →", plain.reached ? "was used" : "refused")
    let direct = await dial(.forwarding)
    let passed = direct.reached && direct.proxy == nil
    print(passed ? "ok  " : "FAIL", "direct ignores the system proxy (\(system)) →", direct.proxy ?? (direct.reached ? "not used" : "can't connect"))
    return passed && !plain.reached
}

/// 「排查」用的试连:真的等到对方回话。要能上网才测得出来。
/// 本机装着的 appidge 也会接管这里的流量,所以 80 端口只看有没有状态码,不看是几。
func checkTrials() async -> Bool {
    func trial(_ host: String, _ port: UInt16) async -> RouteTrialDTO {
        await RouteTrialRunner.run(host: host, port: port, serverName: nil) {
            let stream = NWConnectionByteStream(host: host, port: port)
            try await ProxyTunnel.connectDirect(stream, limit: .seconds(5))
            return stream
        }
    }
    async let tls = trial("example.com", 443), http = trial("example.com", 80), dead = trial("127.0.0.1", 9)
    let (secure, plain, refused) = await (tls, http, dead)
    guard secure.replied || plain.replied else {
        print("skip route trial → no internet access")
        return true
    }
    let passed = secure.replied && plain.httpStatus != nil && refused.failure?.cause == .refused
    print(passed ? "ok  " : "FAIL", "route trial waits for a real reply → 443 \(secure.replied), 80 \(plain.httpStatus ?? 0), closed port \(refused.failure?.cause.rawValue ?? "none")")
    return passed
}

/// 监听 `port`,每条连接转发到 `target`。
func relay(port: UInt16, to target: UInt16) throws -> NWListener {
    let transport = XPCFlowTransport(machServiceName: "bench.unused", upstreamHost: "127.0.0.1", upstreamPort: 1)
    let router = FlowRouter(transport: transport, now: Date())
    let meter = TrafficMeter()
    let app = ProcessIdentifierDTO("com.bench.app")
    let listener = try NWListener(using: .tcp, on: .init(integerLiteral: port))
    listener.newConnectionHandler = { client in
        client.start(queue: .global(qos: .utility))
        let remote = NWConnectionByteStream(connection: NWConnection(host: "127.0.0.1", port: .init(integerLiteral: target), using: .forwarding))
        Task {
            try await ProxyTunnel.connectDirect(remote)
            TCPRelay(
                app: NWConnectionEndpoint(client), remote: NWConnectionEndpoint(remote.tunnelConnection),
                onData: { side, data in
                    let count = Int64(data.count)
                    guard let batch = meter.add(app, up: side == .app ? count : 0, down: side == .app ? 0 : count,
                                                now: ProcessInfo.processInfo.systemUptime) else { return }
                    Task { await router.record(batch, now: Date()) }
                },
                onEnd: { _ in }
            ).start()
        }
    }
    listener.start(queue: .global())
    return listener
}

/// 反复拨号、收发、关闭:扩展常年开着,每条连接都不许留下东西。先热身,再看 2000 条之后涨了多少。
func checkChurn(port: UInt16) async -> Bool {
    func footprint() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return Double(info.phys_footprint) / 1024
    }
    @Sendable func round(_ connections: Int) async -> Int {
        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    var failures = 0
                    for _ in 0..<(connections / 20) {
                        let stream = NWConnectionByteStream(host: "127.0.0.1", port: port)
                        do {
                            try await ProxyTunnel.connectDirect(stream, limit: .seconds(5))
                            try await stream.write([UInt8](repeating: UInt8(ascii: "E"), count: 9))
                            _ = try await stream.read(exactly: 1)
                        } catch { failures += 1 }
                        stream.close()
                    }
                    return failures
                }
            }
            return await group.reduce(0, +)
        }
    }
    // 系统网络框架自己也会攒一点缓存,所以看每一轮涨多少、有没有越涨越少。
    var failures = await round(500), growth: [Double] = []
    for _ in 0..<3 {
        try? await Task.sleep(for: .milliseconds(500))
        let before = footprint()
        failures += await round(1500)
        try? await Task.sleep(for: .milliseconds(500))
        growth.append((footprint() - before) / 1500)
    }
    let passed = failures == 0 && growth.min()! < 1
    print(passed ? "ok  " : "FAIL", "4500 connections leave nothing behind → \(growth.map { String(format: "%.2f", $0) }.joined(separator: " ")) KB each, \(failures) failed")
    return passed
}

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4, let port = UInt16(arguments[2]) else {
    print("usage: forward-bench dial <port base> | churn <port> | udp <port> | relay <port> <target port>")
    exit(2)
}
if arguments[1] == "udp" { exit(await UDPBench.run(port: port) ? 0 : 1) }
if arguments[1] == "churn" { exit(await checkChurn(port: port) ? 0 : 1) }
if arguments[1] == "dial" {
    let dialing = await checkDialing(portBase: port), warm = await checkWarmPool(portBase: port), small = await checkSmallWrites(port: port + 7)
    let trials = await checkTrials()
    exit(await checkDirect() && dialing && warm && small && trials ? 0 : 1)
}
let listener = try relay(port: port, to: UInt16(arguments[3])!)
withExtendedLifetime(listener) { RunLoop.main.run() }
