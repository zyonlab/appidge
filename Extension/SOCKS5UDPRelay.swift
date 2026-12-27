import Foundation
import Network
@preconcurrency import NetworkExtension
import EngineKit
import IPCContract
import os.log

private let udpLogger = Logger(subsystem: "com.appidge.app.ProxyExtension", category: "UDPRelay")

/// SOCKS5 UDP ASSOCIATE 中继(A1b):把一条 `NEAppProxyUDPFlow` 的 UDP 数据报经 SOCKS5 上游代理出去。
///
/// 流程(RFC 1928 §7):
/// 1. 拨一条 **TCP 控制连接**到 SOCKS5 代理,greeting → 认证 → 发 UDP ASSOCIATE(`associateRequestBytes`),
///    解回复拿到 relay 的 `BND.ADDR:BND.PORT`。**这条 TCP 必须一直开着**——关了 association 就断。
/// 2. 拨一条 **UDP 连接**到 relay。
/// 3. 双向泵:app 的每个数据报 → `SOCKS5UDPDatagram.encode(目标, 负载)` → 发给 relay;
///    relay 回来的 → `decode` 剥头 → `writeDatagrams` 回 app。
///
/// ⚠️ 纯拨号/中继逻辑,只能真机 + 系统扩展获批 + 一台支持 UDP ASSOCIATE 的 SOCKS5 上游才能验证
/// (很多 SOCKS5 服务端并不支持 UDP,如 `ssh -D`;Shadowsocks/v2ray/Clash 支持)。线上的字节格式
/// 由 EngineKit 的 `SOCKS5UDPDatagram`(18 测试)+ `associateRequestBytes` 兜底;这里是 socket 编排。
/// `NWConnection` 文档线程安全,取 `@unchecked Sendable`——同扩展里其它 NW 包装。
final class SOCKS5UDPRelay: @unchecked Sendable {
    private let flow: NEAppProxyUDPFlow
    private let proxy: ProxyServerDTO
    private let control: NWConnectionByteStream   // TCP 控制连接,持有以保活 association
    private var relay: NWConnection?
    /// 本条 UDP flow 的连接上下文:泵在这里累计上下行字节(payload 计,不含 SOCKS5 封包头)——
    /// 供活动栏连接行(opened/closed 事件 + 周期回填)展示。provider 建,这里只加数。
    private let context: ConnectionContext
    /// 进程级计量(应用页累计/速率、状态栏合计):上行、下行字节。
    private let onTraffic: @Sendable (Int64, Int64) -> Void
    /// association 建立、泵即将开动时回调一次(provider 据此发 .opened + 进回填注册表)。
    private let onEstablished: @Sendable () -> Void
    // 结束时回调(只触发一次),让 provider 释放对本 relay 的强引用并发结束事件。
    private let onFinished: @Sendable (ConnectionFailureDTO?, ConnectionSideDTO?) -> Void
    private let finishLock = NSLock()
    private var finished = false

    init(
        flow: NEAppProxyUDPFlow, proxy: ProxyServerDTO,
        context: ConnectionContext, onTraffic: @escaping @Sendable (Int64, Int64) -> Void,
        onEstablished: @escaping @Sendable () -> Void,
        onFinished: @escaping @Sendable (ConnectionFailureDTO?, ConnectionSideDTO?) -> Void
    ) {
        self.flow = flow
        self.proxy = proxy
        self.context = context
        self.onTraffic = onTraffic
        self.control = NWConnectionByteStream(proxyServer: proxy)
        self.onEstablished = onEstablished
        self.onFinished = onFinished
    }

    /// 建立 association 并开泵。失败则关闭 flow(fail-open 不影响其它流量)。
    func start() async {
        do {
            // 与 TCP 拨上游同一套限时和失败归类。
            let relayEndpoint = try await ProxyTunnel.open(proxy, over: control) { _ in try await self.associate() }
            let relay = NWConnection(to: relayEndpoint, using: .ignoringSystemProxy(.udp))
            self.relay = relay
            try await ProxyTunnel.connectDirect(NWConnectionByteStream(connection: relay), limit: .seconds(10))
            onEstablished()
            pumpFlowToRelay()
            pumpRelayToFlow()
        } catch {
            udpLogger.error("UDP ASSOCIATE failed, closing flow: \(String(describing: error), privacy: .private)")
            teardown(FailureClassifier.classify(error, step: .proxyHandshake, at: proxy))
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
        }
    }

    func teardown(_ failure: ConnectionFailureDTO? = nil, endedBy side: ConnectionSideDTO? = nil) {
        finishLock.lock()
        let already = finished
        finished = true
        finishLock.unlock()
        control.close()
        relay?.cancel()
        if !already { onFinished(failure, side) } // 触发一次,provider 据此释放引用 + 发结束事件
    }

    // MARK: - association handshake（在 TCP 控制连接上）

    private func associate() async throws -> NWEndpoint {
        // greeting+认证复用 SOCKS5Handshake 的纯字节;命令用 ASSOCIATE 而非 CONNECT,所以不调
        // SOCKS5Connector.establish(它是 CONNECT),自己走一遍 handshake 到「发命令」这步。
        try await control.write(SOCKS5Handshake.greetingBytes(hasCredentials: proxy.username != nil))
        let method = try SOCKS5Handshake.parseMethodSelection(try await control.read(exactly: 2))
        if method == .usernamePassword {
            guard let username = proxy.username else { throw SOCKS5Error.authenticationRequired }
            try await control.write(try SOCKS5Handshake.authRequestBytes(username: username, password: proxy.password ?? ""))
            try SOCKS5Handshake.parseAuthReply(try await control.read(exactly: 2))
        }
        try await control.write(SOCKS5Handshake.associateRequestBytes())
        let (host, port) = try SOCKS5UDPDatagram.parseAssociateReply(try await readAssociateReply())
        return NWEndpoint.hostPort(
            host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 1080
        )
    }

    /// ASSOCIATE 回复和 CONNECT 回复同结构(VER REP RSV ATYP BND.ADDR BND.PORT),但长度随 ATYP 变。
    /// 先读固定 4 字节头看 ATYP,再按 ATYP 读地址 + 2 字节端口,凑齐整条交给 parseAssociateReply。
    private func readAssociateReply() async throws -> [UInt8] {
        var reply = try await control.read(exactly: 4)          // VER REP RSV ATYP
        let atyp = reply[3]
        let addrLen: Int
        switch atyp {
        case 0x01: addrLen = 4
        case 0x04: addrLen = 16
        case 0x03: addrLen = Int(try await control.read(exactly: 1).first ?? 0); reply.append(UInt8(addrLen))
        default: throw SOCKS5UDPError.malformed
        }
        reply += try await control.read(exactly: addrLen + 2)   // ADDR + PORT
        return reply
    }

    // MARK: - 双向泵

    private func pumpFlowToRelay() {
        // NEAppProxyUDPFlow.readDatagrams 现代签名:一批 (Data, NWEndpoint) 元组 + error。
        flow.readDatagrams { [weak self] datagrams, error in
            guard let self, let datagrams, error == nil else { self?.teardown(endedBy: .app); return }
            var sent: Int64 = 0
            for (data, endpoint) in datagrams {
                guard let (host, port) = ProxyDialer.hostPort(from: endpoint),
                      let framed = try? SOCKS5UDPDatagram.encode(host: host, port: port, payload: Array(data)) else { continue }
                self.relay?.send(content: Data(framed), completion: .idempotent)
                sent += Int64(data.count)
            }
            self.record(up: sent, down: 0)
            self.pumpFlowToRelay()
        }
    }

    private func pumpRelayToFlow() {
        relay?.receiveMessage { [weak self] data, _, _, error in
            guard let self, let data, error == nil else {
                self?.teardown(error.map { FailureClassifier.classify($0, step: .transfer) }, endedBy: .remote)
                return
            }
            if let decoded = try? SOCKS5UDPDatagram.decode(Array(data)),
               let port = NWEndpoint.Port(rawValue: decoded.port) {
                let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(decoded.host), port: port)
                self.flow.writeDatagrams([(Data(decoded.payload), endpoint)]) { _ in }
                self.record(up: 0, down: Int64(decoded.payload.count))
            }
            self.pumpRelayToFlow()
        }
    }

    /// 双向计量(payload 字节):连接级进 context(活动栏行),进程级经 onTraffic 批量上报
    /// (应用页累计/速率)——此前 UDP 完全没计量,应用页对 QUIC/UDP 大户恒 0 的根因。
    private func record(up: Int64, down: Int64) {
        guard up > 0 || down > 0 else { return }
        if up > 0 { context.addUp(up) }
        if down > 0 { context.received(down) }
        onTraffic(up, down)
    }
}
