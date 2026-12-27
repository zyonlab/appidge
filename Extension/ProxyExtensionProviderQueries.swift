import Foundation
import Network
import EngineKit
import IPCContract

/// app 主动来问的:诊断、对比走法。只读,不改任何配置。
extension ProxyExtensionProvider {
    func answerQuery(_ message: AppToExtensionMessage, transport: XPCFlowTransport) async {
        switch message {
        case .requestDiagnostic(let request):
            guard let diagnosticsRunner else { return }
            for result in await diagnosticsRunner.run(processID: request.processID, kinds: request.kinds) {
                await transport.deliver(.diagnosticResult(result))
            }
        case .checkRoute(let request):
            await transport.deliver(.routeChecked(checkRoute(request)))
        default: break
        }
    }

    /// 用真正转发时的拨号代码,把一个目标按直连和走代理各试一次(见 ``RouteTrialRunner``)。
    private func checkRoute(_ request: RouteCheckRequestDTO) async -> RouteCheckResultDTO {
        let host = request.host, port = request.port, serverName = request.serverName
        guard let endpointPort = Network.NWEndpoint.Port(rawValue: port) else {
            let invalid = RouteTrialDTO(failure: .init(step: .directConnect, cause: .other, at: nil, detail: nil), millis: 0)
            return RouteCheckResultDTO(id: request.id, direct: invalid, proxied: nil)
        }
        let endpoint = Network.NWEndpoint.hostPort(host: .init(host), port: endpointPort)
        async let direct = RouteTrialRunner.run(host: host, port: port, serverName: serverName) {
            let stream = NWConnectionByteStream(connection: NWConnection(to: endpoint, using: .ignoringSystemProxy(.tcp)))
            try await ProxyTunnel.connectDirect(stream, limit: .seconds(8))
            return stream
        }
        let route = resolvedRoute(rule: .proxied, proxyServerID: nil)
        if case .unavailable = route { return RouteCheckResultDTO(id: request.id, direct: await direct, proxied: nil) }
        let proxied = await RouteTrialRunner.run(host: host, port: port, serverName: serverName) { [roundRobinSelector] in
            NWConnectionByteStream(connection: try await ProxyDialer.open(
                route: route, to: ProxyTarget(host: host, port: port, resolvedRemotely: false), directEndpoint: endpoint, roundRobin: roundRobinSelector
            ).connection)
        }
        return RouteCheckResultDTO(id: request.id, direct: await direct, proxied: proxied)
    }
}
