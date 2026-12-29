import AppFeature
import Core
import Darwin
import EngineKit
import Foundation
import IPCContract

setvbuf(stdout, nil, _IONBF, 0)

/// 代替 XPC:编码、解码照做,然后交给 app 的回调。
final class FakeTransport: AppSideTransport, @unchecked Sendable {
    private var handler: (@Sendable (ExtensionToAppMessage) -> Void)?
    func send(_ message: AppToExtensionMessage) async {}
    func startListening(onMessage: @escaping @Sendable (ExtensionToAppMessage) -> Void) async { handler = onMessage }
    func stopListening() async { handler = nil }
    func push(_ message: ExtensionToAppMessage) {
        guard let data = try? JSONEncoder().encode(message),
              let decoded = try? JSONDecoder().decode(ExtensionToAppMessage.self, from: data) else { fatalError("codec") }
        handler?(decoded)
    }
}

let apps = [
    ("com.anthropic.claude-code", "claude", "api.anthropic.com"), ("com.tencent.xinWeChat", "WeChat", "szshort.weixin.qq.com"),
    ("com.google.Chrome.helper", "Google Chrome", "www.google.com"), ("node", "node", "registry.npmjs.org"),
    ("com.apple.curl", "curl", "example.com"), ("com.apple.apsd", "apsd", "courier.push.apple.com")
]

/// 一条连接的一生:打开、两次流量回填、关闭。
func event(_ id: Int, step: Int) -> ExtensionToAppMessage {
    let app = apps[id % apps.count], isDirect = id % 3 == 0
    return .connectionEvent(ConnectionEventDTO(
        id: "c\(id)", processID: ProcessIdentifierDTO(app.0), targetHost: id % 5 == 0 ? "h\(id % 997).\(app.2)" : app.2, targetPort: 443,
        rule: isDirect ? .direct : .proxied, proxyKind: isDirect ? nil : .socks5, phase: step == 3 ? .closed : .opened,
        bytesUp: Int64(step) * 700, bytesDown: Int64(step) * 9000, openedAt: Date(), processDisplayName: app.1,
        upstreamLabel: isDirect ? nil : "127.0.0.1:9099", upstreamKind: isDirect ? nil : .single,
        processPaths: ["/opt/\(app.1)", "/bin/zsh"], launchers: ["com.apple.zsh"]
    ))
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

func footprintMB() -> Double {
    var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Double(info.phys_footprint) / 1_048_576
}

func check(_ passed: Bool, _ name: String, _ detail: String) -> Bool {
    print(passed ? "ok  " : "FAIL", name, "→", detail)
    return passed
}

@MainActor final class Rig {
    let transport = FakeTransport(), store: Store, receiver: IPCReceiver, file: URL
    init() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("traffic-bench-\(UUID().uuidString)/log.jsonl")
        var state = AppState(hasCompletedOnboarding: true, rules: [
            ProxyMatchRule(id: RuleID("all"), appPattern: "*", hostPattern: "*", portRange: nil, action: .proxied)
        ])
        let proxy = ProxyServer(id: ProxyServerID("p"), host: "127.0.0.1", port: 9099, kind: .socks5, username: nil, password: nil)
        state.proxyServers[proxy.id] = proxy
        state.activeProxyServerID = proxy.id
        store = Store(initialState: state)
        receiver = IPCReceiver(store: store, transport: transport, connectionLogFileStore: ConnectionLogFileStore(fileURL: file))
    }
    func finish() async {
        await receiver.stop()
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}

/// 扩展里 beginFlow 的速率检测照样走一遍:短时间内大量连接只提醒,谁都不能被改成直连。
@MainActor func checkBursts() async -> Bool {
    let rig = Rig()
    await rig.receiver.start()
    var detector = LoopDetector(threshold: 60, windowSeconds: 0.25), warnings = 0
    for burst in 0..<20 {
        for (app, name, host) in apps {
            for index in 0..<500 where detector.record(signature: "\(app) → \(host):443", now: Double(burst) + Double(index) * 0.0004) {
                warnings += 1
                rig.transport.push(.loopSuspected(source: name, target: "\(host):443"))
            }
        }
    }
    try? await Task.sleep(for: .milliseconds(300))
    let excluded = rig.store.state.loopAutoExclusions
    let passed = check(warnings > 0 && excluded == OriginExclusionDiscovery(), "bursts from 6 apps never bypass anyone",
                       "60000 connections, \(warnings) warnings, \(excluded.identifiers.count + excluded.executablePaths.count) apps switched to direct")
    // 真的是代理程序(扩展确认过来源)仍然要自动直连。
    rig.transport.push(.loopDetected(signature: "x:443", processID: ProcessIdentifierDTO("a.out"), executablePath: "/opt/xray"))
    try? await Task.sleep(for: .milliseconds(200))
    let healed = rig.store.state.loopAutoExclusions.executablePaths == ["/opt/xray"]
    await rig.finish()
    return check(healed, "a confirmed proxy still connects directly", "\(healed)") && passed
}

/// 一口气灌完:每条连接最后必须是「已关闭」、流量不多不少。
@MainActor func checkFlood(connections: Int) async -> Bool {
    let rig = Rig()
    await rig.receiver.start()
    let transport = rig.transport, start = Date(), cpu = cpuSeconds()
    await Task.detached {
        // 同时开着 100 条,事件互相穿插。
        for base in stride(from: 0, to: connections, by: 100) {
            for step in 0...3 { for id in base..<min(base + 100, connections) { transport.push(event(id, step: step)) } }
        }
    }.value
    let expected = Int64(connections) * 27_000
    var received: Int64 = 0
    for _ in 0..<100 {
        try? await Task.sleep(for: .milliseconds(100))
        let now = rig.store.journal.totalUsage(in: .today).all.down
        if now == received, now > 0 { break }
        received = now
    }
    let seconds = Date().timeIntervalSince(start), used = cpuSeconds() - cpu
    let log = rig.store.state.connectionLog, open = log.count { $0.isLive }
    var passed = check(open == 0, "no closed connection comes back to life", "\(open) of \(log.count) rows still shown as active")
    passed = check(received == expected, "every byte counted once", "\(received) of \(expected)") && passed
    let saved = await ConnectionLogFileStore(fileURL: rig.file).loadRecent(limit: 10_000)
    passed = check(!saved.isEmpty && saved.count <= 2500, "log file stays bounded", "\(saved.count) lines") && passed
    print(String(format: "     flood: %d events in %.1f s, %.0f us cpu each", connections * 4, seconds, used / Double(connections * 4) * 1e6))
    await rig.finish()
    return passed
}

/// 固定速率灌一段时间:CPU、内存、主线程最长卡顿。
@MainActor func measure(rate: Int, seconds: Double) async {
    let rig = Rig()
    await rig.receiver.start()
    var refreshes = 0
    let token = rig.store.traffic.subscribe { refreshes += 1 }
    let transport = rig.transport
    var worst = 0.0, before = footprintMB()
    func run(_ duration: Double, from first: Int) async -> Int {
        let feeder = Task.detached {
            let start = Date()
            var sent = 0
            while case let elapsed = Date().timeIntervalSince(start), elapsed < duration {
                while sent < Int(elapsed * Double(rate)) {
                    let block = sent / 40, offset = sent % 40
                    transport.push(event(first + block * 10 + offset % 10, step: offset / 10))
                    sent += 1
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return sent
        }
        let end = Date().addingTimeInterval(duration)
        while Date() < end {
            let tick = Date()
            try? await Task.sleep(for: .milliseconds(10), tolerance: .zero)
            worst = max(worst, Date().timeIntervalSince(tick) - 0.010)
        }
        return await feeder.value
    }
    _ = await run(2, from: 0) // 先填满日志
    (worst, before) = (0, footprintMB())
    let cpu = cpuSeconds(), start = Date()
    let sent = await run(seconds, from: 1_000_000)
    let elapsed = Date().timeIntervalSince(start)
    print(String(format: "%5d events/s | cpu %5.1f%% | main thread blocked at most %5.1f ms | memory %.1f → %.1f MB | %d sent",
                 rate, (cpuSeconds() - cpu) / elapsed * 100, worst * 1000, before, footprintMB(), sent))
    rig.store.traffic.unsubscribe(token)
    await rig.finish()
}

var passed = await checkBursts()
passed = await checkFlood(connections: 5_000) && passed
if !CommandLine.arguments.contains("--quick") {
    for rate in [0, 10, 100, 1000] { await measure(rate: rate, seconds: 6) }
}
exit(passed ? 0 : 1)
