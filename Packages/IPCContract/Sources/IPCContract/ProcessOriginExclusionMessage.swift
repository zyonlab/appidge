/// App 查到的本机代理进程,下发给扩展:它们自己的连接不能再送进代理,否则会绕圈。
public struct ProcessOriginExclusionMessage: Sendable, Equatable, Codable {
    /// 扩展只认这些进程(和它们的同伴,见 ``ProcessFamily``)。
    public let processes: [LocalProxyProcessDTO]
    /// 以下四项只给 95 及更早的扩展用:升级期间旧扩展可能还在跑,缺了这些字段它会整条丢弃。
    public let identifiers: [String]
    public let executablePaths: [String]
    public let hardBypassIdentifiers: [String]
    public let hardBypassExecutablePaths: [String]
    /// 主 App 在自身进程里解析出的真实 bundle 根路径。系统扩展安装后运行在
    /// `/Library/SystemExtensions/...`，不能再靠向上遍历 `Bundle.main` 找宿主，必须由 App 经 XPC 下发。
    public let hostAppBundlePath: String?

    public init(
        processes: [LocalProxyProcessDTO] = [], identifiers: [String], executablePaths: [String] = [],
        hardBypassIdentifiers: [String] = [], hardBypassExecutablePaths: [String] = [],
        hostAppBundlePath: String? = nil
    ) {
        self.processes = processes
        self.identifiers = identifiers
        self.executablePaths = executablePaths
        self.hardBypassIdentifiers = hardBypassIdentifiers
        self.hardBypassExecutablePaths = hardBypassExecutablePaths
        self.hostAppBundlePath = hostAppBundlePath
    }
}
