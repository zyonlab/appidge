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
        case .checkTarget(let request):
            await transport.deliver(.targetChecked(checkTarget(request)))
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
            let stream = NWConnectionByteStream(connection: NWConnection(to: endpoint, using: .forwarding))
            try await ProxyTunnel.connectDirect(stream, limit: .seconds(8))
            return stream
        }
        let route = resolvedRoute(rule: .proxied, proxyServerID: nil)
        if case .unavailable = route { return RouteCheckResultDTO(id: request.id, direct: await direct, proxied: nil) }
        let proxied = await RouteTrialRunner.run(host: host, port: port, serverName: serverName) { [roundRobinSelector, warmPool] in
            NWConnectionByteStream(connection: try await ProxyDialer.open(
                route: route, to: ProxyTarget(host: host, port: port, resolvedRemotely: false), directEndpoint: endpoint,
                roundRobin: roundRobinSelector, warm: warmPool
            ).connection)
        }
        return RouteCheckResultDTO(id: request.id, direct: await direct, proxied: proxied)
    }

    /// 给 AI 排查用:只走规则指定的那条路。走法由这里按真正转发用的规则表算,不听 app 或 AI 的。
    private func checkTarget(_ request: TargetCheckRequestDTO) async -> TargetCheckResultDTO {
        let action = resolveAction(sourceID: request.app, launchers: request.launchers ?? [], hosts: [request.host], port: request.port)
        func viaProxy(_ serverID: String?) async -> RouteTrialDTO {
            // 没有代理可用时,openRemote 会抛错,不会改成直连。
            await trial(request, rule: .proxied, serverID: serverID)
        }
        switch action.rule {
        case .proxied:
            return TargetCheckResultDTO(id: request.id, rule: .proxied, trial: await viaProxy(action.serverID))
        case .direct where request.mayGoDirect:
            let direct = await trial(request, rule: .direct, serverID: nil)
            let needsComparison = direct.failure != nil && !(proxyConfig?.servers.isEmpty ?? true)
            return TargetCheckResultDTO(id: request.id, rule: .direct, trial: direct, proxied: needsComparison ? await viaProxy(nil) : nil)
        case .direct, .block, .observe:
            return TargetCheckResultDTO(id: request.id, rule: action.rule, trial: nil)
        }
    }

    private func trial(_ request: TargetCheckRequestDTO, rule: ProxyRuleDTO, serverID: String?) async -> RouteTrialDTO {
        guard let port = Network.NWEndpoint.Port(rawValue: request.port) else {
            return RouteTrialDTO(failure: .init(step: .directConnect, cause: .other, at: nil, detail: nil), millis: 0)
        }
        let endpoint = Network.NWEndpoint.hostPort(host: .init(request.host), port: port)
        return await RouteTrialRunner.run(host: request.host, port: request.port, serverName: request.serverName) {
            NWConnectionByteStream(connection: try await openRemote(to: endpoint, remoteHostname: nil, rule: rule, proxyServerID: serverID).connection)
        }
    }
}
