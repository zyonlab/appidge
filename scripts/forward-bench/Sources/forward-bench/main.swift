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
    let direct = await dial(.ignoringSystemProxy(.tcp))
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
        let remote = NWConnectionByteStream(connection: NWConnection(host: "127.0.0.1", port: .init(integerLiteral: target), using: .tcp))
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

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4, let port = UInt16(arguments[2]) else {
    print("usage: forward-bench dial <port base> | relay <port> <target port>")
    exit(2)
}
if arguments[1] == "dial" {
    let dialing = await checkDialing(portBase: port)
    let trials = await checkTrials()
    exit(await checkDirect() && dialing && trials ? 0 : 1)
}
let listener = try relay(port: port, to: UInt16(arguments[3])!)
withExtendedLifetime(listener) { RunLoop.main.run() }
