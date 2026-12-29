import Darwin

/// 正在监听本机代理端口的那一个进程。只认这一个,不认它的路径或签名:用 node 跑的代理和别的 node 程序路径完全相同。
///
/// 由 app 查出来下发:扩展在沙盒里读不到进程列表,也读不到别的进程开了哪些端口。
public struct LocalProxyProcessDTO: Sendable, Equatable, Hashable, Codable {
    public let port: UInt16
    public let pid: Int32
    /// 进程号会被系统重复使用,加上启动时间(微秒)才能确定是同一个进程。
    public let startedAt: UInt64
    /// 所在进程组,仅当组长是正常打开的 app 或系统服务;见 ``ProcessFamily``。
    public let appGroupID: Int32?
    public let appGroupStartedAt: UInt64?
    public let executablePath: String?

    public init(
        port: UInt16, pid: Int32, startedAt: UInt64, appGroupID: Int32? = nil, appGroupStartedAt: UInt64? = nil, executablePath: String? = nil
    ) {
        (self.port, self.pid, self.startedAt) = (port, pid, startedAt)
        (self.appGroupID, self.appGroupStartedAt, self.executablePath) = (appGroupID, appGroupStartedAt, executablePath)
    }
}

/// 一个进程的亲缘信息。App 和扩展用同一份采样代码,启动时间才能直接比较。
public struct ProcessFamily: Sendable, Equatable {
    public let pid: Int32
    /// nil = 系统没给,只能按进程号认。
    public let startedAt: UInt64?
    public let parentPid: Int32?
    public let parentStartedAt: UInt64?
    /// 仅当进程组的组长由 launchd 直接启动,也就是正常打开的 app 或系统服务。
    /// 终端、脚本、AI 工具里启动的程序,组长的父进程是 shell 之类,这里是 nil。
    public let appGroupID: Int32?
    public let appGroupStartedAt: UInt64?

    public init(
        pid: Int32, startedAt: UInt64? = nil, parentPid: Int32? = nil, parentStartedAt: UInt64? = nil,
        appGroupID: Int32? = nil, appGroupStartedAt: UInt64? = nil
    ) {
        (self.pid, self.startedAt, self.parentPid, self.parentStartedAt) = (pid, startedAt, parentPid, parentStartedAt)
        (self.appGroupID, self.appGroupStartedAt) = (appGroupID, appGroupStartedAt)
    }

    /// 和监听代理端口的 `proxy` 是不是同一个软件。判成是,这个进程就会直连,所以宁可漏判:
    /// - 同一个进程:ClashX(核心在 app 进程里)、mihomo、xray 都是自己监听自己出站;
    /// - 代理启动的子进程;
    /// - 同一个 app 里的进程(示例代理和它的 xray)。示例代理换节点会重启 xray,组长没变,新的 xray 当场就认得。
    ///
    /// 「启动了代理」和「同一个父进程」都不算:从同一个终端或 Claude Code 里启动代理,不等于它们是代理。
    public func isSameSoftware(as proxy: LocalProxyProcessDTO) -> Bool {
        if pid == proxy.pid { return startedAt == nil || startedAt == proxy.startedAt }
        if parentPid == proxy.pid { return parentStartedAt == nil || parentStartedAt == proxy.startedAt }
        guard let appGroupID, let appGroupStartedAt else { return false }
        return appGroupID == proxy.appGroupID && appGroupStartedAt == proxy.appGroupStartedAt
    }
}

// MARK: - 系统采样

extension ProcessFamily {
    /// 进程已退出或读不到时,只剩进程号。
    public static func sample(pid: Int32) -> ProcessFamily {
        guard let info = bsdInfo(pid) else { return ProcessFamily(pid: pid) }
        let parent = Int32(bitPattern: info.pbi_ppid), group = Int32(bitPattern: info.pbi_pgid)
        let leader = group == pid ? info : bsdInfo(group)
        // 组长已退出时查不到(或进程号已被别的组用了),按「不是 app」算。
        let appLeader = leader.flatMap { group > 1 && $0.pbi_ppid == 1 && $0.pbi_pgid == info.pbi_pgid ? $0 : nil }
        return ProcessFamily(
            pid: pid, startedAt: startTime(info), parentPid: parent, parentStartedAt: startTime(ofPid: parent),
            appGroupID: appLeader == nil ? nil : group, appGroupStartedAt: appLeader.map(startTime)
        )
    }

    /// 没有这个进程时返回 nil。
    public static func startTime(ofPid pid: Int32) -> UInt64? { bsdInfo(pid).map(startTime) }

    private static func startTime(_ info: proc_bsdinfo) -> UInt64 { info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec }

    private static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }
}
