import Testing
import IPCContract
@testable import EngineKit

@Suite("ProcessFamily — 和监听代理端口的程序是不是同一个软件;判成是就会直连,宁可漏判")
struct ProcessFamilyTests {
    private let yunti = ProcessFamily(pid: 562, parentPid: 1, groupID: 562, isAppGroup: true)
    private let xray = ProcessFamily(pid: 700, parentPid: 562, groupID: 562, isAppGroup: true)
    /// 在终端里手动启动的代理:自己一个组,父进程是 shell。
    private let manual = ProcessFamily(pid: 900, parentPid: 800, groupID: 900)

    @Test("ClashX、mihomo:自己监听自己出站")
    func sameProcess() {
        let clashX = ProcessFamily(pid: 300, parentPid: 1, groupID: 300, isAppGroup: true)
        #expect(clashX.isSameSoftware(asListener: clashX))
        #expect(manual.isSameSoftware(asListener: manual))
    }

    @Test("同一个 app 里的进程:云梯、xray、云梯的另一个子进程")
    func sameApp() {
        let worker = ProcessFamily(pid: 701, parentPid: 562, groupID: 562, isAppGroup: true)
        #expect(yunti.isSameSoftware(asListener: xray))
        #expect(worker.isSameSoftware(asListener: xray))
    }

    @Test("代理启动的子进程算,启动代理的程序不算")
    func parentAndChild() {
        #expect(ProcessFamily(pid: 901, parentPid: 900, groupID: 901).isSameSoftware(asListener: manual))
        let claude = ProcessFamily(pid: 800, parentPid: 1, groupID: 800, isAppGroup: true)
        #expect(!claude.isSameSoftware(asListener: manual))
    }

    @Test("同一个终端里启动的 curl、claude 不算")
    func siblingsInOneShell() {
        #expect(!ProcessFamily(pid: 950, parentPid: 800, groupID: 950).isSameSoftware(asListener: manual))
    }

    @Test("同一个脚本里启动代理和别的程序:同进程组也不算")
    func oneScript() {
        let proxy = ProcessFamily(pid: 910, parentPid: 890, groupID: 890)
        #expect(!ProcessFamily(pid: 911, parentPid: 890, groupID: 890).isSameSoftware(asListener: proxy))
    }

    @Test("两个无关的 app 不算")
    func unrelatedApps() {
        let weChat = ProcessFamily(pid: 200, parentPid: 1, groupID: 200, isAppGroup: true)
        #expect(!weChat.isSameSoftware(asListener: xray))
        #expect(!weChat.isSameSoftware(asListener: yunti))
    }
}

@Suite("SelfForwardLoopDetector — 「来源即上游」确定性环判定:转发目标是来源自己 = 按定义成环")
struct SelfForwardLoopDetectorTests {

    private let xray = ProcessFamily(pid: 500, parentPid: 400)
    private let wechat = ProcessFamily(pid: 900, parentPid: 1)

    /// 预热:把 1080 端口的监听者解析结果灌进缓存。
    private func warmed(
        listener: ProcessFamily?, port: UInt16 = 1080, now: Double = 0
    ) -> SelfForwardLoopDetector {
        var detector = SelfForwardLoopDetector()
        _ = detector.evaluate(flowFamily: nil, localCandidatePorts: [port], now: now)
        detector.storeListener(listener, forPort: port, now: now)
        return detector
    }

    @Test("缓存新鲜 + 同族命中:单条 flow 即判环,零阈值零窗口")
    func freshCacheRelatedFamilyIsLoop() {
        var detector = warmed(listener: xray)
        let verdict = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 1)
        #expect(verdict.isLoop)
        #expect(verdict.portsToResolve.isEmpty)
    }

    @Test("微信场景免疫:来源与监听者无亲缘,连接率再高也不判环")
    func unrelatedSourceNeverLoops() {
        var detector = warmed(listener: xray)
        for i in 0..<1000 {
            let verdict = detector.evaluate(
                flowFamily: wechat, localCandidatePorts: [1080], now: 1 + Double(i) * 0.001
            )
            #expect(!verdict.isLoop)
        }
    }

    @Test("远程上游(无本机候选端口):不判环、不发起解析")
    func remoteUpstreamIsInert() {
        var detector = SelfForwardLoopDetector()
        let verdict = detector.evaluate(flowFamily: xray, localCandidatePorts: [], now: 0)
        #expect(!verdict.isLoop)
        #expect(verdict.portsToResolve.isEmpty)
    }

    @Test("冷缓存 fail-open:不判环,该端口进 portsToResolve;紧随的第二次调用不重复要求(解析去重)")
    func coldCacheFailsOpenAndDeduplicatesResolution() {
        var detector = SelfForwardLoopDetector()
        let first = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 0)
        #expect(!first.isLoop)
        #expect(first.portsToResolve == [1080])
        let second = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 0.01)
        #expect(second.portsToResolve.isEmpty)
    }

    @Test("解析结果「该端口无监听者」也缓存:TTL 内不再要求解析、不判环")
    func resolvedAbsenceIsCachedNegative() {
        var detector = warmed(listener: nil)
        let verdict = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 1)
        #expect(!verdict.isLoop)
        #expect(verdict.portsToResolve.isEmpty)
    }

    @Test("TTL 过期:旧值不再用于判环(pid 可能已易主),重新要求解析")
    func expiredCacheFailsOpenAndReresolves() {
        var detector = warmed(listener: xray, now: 0)
        let verdict = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 31)
        #expect(!verdict.isLoop)
        #expect(verdict.portsToResolve == [1080])
    }

    @Test("解析在途超时(解析任务挂了):超过在途时限后允许重新要求")
    func stuckResolutionRetriesAfterTimeout() {
        var detector = SelfForwardLoopDetector()
        _ = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 0)
        let during = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 5)
        #expect(during.portsToResolve.isEmpty)
        let after = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080], now: 20)
        #expect(after.portsToResolve == [1080])
    }

    @Test("只有走本机代理才可能成环:被拦截、直连、远程代理、没有代理都不算")
    func onlyLocalProxyCanLoop() {
        let local = ProxyServerDTO(id: "l", host: "127.0.0.1", port: 9099, kind: .socks5)
        let remote = ProxyServerDTO(id: "r", host: "203.0.113.5", port: 1080, kind: .socks5)
        #expect(SelfForwardLoopDetector.canLoop(rule: .proxied, route: .single(local)))
        #expect(SelfForwardLoopDetector.canLoop(rule: .proxied, route: .failover([remote, local])))
        #expect(!SelfForwardLoopDetector.canLoop(rule: .block, route: .single(local)))
        #expect(!SelfForwardLoopDetector.canLoop(rule: .direct, route: .direct))
        #expect(!SelfForwardLoopDetector.canLoop(rule: .proxied, route: .single(remote)))
        #expect(!SelfForwardLoopDetector.canLoop(rule: .proxied, route: .unavailable))
    }

    @Test("flow 家族解析失败(pid 拿不到):fail-open 不判环")
    func unknownFlowFamilyFailsOpen() {
        var detector = warmed(listener: xray)
        let verdict = detector.evaluate(flowFamily: nil, localCandidatePorts: [1080], now: 1)
        #expect(!verdict.isLoop)
    }

    @Test("多候选端口(故障转移/负载均衡):任一本机候选的监听者同族即判环")
    func anyCandidatePortMatchIsLoop() {
        var detector = SelfForwardLoopDetector()
        _ = detector.evaluate(flowFamily: nil, localCandidatePorts: [1080, 8888], now: 0)
        detector.storeListener(nil, forPort: 1080, now: 0)
        detector.storeListener(xray, forPort: 8888, now: 0)
        let verdict = detector.evaluate(flowFamily: xray, localCandidatePorts: [1080, 8888], now: 1)
        #expect(verdict.isLoop)
    }

    @Test("localCandidatePorts:只认回环地址上游;链取第一跳;故障转移/负载均衡取全部候选;直连为空")
    func localCandidatePortsFiltersRoutes() {
        func server(_ id: String, _ host: String, _ port: UInt16) -> ProxyServerDTO {
            ProxyServerDTO(id: id, host: host, port: port, kind: .socks5)
        }
        let local = server("l", "127.0.0.1", 1080)
        let localhost = server("h", "localhost", 8888)
        let remote = server("r", "10.0.0.5", 1080)

        #expect(SelfForwardLoopDetector.localCandidatePorts(of: .direct).isEmpty)
        #expect(SelfForwardLoopDetector.localCandidatePorts(of: .single(local)) == [1080])
        #expect(SelfForwardLoopDetector.localCandidatePorts(of: .single(remote)).isEmpty)
        #expect(SelfForwardLoopDetector.localCandidatePorts(of: .chain([remote, local])).isEmpty)
        #expect(SelfForwardLoopDetector.localCandidatePorts(of: .chain([local, remote])) == [1080])
        #expect(SelfForwardLoopDetector.localCandidatePorts(
            of: .failover([remote, local, localhost])) == [1080, 8888])
        #expect(SelfForwardLoopDetector.localCandidatePorts(
            of: .loadBalance([localhost, remote])) == [8888])
    }

    @Test("排除名单换了之后,刚报过的来源可以立刻再报")
    func reportsAgainAfterExclusionsChange() {
        var detector = SelfForwardLoopDetector()
        _ = detector.shouldReport(sourceKey: "/opt/xray", now: 0)
        detector.forgetReports()
        let again = detector.shouldReport(sourceKey: "/opt/xray", now: 1)
        #expect(again)
    }

    @Test("上报节流:同一来源间隔内只报一次,过间隔再报;不同来源互不影响")
    func reportThrottlePerSource() {
        var detector = SelfForwardLoopDetector()
        let first = detector.shouldReport(sourceKey: "/opt/xray", now: 0)
        let withinInterval = detector.shouldReport(sourceKey: "/opt/xray", now: 1)
        let otherSource = detector.shouldReport(sourceKey: "/opt/other", now: 1)
        let afterInterval = detector.shouldReport(sourceKey: "/opt/xray", now: 6)
        #expect(first)
        #expect(!withinInterval)
        #expect(otherSource)
        #expect(afterInterval)
    }
}
