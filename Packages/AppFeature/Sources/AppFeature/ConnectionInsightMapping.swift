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
        failure = dto.failure.map {
            Core.ConnectionFailure(
                step: .init(rawValue: $0.step.rawValue) ?? .transfer, cause: .init(rawValue: $0.cause.rawValue) ?? .other,
                at: $0.at, detail: $0.detail
            )
        }
    }
}
