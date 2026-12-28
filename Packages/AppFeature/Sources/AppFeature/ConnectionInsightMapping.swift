import Core
import IPCContract

/// 两边枚举的 rawValue 一一对应(由测试保证),所以按 rawValue 转换。
extension Core.ConnectionInsight {
    init(_ dto: IPCContract.ConnectionInsightDTO) {
        self.init(decision: dto.decision.flatMap { .init(rawValue: $0.rawValue) }, ruleID: dto.ruleID, isUDP: dto.isUDP)
        serverName = dto.serverName
        connectMillis = dto.connectMillis
        firstByteMillis = dto.firstByteMillis
        detour = dto.detour
        httpStatus = dto.httpStatus
        endedBy = dto.endedBy.flatMap { .init(rawValue: $0.rawValue) }
        failure = dto.failure.map(Core.ConnectionFailure.init)
    }
}

extension Core.ConnectionFailure {
    init(_ dto: IPCContract.ConnectionFailureDTO) {
        self.init(
            step: .init(rawValue: dto.step.rawValue) ?? .transfer, cause: .init(rawValue: dto.cause.rawValue) ?? .other,
            at: dto.at, detail: dto.detail
        )
    }
}

extension Core.RouteTrial {
    init(_ dto: IPCContract.RouteTrialDTO) {
        self.init(
            failure: dto.failure.map(Core.ConnectionFailure.init), replied: dto.replied, httpStatus: dto.httpStatus, millis: dto.millis
        )
    }
}

public extension Core.RouteCheck {
    var requestMessage: IPCContract.AppToExtensionMessage {
        .checkRoute(.init(id: id, host: host, port: port, serverName: serverName))
    }
}

public extension Core.TargetCheck {
    var requestMessage: IPCContract.AppToExtensionMessage {
        .checkTarget(.init(id: id, app: processID.value, host: host, port: port, serverName: serverName, mayGoDirect: mayGoDirect))
    }
}
