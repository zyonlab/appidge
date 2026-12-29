import Foundation
import IPCContract
import Testing
@testable import EngineKit

@Suite("本机代理按进程识别:只有那一个进程和它的同伴直连,同路径的别的程序照常走规则")
struct LocalProxyMatcherTests {
    private static let node = "/opt/homebrew/bin/node"
    /// 终端里用 node 跑的代理。
    private let proxy = LocalProxyProcessDTO(port: 9099, pid: 900, startedAt: 50, executablePath: node)
    /// 示例代理启动的 xray。
    private let xray = LocalProxyProcessDTO(
        port: 9099, pid: 700, startedAt: 70, appGroupID: 562, appGroupStartedAt: 10, executablePath: "/opt/xray"
    )

    private func judge(
        _ flow: ProcessFamily?, _ path: String? = node, proxies: [LocalProxyProcessDTO]? = nil, running: [Int32: UInt64] = [900: 50, 700: 70]
    ) -> LocalProxyMatcher.Verdict {
        LocalProxyMatcher.judge(flow, executablePath: path, proxies: proxies ?? [proxy]) { running[$0] }
    }

    @Test("两个 node 同时开着:代理那个算,另一个不算")
    func twoNodes() {
        #expect(judge(ProcessFamily(pid: 900, startedAt: 50, parentPid: 800)) == .proxy)
        #expect(judge(ProcessFamily(pid: 950, startedAt: 60, parentPid: 800)) == .other)
    }

    @Test("进程号被别的程序用了:启动时间不同,不算")
    func reusedPid() {
        #expect(judge(ProcessFamily(pid: 900, startedAt: 99), "/usr/bin/curl", running: [900: 99]) == .other)
        #expect(judge(ProcessFamily(pid: 951, startedAt: 99, parentPid: 900, parentStartedAt: 98), "/usr/bin/curl") == .other)
    }

    @Test("代理启动的子进程算,启动代理的程序、同一个终端里的程序不算")
    func relatives() {
        #expect(judge(ProcessFamily(pid: 901, startedAt: 51, parentPid: 900, parentStartedAt: 50), "/usr/bin/curl") == .proxy)
        #expect(judge(ProcessFamily(pid: 800, startedAt: 5, parentPid: 1, appGroupID: 800, appGroupStartedAt: 5), "/bin/claude") == .other)
        #expect(judge(ProcessFamily(pid: 950, startedAt: 60, parentPid: 800, parentStartedAt: 5), "/usr/bin/curl") == .other)
    }

    @Test("同一个 app 里的进程算:示例代理本身、它重启过的 xray")
    func sameApp() {
        let myproxy = ProcessFamily(pid: 562, startedAt: 10, parentPid: 1, appGroupID: 562, appGroupStartedAt: 10)
        let restarted = ProcessFamily(pid: 1200, startedAt: 90, parentPid: 562, parentStartedAt: 10, appGroupID: 562, appGroupStartedAt: 10)
        #expect(judge(myproxy, "/Applications/myproxy", proxies: [xray]) == .proxy)
        #expect(judge(restarted, "/opt/xray", proxies: [xray], running: [:]) == .proxy)
    }

    @Test("别的 app 不算;组号被重复使用也不算")
    func otherApps() {
        #expect(judge(ProcessFamily(pid: 200, startedAt: 1, parentPid: 1, appGroupID: 200, appGroupStartedAt: 1), "/WeChat", proxies: [xray]) == .other)
        #expect(judge(ProcessFamily(pid: 563, startedAt: 95, parentPid: 562, appGroupID: 562, appGroupStartedAt: 94), "/Other", proxies: [xray]) == .other)
    }

    @Test("代理重启后还没认出来:同路径的先等,别的程序不受影响")
    func restarting() {
        let new = ProcessFamily(pid: 1300, startedAt: 90, parentPid: 800)
        #expect(judge(new, running: [:]) == .unidentified)
        #expect(judge(new, running: [900: 91]) == .unidentified)
        #expect(judge(new, "/usr/bin/curl", running: [:]) == .other)
    }

    @Test("多个进程监听同一个端口:有一个还在就算认得")
    func severalListeners() {
        let second = LocalProxyProcessDTO(port: 9099, pid: 902, startedAt: 52, executablePath: Self.node)
        let other = ProcessFamily(pid: 950, startedAt: 60)
        #expect(judge(ProcessFamily(pid: 902, startedAt: 52), proxies: [proxy, second]) == .proxy)
        #expect(judge(other, proxies: [proxy, second], running: [902: 52]) == .other)
    }

    @Test("没有本机代理、查不到来源:照常走规则;读不到启动时间时按进程号认,免得绕圈")
    func missingFacts() {
        #expect(judge(ProcessFamily(pid: 900, startedAt: 50), proxies: []) == .other)
        #expect(judge(nil) == .other)
        #expect(judge(ProcessFamily(pid: 900)) == .proxy)
    }

    @Test("系统采样:自己的子进程能对上父进程和启动时间")
    func systemSample() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }
        let me = getpid(), started = try #require(ProcessFamily.startTime(ofPid: me))
        let family = ProcessFamily.sample(pid: child.processIdentifier)
        #expect(family.parentPid == me)
        #expect(family.parentStartedAt == started)
        #expect(try #require(family.startedAt) >= started)
        #expect(family.isSameSoftware(as: LocalProxyProcessDTO(port: 1, pid: me, startedAt: started)))
        #expect(!family.isSameSoftware(as: LocalProxyProcessDTO(port: 1, pid: me, startedAt: started + 1)))
    }
}
