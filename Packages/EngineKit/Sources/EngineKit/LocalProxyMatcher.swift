import IPCContract

/// 一条连接是不是本机代理自己发出来的。
///
/// 是就不能再送进代理,否则会绕圈;不是就必须按用户规则走,哪怕它和代理用的是同一个可执行文件。
public enum LocalProxyMatcher {
    public enum Verdict: Sendable, Equatable {
        case proxy
        case other
        /// 可执行文件和代理相同,但 app 认出来的那个代理进程已经不在了:这可能是刚重启的代理,也可能是无关的程序。
        /// app 重新认出来之前,不能送进代理,也不能放行。
        case unidentified
    }

    /// `startTime` 查一个进程号现在的启动时间,没有这个进程时返回 nil。
    public static func judge(
        _ flow: ProcessFamily?, executablePath: String?, proxies: [LocalProxyProcessDTO], startTime: (Int32) -> UInt64?
    ) -> Verdict {
        guard let flow, !proxies.isEmpty else { return .other }
        if proxies.contains(where: flow.isSameSoftware(as:)) { return .proxy }
        guard let executablePath else { return .other }
        let samePath = proxies.filter { $0.executablePath == executablePath }
        guard !samePath.isEmpty else { return .other }
        return samePath.contains { startTime($0.pid) == $0.startedAt } ? .other : .unidentified
    }
}
