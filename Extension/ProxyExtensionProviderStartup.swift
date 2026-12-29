import Darwin
import Foundation
@preconcurrency import NetworkExtension
import EngineKit
import IPCContract

/// 启动闸门的驱动(判定在 ``EngineKit/StartupGate``)。
extension ProxyExtensionProvider {
    /// 单条连接最多等多久。正常不到 1 秒;监听器要重建时会到几秒。
    private static let holdLimit: TimeInterval = 10
    private static let holdPoll: UInt64 = 50_000_000
    /// 等配置期间上报这个指纹:必然对不上,app 就会立刻把配置重推一遍。
    static let awaitingFingerprint = "awaiting-configuration"

    var isConfigured: Bool { configLock.withLock { storedStartupGate.isOpen } }

    func receiveConfiguration(_ piece: StartupGate.Piece) {
        let opened = configLock.withLock {
            let wasOpen = storedStartupGate.isOpen
            storedStartupGate.receive(piece)
            return !wasOpen && storedStartupGate.isOpen
        }
        if opened { ExtDiag.log("startup gate: configuration complete, open") }
    }

    /// 扣住一条 TCP 连接,配置到齐后重新判定一次。应用那边只是觉得连接慢了一点。
    /// 已经接手的连接交不回系统,所以判定为不该接管的(刚认出来的本地代理)直接关掉,它会自己重连。
    func holdUntilConfigured(_ flow: NEAppProxyTCPFlow) {
        Task {
            if await waitForConfiguration(), routeNewTCPFlow(flow) { return }
            let error = NSError(domain: NEAppProxyErrorDomain, code: NEAppProxyFlowError.refused.rawValue)
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
        }
    }

    /// 等 app 重新认出本机代理。代理重启时它几百毫秒内就会查到,这里多留一点。
    private static let identifyLimit: TimeInterval = 3

    /// 扣住一条说不清是不是代理自己发的连接(见 ``EngineKit/LocalProxyMatcher/Verdict/unidentified``)。
    /// 认出来不是代理,就照规则继续;是代理,就关掉让它重连;一直认不出来,按代理没连上报失败。
    func holdUntilIdentified(
        _ flow: NEAppProxyTCPFlow, processID: ProcessIdentifierDTO, lineage: [ProcessAncestry.Member], host: String?, port: UInt16?
    ) {
        Task {
            let deadline = ProcessInfo.processInfo.systemUptime + Self.identifyLimit
            var isKnown = false
            while !isKnown, ProcessInfo.processInfo.systemUptime < deadline {
                try? await Task.sleep(nanoseconds: Self.holdPoll)
                isKnown = proxyOrigin(of: flow.metaData, lineage: lineage) != .unidentified
            }
            if isKnown, routeNewTCPFlow(flow) { return }
            let error = NSError(domain: NEAppProxyErrorDomain, code: NEAppProxyFlowError.refused.rawValue)
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
            guard !isKnown else { return }
            ExtDiag.log("local proxy not identified in time, refused src=\(processID.value)")
            let context = ConnectionContext(
                processID: processID, host: host ?? "?", port: port ?? 0, rule: .proxied,
                upstream: .init(proxyKind: nil, label: nil, mode: nil), insight: ConnectionInsightDTO(),
                processDisplayName: (lineage.first?.path).flatMap(ProcessPathResolver.displayName(fromExecutablePath:)), lineage: lineage
            )
            emitClose(context, failure: ConnectionFailureDTO(step: .proxyConnect, cause: .refused))
        }
    }

    /// 等配置期间,除了本来就永远放行的(DNS、本机、局域网),UDP 一律先丢:应用会重试。
    func refusesUDPWhileWaiting(source: String, host: String?, port: UInt16?) -> Bool {
        guard !isConfigured else { return false }
        return UDPFlowPolicy.disposition(
            sourceIdentifier: source, ownIdentifiers: selfIdentifiers, perProcessRule: .proxied,
            udpPolicy: .block, upstreamIsSOCKS5: false, host: host, port: port
        ) == .block
    }

    private func waitForConfiguration() async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + Self.holdLimit
        while true {
            let (isOpen, isActive) = configLock.withLock { (storedStartupGate.isOpen, storedSessionActive) }
            guard isActive else { return false }
            if isOpen { return true }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            try? await Task.sleep(nanoseconds: Self.holdPoll)
        }
        let appIsRunning = Self.isAppRunning()
        let outcome = configLock.withLock { storedStartupGate.onTimeout(appIsRunning: appIsRunning) }
        ExtDiag.log("startup gate: timed out, appRunning=\(appIsRunning) outcome=\(outcome)")
        return outcome == .proceed
    }

    private static func isAppRunning() -> Bool {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        // 查不出来就当它开着:宁可断开,也不悄悄直连。
        guard count > 0 else { return true }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return pids.prefix(Int(count)).contains { pid in
            let length = proc_pidpath(pid, &buffer, UInt32(MAXPATHLEN))
            guard length > 0 else { return false }
            let path = String(bytes: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, encoding: .utf8)
            return path?.hasSuffix(".app/Contents/MacOS/appidge") == true
        }
    }
}
