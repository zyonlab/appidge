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

    @Test("Account names in paths are hidden", arguments: [
        ("/Users/me/.local/bin/uv", "~/.local/bin/uv"), ("/Users/me", "~"), ("/Users/mercy/a", "/Users/*/a"), ("/Users/me/*", "~/*"),
        ("/System/Volumes/Data/Users/me/x", "~/x"), ("/Users/Shared/tool", "/Users/Shared/tool"),
        ("/usr/bin/git", "/usr/bin/git"), ("com.apple.Safari", "com.apple.Safari")
    ])
    func user(_ path: String, _ expected: String) { #expect(HostMask.hideUser(path, home: "/Users/me") == expected) }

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

    @Test("Command-line programs: the account name never leaves, and the shortened path still finds the app") func commandLinePath() async throws {
        let path = NSHomeDirectory() + "/.local/bin/uv", app = ProcessID(path)
        let store = makeStore { state in
            state.processes[app] = MonitoredProcess(id: app, displayName: path, executablePath: path)
            state.rules.append(ProxyMatchRule(id: RuleID("uv"), appPattern: path, hostPattern: "*", portRange: nil, action: .proxied))
            var insight = ConnectionInsight(decision: .defaultDirect)
            insight.failure = ConnectionFailure(step: .directConnect, cause: .timeout)
            state.connectionLog.append(ConnectionLogEntry(id: "uv", processID: app, host: "pypi.org", port: 443, rule: .direct, proxyKind: nil,
                                                          phase: .failed, bytesUp: 0, bytesDown: 0, openedAt: Date(), insight: insight))
        }
        let tools = AgentTools(store: store, isStopped: { false })
        var all = ""
        let record = tools.share(try #require(store.state.connectionLog.last))
        for (name, arguments) in [("list_problem_apps", [:]), ("diagnose_app", ["app": "~/.local/bin/uv"]), ("list_rules", [:]),
                                  ("diagnose_connection", ["record_id": record])] {
            let result = json(try await tools.call(name, arguments, access: AgentAccess(), client: "t"))
            #expect(result.contains("~/.local/bin/uv"), "\(name)")
            all += result
        }
        #expect(!all.contains(NSHomeDirectory()))
    }

    @Test("被 UDP 设置拦下的只给数量,不算故障也不算规则拦截") func udpBlocked() async throws {
        let tools = AgentTools(store: makeStore { state in
            func udp(_ id: String, _ host: String, _ port: UInt16, _ rule: ProxyRule, _ decision: DecisionSource, age: TimeInterval = 0) {
                var insight = ConnectionInsight(decision: decision)
                insight.isUDP = true
                state.connectionLog.append(ConnectionLogEntry(
                    id: id, processID: ProcessID("com.app"), host: host, port: port, rule: rule, proxyKind: nil,
                    phase: .closed, bytesUp: 0, bytesDown: 0, openedAt: Date(timeIntervalSinceNow: -age), insight: insight
                ))
            }
            udp("u1", "call.secret-voice.net", 20480, .block, .udpPolicy)
            udp("u2", "private.healthy.org", 443, .block, .udpPolicy, age: 60) // 之后用 TCP 连上了
            udp("u3", "changed.net", 5000, .block, .udpPolicy, age: 60) // 后来改了设置,放行了
            udp("u4", "changed.net", 5000, .direct, .udpPolicy)
            udp("u5", "old.net", 5000, .block, .udpPolicy, age: 90_000)
        }, isStopped: { false })
        let app = try await tools.call("diagnose_app", ["app": "com.app"], access: AgentAccess(showsHosts: true), client: "t")
        #expect(app["udp_blocked_destinations"] as? Int == 2 && app["udp_blocked_on_port_443"] as? Int == 1)
        #expect(app["blocked_by_user_rule"] as? Int == 0)
        #expect(!json(app).contains("secret-voice"))
        let list = try await tools.call("list_problem_apps", [:], access: AgentAccess(), client: "t")
        let blocked = try #require(list["udp_blocked_apps"] as? [[String: Any]])
        #expect(blocked.count == 1 && blocked[0]["udp_blocked_destinations"] as? Int == 2)
        #expect((list["apps"] as? [[String: Any]])?.first?["failing_destinations"] as? Int == 2)
    }

    @Test("用户选中的一条连接:正常的也能看,仍不给地址和流量;清了记录就没了") func sharedRecord() async throws {
        let store = makeStore(), tools = AgentTools(store: store, isStopped: { false }), entry = store.state.connectionLog[2]
        let id = tools.share(entry)
        #expect(tools.share(entry) == id)
        func ask() async throws -> [String: Any] {
            try await tools.call("diagnose_connection", ["record_id": id], access: AgentAccess(), client: "t")
        }
        let healthy = try await ask()
        #expect(healthy["result"] as? String == "closed_normally" && healthy["destination"] as? String == "*.healthy.org")
        #expect(healthy["target_id"] != nil)
        for secret in ["private", "777", "888", "secret-proxy", "/Users"] { #expect(!json(healthy).contains(secret), "\(secret)") }
        let failed = try await tools.call("diagnose_connection", ["record_id": tools.share(store.state.connectionLog[0])], access: AgentAccess(), client: "t")
        #expect(failed["result"] as? String == "failed" && failed["step"] as? String == "proxyTarget" && failed["rule"] as? Int == 1)
        tools.forgetRecords()
        await #expect(throws: AgentToolError.self) { _ = try await ask() }
        await #expect(throws: AgentToolError.self) {
            _ = try await tools.call("diagnose_connection", ["record_id": "1"], access: AgentAccess(), client: "t")
        }
    }

    @Test("用户允许后才给完整目标;无痕时允许了也不给") func fullHosts() async throws {
        let store = makeStore(), tools = AgentTools(store: store, isStopped: { false }), open = AgentAccess(showsHosts: true)
        #expect(json(try await tools.call("diagnose_app", ["app": "com.app"], access: open, client: "t")).contains("login.bank.com"))
        store.dispatch(.setIncognito(true, now: .distantFuture))
        #expect(!json(try await tools.call("diagnose_app", ["app": "com.app"], access: open, client: "t")).contains("login"))
        #expect(!json(try await tools.call("list_rules", [:], access: open, client: "t")).contains("login"))
    }

    /// 扮演扩展:等到请求就按 `reply` 回答。
    private func extensionReplies(_ store: Store, _ reply: @escaping @MainActor (TargetCheck) -> TargetCheck.Result) -> Task<TargetCheck?, Never> {
        Task { @MainActor in
            while store.state.agentChecks.isEmpty {
                if Task.isCancelled { return nil }
                await Task.yield()
            }
            guard let check = store.state.agentChecks.values.first else { return nil }
            store.dispatch(.targetCheckReceived(id: check.id, reply(check)))
            return check
        }
    }

    private func tools(_ store: Store, isStopped: Bool = false) -> AgentTools {
        AgentTools(store: store, isStopped: { isStopped }, checkTimeout: .milliseconds(400), localNetwork: { LocalNetwork() })
    }

    private static let failed = RouteTrial(failure: ConnectionFailure(step: .proxyTarget, cause: .timeout, at: "vpn.secret-proxy.net:9099"))
    private static let refusedDirect = RouteTrial(failure: ConnectionFailure(step: .directConnect, cause: .unreachable))

    private func check(_ tools: AgentTools, _ id: String) async throws -> [String: Any] {
        try await tools.call("check_target", ["target_id": id], access: AgentAccess(), client: "t")
    }

    @Test("该走代理的:只请求走代理,不许直连;代理不通也不给直连建议") func neverDirect() async throws {
        let store = makeStore(), tools = tools(store), id = try await targetID(tools)
        let reply = extensionReplies(store) { _ in .init(rule: .proxied, trial: Self.failed) }
        let result = try await check(tools, id)
        #expect(await reply.value?.mayGoDirect == false)
        #expect(result["verdict"] as? String == "proxy_cannot_reach_target" && result["may_propose_proxy_rule"] as? Bool == false)
        #expect(!json(result).contains("secret"))
        for action in ["direct", "proxy", "block"] {
            await #expect(throws: AgentToolError.self, "\(action)") {
                _ = try await tools.call("propose_rule", ["target_id": id, "scope": "app", "action": action, "reason": "x"],
                                         access: AgentAccess(canPropose: true), client: "t")
            }
        }
    }

    @Test("发出请求好几秒没回应的单独列出,不算正常,也能查") func awaitingReply() async throws {
        func entry(_ id: String, age: TimeInterval, down: Int64 = 0) -> ConnectionLogEntry {
            ConnectionLogEntry(id: id, processID: ProcessID("com.slow"), host: "\(id).example.com", port: 443, rule: .proxied, proxyKind: .socks5,
                               phase: .opened, bytesUp: 80, bytesDown: down, openedAt: Date(timeIntervalSinceNow: -age), insight: ConnectionInsight())
        }
        var state = makeStore().state
        let id = ProcessID("com.slow")
        state.processes[id] = MonitoredProcess(id: id, displayName: "Slow", executablePath: "/x")
        state.connectionLog = [entry("stuck", age: 20), entry("new", age: 1), entry("fine", age: 20, down: 9)]
        let store = Store(initialState: state), tools = tools(store)
        let result = try await tools.call("diagnose_app", ["app": "com.slow"], access: AgentAccess(), client: "t")
        let waiting = try #require(result["no_reply_yet"] as? [[String: Any]])
        #expect(waiting.count == 1 && result["working_destinations"] as? Int == 2)
        #expect(json(try await tools.call("list_problem_apps", [:], access: AgentAccess(), client: "t")).contains("com.slow"))
        let reply = extensionReplies(store) { _ in .init(rule: .proxied, trial: Self.failed) }
        #expect(try await check(tools, try #require(waiting[0]["target_id"] as? String))["verdict"] as? String == "proxy_cannot_reach_target")
        #expect(await reply.value?.host == "stuck.example.com")
    }

    @Test("扩展没回应就说没回应,不下别的结论;没接管时不试连") func noAnswer() async throws {
        let store = makeStore(), tools = tools(store)
        #expect(try await check(tools, try await targetID(tools))["verdict"] as? String == "extension_no_answer")
        #expect(store.state.agentChecks.isEmpty)
        let stopped = self.tools(store, isStopped: true)
        #expect(try await check(stopped, try await targetID(stopped))["verdict"] as? String == "appidge_not_ready")
    }

    @Test("直连不行、代理行才能建议;用户点头才加规则") func proposals() async throws {
        let store = makeStore(), tools = tools(store), can = AgentAccess(canPropose: true), before = store.state.rules
        let target = try await targetID(tools, 1)
        let arguments: [String: Any] = ["target_id": target, "scope": "destination", "action": "proxy", "reason": "IPv6\n不通"]
        await #expect(throws: AgentToolError.self, "还没查") { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
        let reply = extensionReplies(store) { _ in .init(rule: .direct, trial: Self.refusedDirect, proxied: RouteTrial(replied: true)) }
        #expect(try await check(tools, target)["verdict"] as? String == "direct_fails_proxy_works")
        #expect(await reply.value?.mayGoDirect == true)
        await #expect(throws: AgentToolError.self, "只看") { _ = try await tools.call("propose_rule", arguments, access: AgentAccess(), client: "t") }
        let id = try #require(try await tools.call("propose_rule", arguments, access: can, client: "Codex")["proposal_id"] as? String)
        #expect(store.state.rules == before, "还没确认")
        #expect(tools.proposals.first.map { [$0.host, $0.reason, $0.client] } == ["2a00:1450::1", "IPv6 不通", "Codex"])
        tools.resolve(id, accept: true)
        tools.resolve(id, accept: false)
        #expect(store.state.rules.first?.hostPattern == "2a00:1450::1" && store.state.rules.first?.action == .proxied)
        #expect(store.state.rules.dropFirst() == before[...])
        #expect(try await tools.call("get_proposal", ["proposal_id": id], access: can, client: "t")["status"] as? String == "accepted")
        await #expect(throws: AgentToolError.self, "已有同样的规则") { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
    }

    @Test("拒绝就什么都不变;待确认的有上限") func limits() async throws {
        let store = makeStore(), tools = tools(store), can = AgentAccess(canPropose: true), before = store.state.rules
        let target = try await targetID(tools, 1)
        _ = extensionReplies(store) { _ in .init(rule: .direct, trial: Self.refusedDirect, proxied: RouteTrial(replied: true)) }
        _ = try await check(tools, target)
        let arguments: [String: Any] = ["target_id": target, "scope": "app", "action": "proxy", "reason": "x"]
        for _ in 0..<3 { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
        await #expect(throws: AgentToolError.self) { _ = try await tools.call("propose_rule", arguments, access: can, client: "t") }
        for proposal in tools.proposals { tools.resolve(proposal.id, accept: false) }
        #expect(store.state.rules == before)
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
        #expect(try launch(connect) == ["/bin/sh", "-c", "exec /usr/bin/nc -U \"\(path)\""])
    }

    private func launch(_ connect: AgentConnect) throws -> [String] {
        let config = try #require(try JSONSerialization.jsonObject(with: Data(connect.config.utf8)) as? [String: [String: [String: Any]]])
        let server = try #require(config["mcpServers"]?["appidge"])
        let command = try #require(server["command"] as? String), arguments = try #require(server["args"] as? [String])
        return [command] + arguments
    }

    @Test("The commands never contain the account name, and the shell fills the path back in") func homePath() throws {
        let path = NSHomeDirectory() + "/Library/Application Support/appidge/mcp.sock"
        let connect = AgentConnect(socketPath: path)
        for text in [connect.codex, connect.claudeCode, connect.config, connect.direct] { #expect(!text.contains(NSHomeDirectory())) }
        func run(_ script: String) throws -> String {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script]
            process.standardOutput = output
            try process.run()
            return String(bytes: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        }
        // Print the last argument in place of connecting.
        let configured = try launch(connect)[2].replacingOccurrences(of: "exec /usr/bin/nc -U", with: "printf %s")
        #expect(try run(configured) == path)
        #expect(try run(connect.codex.replacingOccurrences(of: "codex mcp add appidge -- /usr/bin/nc -U", with: "printf %s")) == path)
    }

    @Test("应用标识带引号时不放进终端命令") func unsafeIdentifier() {
        for bad in ["a'; rm -rf ~; '", "a\"b", "a\\nb", "a\nb"] {
            let command = AgentConnect(socketPath: "/tmp/x", tool: "diagnose_app", arguments: ["app": bad]).direct
            #expect(!command.contains(bad) && command.contains("get_status"))
        }
        #expect(AgentConnect(socketPath: "/tmp/x", tool: "diagnose_app", arguments: ["app": "微信 2.0"]).direct.contains(#"{"app":"微信 2.0"}"#))
    }

    @Test("「MCP 分析」的提示词里那条命令,照抄就能查到这条连接") func recordCommand() async throws {
        let store = makeStore(), (center, path) = try center(store)
        center.setEnabled(true)
        defer { center.stop() }
        let id = center.share(store.state.connectionLog[0])
        let connect = AgentConnect(socketPath: path, tool: "diagnose_connection", arguments: ["record_id": id])
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", connect.direct]
        process.standardOutput = output
        try process.run()
        var replies: [String] = []
        for try await line in output.fileHandleForReading.bytes.lines { replies.append(line) }
        #expect(replies.contains { $0.contains("*.bank.com") && $0.contains("proxyTarget") })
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
