import Core
import Darwin
import IPCContract
import Testing
@testable import AppFeature

@Suite("LocalProxyOriginDiscovery + MockLocalProcessIdentityResolver — 只在 active 上游指向本机时查询,查不到就是空结果")
struct LocalProxyOriginDiscoveryTests {

    private func state(host: String, port: UInt16, id: String = "a", makeActive: Bool = true) -> Core.AppState {
        var state = Core.AppState()
        let serverID = Core.ProxyServerID(id)
        state.proxyServers[serverID] = Core.ProxyServer(id: serverID, host: host, port: port)
        if makeActive {
            state.activeProxyServerID = serverID
        }
        return state
    }

    private func identity(_ signingIdentifier: String?, _ path: String? = nil, pid: Int32 = 10) -> LocalProcessIdentity {
        LocalProcessIdentity(
            signingIdentifier: signingIdentifier, process: LocalProxyProcess(port: 1080, pid: pid, startedAt: 1, executablePath: path)
        )
    }

    @Test("同一个端口有好几个进程在监听:都要;a.out 这种分不清软件的标识不收")
    func severalListeners() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [1080: [identity("a.out", "/opt/node"), identity(nil, "/opt/node", pid: 11)]])
        let result = await LocalProxyOriginDiscovery.discover(state: state(host: "127.0.0.1", port: 1080), using: resolver)
        #expect(result.processes.map(\.pid).sorted() == [10, 11])
        #expect(result.executablePaths == ["/opt/node"])
        #expect(result.identifiers.isEmpty)
    }

    @Test("真实系统:自己开两个端口,查哪个都能找到自己")
    func findsRealListener() async throws {
        let sockets = try (0..<2).map { _ in try Self.listen() }
        defer { sockets.forEach { close($0.descriptor) } }
        for socket in sockets {
            let found = await LibprocSecCodeProcessIdentityResolver().identities(forListeningPort: socket.port)
            #expect(found.map(\.process.pid) == [getpid()])
            #expect(found.first?.process.startedAt == ProcessFamily.startTime(ofPid: getpid()))
        }
    }

    private static func listen() throws -> (descriptor: Int32, port: UInt16) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && Darwin.listen(descriptor, 1) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        try #require(result)
        return (descriptor, UInt16(bigEndian: address.sin_port))
    }

    // MARK: - 回环字面量识别

    @Test("127.0.0.1 视为本机回环")
    func recognizesIPv4Loopback() {
        #expect(LocalProxyOriginDiscovery.isLocalLoopback(host: "127.0.0.1"))
    }

    @Test("::1 视为本机回环")
    func recognizesIPv6Loopback() {
        #expect(LocalProxyOriginDiscovery.isLocalLoopback(host: "::1"))
    }

    @Test("localhost 视为本机回环")
    func recognizesLocalhostLiteral() {
        #expect(LocalProxyOriginDiscovery.isLocalLoopback(host: "localhost"))
    }

    @Test("远程地址(域名/公网 IP/私网段)不视为本机回环")
    func rejectsNonLoopbackHosts() {
        #expect(!LocalProxyOriginDiscovery.isLocalLoopback(host: "proxy.example.com"))
        #expect(!LocalProxyOriginDiscovery.isLocalLoopback(host: "1.2.3.4"))
        #expect(!LocalProxyOriginDiscovery.isLocalLoopback(host: "10.0.0.1")) // 私网段判定是 EngineKit 的职责,这里不覆盖
    }

    // MARK: - discover:active 是本地回环 → 查询并返回身份

    @Test("active 上游是 127.0.0.1 → 查询该端口,返回签名标识 + 可执行文件路径")
    func discoversWhenActiveIsIPv4Loopback() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1080: [identity("com.example.xray", "/usr/local/bin/xray")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "127.0.0.1", port: 1080), using: resolver
        )
        #expect(result.identifiers == ["com.example.xray"])
        #expect(result.executablePaths == ["/usr/local/bin/xray"])
        #expect(await resolver.calls == [1080])
    }

    @Test("active 上游是 ::1 → 也会查询")
    func discoversWhenActiveIsIPv6Loopback() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1089: [identity("com.example.myproxy")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "::1", port: 1089), using: resolver
        )
        #expect(result.identifiers == ["com.example.myproxy"])
        #expect(await resolver.calls == [1089])
    }

    @Test("active 上游是 localhost → 也会查询")
    func discoversWhenActiveIsLocalhostLiteral() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            8080: [identity("com.example.v2ray")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "localhost", port: 8080), using: resolver
        )
        #expect(result.identifiers == ["com.example.v2ray"])
        #expect(await resolver.calls == [8080])
    }

    @Test("resolver 只查到可执行文件路径、没有签名标识(未签名进程)→ discovery 只带路径")
    func discoversPathOnlyForUnsignedProcess() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1080: [identity(nil, "/usr/local/bin/a.out")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "127.0.0.1", port: 1080), using: resolver
        )
        #expect(result.identifiers.isEmpty)
        #expect(result.executablePaths == ["/usr/local/bin/a.out"])
    }

    // MARK: - discover:active 不是本地 → 不查询

    @Test("active 上游是远程地址 → 不查询,返回空结果")
    func doesNotQueryWhenActiveIsRemote() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1080: [identity("should-not-be-seen")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "proxy.example.com", port: 1080), using: resolver
        )
        #expect(result == OriginExclusionDiscovery())
        #expect(await resolver.calls.isEmpty)
    }

    @Test("active 上游是私网段(如 10.x)→ 不查询——那是 EngineKit 地址判定的职责,这里不重复覆盖")
    func doesNotQueryForPrivateRangeAddresses() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1080: [identity("should-not-be-seen")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "10.0.0.1", port: 1080), using: resolver
        )
        #expect(result == OriginExclusionDiscovery())
        #expect(await resolver.calls.isEmpty)
    }

    // MARK: - discover:没有 active server → 不查询

    @Test("没有配置任何代理服务器 → 不查询,返回空结果")
    func doesNotQueryWhenNoServersConfigured() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1080: [identity("should-not-be-seen")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(state: Core.AppState(), using: resolver)
        #expect(result == OriginExclusionDiscovery())
        #expect(await resolver.calls.isEmpty)
    }

    @Test("配置了代理服务器但没有 active(未选中)→ 不查询")
    func doesNotQueryWhenNoActiveServerSelected() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [
            1080: [identity("should-not-be-seen")]
        ])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "127.0.0.1", port: 1080, makeActive: false), using: resolver
        )
        #expect(result == OriginExclusionDiscovery())
        #expect(await resolver.calls.isEmpty)
    }

    // MARK: - discover:resolver 返回 nil → 视为「没发现」,空结果(不是错误/不 throw)

    @Test("active 是本地但 resolver 查不到监听者(未预置端口)→ 空结果")
    func returnsEmptyWhenResolverFindsNoListener() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [:])
        let result = await LocalProxyOriginDiscovery.discover(
            state: state(host: "127.0.0.1", port: 1080), using: resolver
        )
        #expect(result == OriginExclusionDiscovery())
        #expect(await resolver.calls == [1080]) // 仍然发起了查询,只是查不到——不是"提前短路"
    }

    // MARK: - MockLocalProcessIdentityResolver:脚本化返回 + 调用记录

    @Test("mock 对精确端口返回脚本化的身份,未预置端口返回空")
    func mockReturnsScriptedValueForExactPort() async {
        let resolver = MockLocalProcessIdentityResolver(scripted: [1080: [identity("known")]])
        #expect(await resolver.identities(forListeningPort: 1080) == [identity("known")])
        #expect(await resolver.identities(forListeningPort: 9999).isEmpty)
    }

    @Test("mock 按调用顺序累积被查询过的端口")
    func mockAccumulatesCallsInOrder() async {
        let resolver = MockLocalProcessIdentityResolver()
        _ = await resolver.identities(forListeningPort: 1)
        _ = await resolver.identities(forListeningPort: 2)
        #expect(await resolver.calls == [1, 2])
    }
}
