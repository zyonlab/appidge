public enum AppToExtensionMessage: Sendable, Equatable, Codable {
    case applyRuleSet(RuleSetMessage)
    case requestDiagnostic(DiagnosticRequestDTO)
    case applyProxyConfig(ProxyConfigMessage)
    case applyRoutingMode(ProxyRoutingModeDTO)
    /// 开/关逐连接抓包(.dmp)。
    case setPacketCapture(Bool)
    /// 设置 proxied 进程的 UDP 处理策略。
    case setUDPPolicy(UDPPolicyDTO)
    /// 本机代理是哪几个进程。
    case applyProcessOriginExclusions(ProcessOriginExclusionMessage)
    /// 无痕:扩展不再往磁盘写日志和抓包。
    case setIncognito(Bool)
    /// 删掉扩展已经存下的日志和抓包文件。
    case clearHistory
    /// 旧扩展解不出这个 case,会忽略;app 侧有超时。
    case checkRoute(RouteCheckRequestDTO)
    /// 同上,旧扩展会忽略。
    case checkTarget(TargetCheckRequestDTO)
}

public enum ExtensionToAppMessage: Sendable, Equatable, Codable {
    case flowStatsBatch(FlowStatsBatchMessage)
    case diagnosticResult(DiagnosticResultDTO)
    case engineFailure(reason: String)
    case connectionEvent(ConnectionEventDTO)
    /// 怀疑有连接在绕圈,app 只提醒。后两项是 95 及更早的扩展留下的,不再使用;用 ``loopSuspected(source:target:)`` 构造。
    case loopDetected(signature: String, processID: ProcessIdentifierDTO?, executablePath: String?)
    /// 扩展 `startProxy` 时向 app 报告自己的版本(`CFBundleVersion`)——app 拿它跟包内嵌扩展版本
    /// 比对,检测"会话绑在旧 provider 上"的僵尸态(反复热升级后系统把流量交给待卸载的旧实例)。
    case extensionReady(version: String)
    /// 扩展报告**已落地配置**的指纹(``ConfigFingerprint``,三个时机:apply 落地后防抖上报 /
    /// 版本回报同批 / 低频心跳)。app 与「用当前 state 生成的期望指纹」比对,不一致 ⟹ 配置分叉
    /// ⟹ 全量 resync 自愈——推送是 fire-and-forget,这条对账闭环把「静默分叉」压缩到最多
    /// 一个上报周期。旧版 app 解不出这个 case 会整体丢弃该消息,安全降级。
    case configFingerprintReported(String)
    case routeChecked(RouteCheckResultDTO)
    case targetChecked(TargetCheckResultDTO)
}

public extension ExtensionToAppMessage {
    /// 只是怀疑成环(短时间内连接太密集):不带来源双信号,app 只提醒,不改任何应用的走向。
    /// 正常应用也会突发大量连接,凭速率判断曾把 Claude Code 永久改成直连。
    static func loopSuspected(source: String, target: String) -> Self {
        .loopDetected(signature: "\(source) → \(target)", processID: nil, executablePath: nil)
    }
}
