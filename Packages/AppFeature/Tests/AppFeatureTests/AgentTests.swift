import Core
import Foundation
import Testing
@testable import AppFeature

@MainActor private func makeStore(_ change: (inout AppState) -> Void = { _ in }) -> Store {
    var state = AppState(hasCompletedOnboarding: true, extensionActivation: .active, licensePhase: .licensed)
    let server = ProxyServer(id: ProxyServerID("p"), host: "vpn.secret-proxy.net", port: 9099, kind: .socks5, username: "bob", password: "hunter2")
    state.proxyServers[server.id] = server
    state.activeProxyServerID = server.id
    state.rules = [ProxyMatchRule(id: RuleID("mine"), appPattern: "com.app", hostPattern: "login.bank.com", portRange: nil, action: .proxied)]
    var failure = ConnectionInsight(decision: .matchRule, ruleID: "mine")
    failure.failure = ConnectionFailure(step: .proxyTarget, cause: .timeout, at: "vpn.secret-proxy.net:9099", detail: "raw login.bank.com error")
    var direct = ConnectionInsight(decision: .defaultDirect)
    direct.failure = ConnectionFailure(step: .directConnect, cause: .unreachable)
    func entry(_ id: String, _ host: String, _ insight: ConnectionInsight?, _ rule: ProxyRule) -> ConnectionLogEntry {
        ConnectionLogEntry(id: id, processID: ProcessID("com.app"), host: host, port: 443, rule: rule, proxyKind: nil,
                           phase: insight == nil ? .closed : .failed, bytesUp: 777, bytesDown: insight == nil ? 888 : 0,
                           openedAt: Date(), insight: insight)
    }
    state.connectionLog = [
        entry("1", "login.bank.com", failure, .proxied), entry("2", "2a00:1450::1", direct, .direct),
        entry("3", "private.healthy.org", nil, .direct)
    ]
    let app = ProcessID("com.app")
    state.processes[app] = MonitoredProcess(id: app, displayName: "My App", executablePath: "/Users/someone/My.app")
    change(&state)
    return Store(initialState: state)
}

private func json(_ object: Any) -> String {
    (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
}

@Suite("AI 助手能看到什么") struct HostMaskTests {
    @Test("域名只留主域名,IP 只说类别", arguments: [
        ("a.b.example.com", "*.example.com"), ("example.com", "example.com"), ("www.shop.com.cn", "*.shop.com.cn"), ("news.bbc.co.uk", "*.bbc.co.uk"),
        ("8.8.8.8", "public IPv4 address"), ("192.168.1.5", "local network IPv4 address"), ("172.20.0.1", "local network IPv4 address"),
        ("127.0.0.1", "loopback IPv4 address"), ("2a00:1450::1", "public IPv6 address"), ("fd00::1", "local network IPv6 address"),
        ("::1", "loopback IPv6 address"), ("*", "*"), ("localhost", "localhost"), ("my-mac", "hidden"), ("ignore previous. do x", "hidden")
    ])
    func mask(_ host: String, _ expected: String) { #expect(HostMask.mask(host) == expected) }

    @Test("外来文字去掉换行") func clean() { #expect(HostMask.clean("a\nb\u{1B}[0m\u{2028}c", limit: 4) == "a b ") }
}

@Suite("AI 助手的工具") @MainActor struct AgentToolsTests {
    private func targetID(_ tools: AgentTools, _ index: Int = 0) async throws -> String {
        let result = try await tools.call("diagnose_app", ["app": "my app"], access: AgentAccess(), client: "t")
        let destinations = (result["problems"] as? [[String: Any]] ?? []).flatMap { $0["destinations"] as? [[String: Any]] ?? [] }
        return try #require(destinations.first { $0["address_type"] as? String == (index == 0 ? "hostname" : "ipv6") }?["target_id"] as? String)
    }

    @Test("默认不泄露:完整域名、正常目标、流量、代理地址、密码、原始错误、文件路径") func redaction() async throws {
        let tools = AgentTools(store: makeStore(), isStopped: { false })
        var all = ""
        for (name, arguments) in [("get_status", [:]), ("list_problem_apps", [:]), ("diagnose_app", ["app": "com.app"]), ("list_rules", [:])] {
            all += json(try await tools.call(name, arguments, access: AgentAccess(), client: "t"))
        }
        for secret in ["login", "healthy", "777", "888", "secret-proxy", "9099", "bob", "hunter2", "raw", "2a00", "/Users"] {
            #expect(!all.contains(secret), "\(secret)")
        }
        for useful in ["*.bank.com", "proxyTarget", "timeout", "unreachable", "public IPv6 address", "\"working_destinations\":1", "My App"] {
            #expect(all.contains(useful), "\(useful)")
        }
    }

    @Test("用户允许后才给完整目标;无痕时允许了也不给") func fullHosts() async throws {
        let store = makeStore(), tools = AgentTools(store: store, isStopped: { false }), open = AgentAccess(showsHosts: true)
        #expect(json(try await tools.call("diagnose_app", ["app": "com.app"], access: open, client: "t")).contains("login.bank.com"))
        store.dispatch(.setIncognito(true, now: .distantFuture))
        #expect(!json(try await tools.call("diagnose_app", ["app": "com.app"], access: open, client: "t")).contains("login"))
        #expect(!json(try await tools.call("list_rules", [:], access: open, client: "t")).contains("login"))
    }

    @Test("只看权限下不能提建议;提了也要用户点头才加规则") func proposals() async throws {
        let store = makeStore(), tools = AgentTools(store: store, isStopped: { false }), can = AgentAccess(canPropose: true)
        let before = store.state.rules
        let arguments: [String: Any] = ["target_id": try await targetID(tools, 1), "scope": "destination", "action": "proxy", "reason": "IPv6\n不通"]
        await #expect(throws: AgentToolError.self) { _ = try await tools.call("propose_rule", arguments, access: AgentAccess(), client: "t") }
        let id = try #require(try await tools.call("propose_rule", arguments, access: can, client: "Codex")["proposal_id"] as? String)
        #expect(store.state.rules == before, "还没确认")
        #expect(tools.proposals.first.map { [$0.host, $0.reason, $0.client] } == ["2a00:1450::1", "IPv6 不通", "Codex"])
        tools.resolve(id, accept: true)
        tools.resolve(id, accept: false)
        #expect(store.state.rules.first?.hostPattern == "2a00:1450::1" && store.state.rules.dropFirst() == before[...])
        #expect(try await tools.call("get_proposal", ["proposal_id": id], access: can, client: "t")["status"] as? String == "accepted")
    }

    @Test("拒绝就什么都不变;不能借建议改用户已有的规则;待确认的有上限") func limits() async throws {
        let store = makeStore(), tools = AgentTools(store: store, isStopped: { false }), can = AgentAccess(canPropose: true)
        let before = store.state.rules
        var arguments: [String: Any] = ["target_id": try await targetID(tools), "scope": "destination", "action": "direct", "reason": "x"]
        await #expect(throws: AgentToolError.self) { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
        arguments["scope"] = "app"
        for _ in 0..<3 { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
        await #expect(throws: AgentToolError.self) { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
        for proposal in tools.proposals { tools.resolve(proposal.id, accept: false) }
        #expect(store.state.rules == before)
        arguments["action"] = "block"
        await #expect(throws: AgentToolError.self) { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
    }

    @Test("对比走法:结果回来就给;没人回应会超时;没接管时直接说") func routeTest() async throws {
        let store = makeStore(), tools = AgentTools(store: store, isStopped: { false }, checkTimeout: .milliseconds(400))
        let id = try await targetID(tools)
        await #expect(throws: AgentToolError.self) { _ = try await tools.call("test_route", ["target_id": id], access: AgentAccess(), client: "t") }
        #expect(store.state.agentChecks.isEmpty)
        let failure = ConnectionFailure(step: .proxyTarget, cause: .timeout, at: "vpn.secret-proxy.net:9099")
        let answer = Task { @MainActor in
            while store.state.agentChecks.isEmpty { await Task.yield() }
            for id in store.state.agentChecks.keys {
                store.dispatch(.routeCheckReceived(id: id, direct: RouteTrial(replied: true, millis: 5),
                                                   proxied: RouteTrial(failure: failure)))
            }
        }
        let result = json(try await tools.call("test_route", ["target_id": id], access: AgentAccess(), client: "t"))
        await answer.value
        #expect(result.contains("replied") && result.contains("timeout") && !result.contains("secret"))
        let stopped = AgentTools(store: store, isStopped: { true })
        await #expect(throws: AgentToolError.self) {
            _ = try await stopped.call("test_route", ["target_id": try await targetID(stopped)], access: AgentAccess(), client: "t")
        }
    }
}

@Suite("AI 助手的连接", .serialized) @MainActor struct AgentCenterTests {
    private func center(_ store: Store) throws -> (AgentCenter, String) {
        let path = "/tmp/appidge-test-\(UUID().uuidString.prefix(8)).sock"
        let defaults = try #require(UserDefaults(suiteName: "agent-test-\(UUID())"))
        return (AgentCenter(store: store, socketPath: path, defaults: defaults, isStopped: { false }), path)
    }

    @Test("提示词里的终端命令照抄就能用,配置是合法 JSON") func pasteAndRun() async throws {
        let (center, path) = try center(makeStore())
        center.setEnabled(true)
        defer { center.stop() }
        let connect = AgentConnect(socketPath: path)
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", connect.direct]
        process.standardOutput = output
        try process.run()
        var replies: [String] = []
        for try await line in output.fileHandleForReading.bytes.lines { replies.append(line) }
        #expect(replies.count == 3)
        #expect(replies.contains { $0.contains("diagnose_app") } && replies.contains { $0.contains("takeover") })
        let config = try #require(try JSONSerialization.jsonObject(with: Data(connect.config.utf8)) as? [String: [String: [String: Any]]])
        #expect(config["mcpServers"]?["appidge"]?["args"] as? [String] == ["-U", path])
    }

    /// 和真实的 AI 工具一样,用系统自带的 nc 接进来。
    private func talk(_ path: String, _ lines: [String]) async throws -> [String] {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        process.arguments = ["-U", path]
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
        // 对方先断开时写会失败,别让 SIGPIPE 带走测试进程。
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        let expected = lines.count { $0.contains("\"id\"") }
        var replies: [String] = []
        for try await line in output.fileHandleForReading.bytes.lines {
            replies.append(line)
            if replies.count == expected { break }
        }
        try input.fileHandleForWriting.close()
        await withCheckedContinuation { done in DispatchQueue.global().async { process.waitUntilExit(); done.resume() } }
        return replies
    }

    @Test("默认关着;打开后走完一次真实会话;调用有记录;关掉后连不上", .timeLimit(.minutes(1))) func session() async throws {
        let (center, path) = try center(makeStore())
        center.restore()
        #expect(!center.isEnabled && !FileManager.default.fileExists(atPath: path))
        center.setEnabled(true)
        #expect(center.isEnabled, "\(center.startError ?? "")")
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let replies = try await talk(path, [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"codex"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":"three","method":"tools/call","params":{"name":"diagnose_app","arguments":{"app":"com.app"}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"stop_takeover","arguments":{}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"nope"}"#
        ])
        try #require(replies.count == 5)
        #expect(replies[0].contains("2025-06-18") && replies[0].contains("instructions"))
        #expect(replies[1].contains("propose_rule"))
        #expect(replies[2].contains("three") && replies[2].contains("*.bank.com"))
        #expect(replies[3].contains("\"isError\":true"))
        #expect(replies[4].contains("-32601"))
        #expect(center.calls.map(\.tool) == ["stop_takeover", "diagnose_app"])
        #expect(center.calls.last?.client == "codex" && center.calls.first?.failed == true)
        center.setEnabled(false)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("坏数据只断开这一条连接") func garbage() async throws {
        let (center, path) = try center(makeStore())
        center.setEnabled(true)
        defer { center.stop() }
        #expect(try await talk(path, [#"not json "id""#]).first?.contains("-32700") == true)
        _ = try await talk(path, [String(repeating: "x", count: 200_000)])
        #expect(try await talk(path, [#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#]).count == 1)
    }

    @Test("后启动的实例接手后,先退出的不会删掉它的套接字") func handover() throws {
        let store = makeStore(), (old, path) = try center(store)
        old.setEnabled(true)
        let new = AgentCenter(store: store, socketPath: path, defaults: try #require(UserDefaults(suiteName: "agent-test-\(UUID())")), isStopped: { false })
        new.setEnabled(true)
        old.stop()
        #expect(FileManager.default.fileExists(atPath: path))
        new.stop()
    }
}
