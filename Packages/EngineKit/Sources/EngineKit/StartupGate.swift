/// 会话刚起来、app 还没把配置送到的那几秒:扩展不知道用户的规则,不能替连接做主。
/// 以前这段时间一律直连,该走代理的连接就漏了出去。现在先扣住,配置到齐再照规则走。
public struct StartupGate: Sendable, Equatable {
    /// 决定一条连接怎么走,缺一不可的三份配置。
    public enum Piece: Sendable, CaseIterable { case rules, proxies, exclusions }
    public enum Outcome: Sendable, Equatable { case proceed, refuse }

    private var missing = Set(Piece.allCases)

    public init() {}

    public var isOpen: Bool { missing.isEmpty }

    public mutating func receive(_ piece: Piece) { missing.remove(piece) }

    public mutating func reset() { missing = Set(Piece.allCases) }

    /// 一条连接等到了时限。appidge 开着却没送来配置 = 出了问题,断开而不是偷偷直连;
    /// appidge 不在(崩溃、被强杀)= 没人会再送配置,放行,不能让整台电脑断网。
    public mutating func onTimeout(appIsRunning: Bool) -> Outcome {
        if isOpen { return .proceed }
        guard !appIsRunning else { return .refuse }
        missing = []
        return .proceed
    }
}
