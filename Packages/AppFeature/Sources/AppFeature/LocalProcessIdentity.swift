import Core
import Darwin
import IPCContract
import Security

/// 监听某个本机端口的一个进程。
public struct LocalProcessIdentity: Sendable, Equatable {
    /// 只用来显示;未签名的程序没有。
    public let signingIdentifier: String?
    public let process: LocalProxyProcess

    public init(signingIdentifier: String? = nil, process: LocalProxyProcess) {
        self.signingIdentifier = signingIdentifier
        self.process = process
    }
}

/// 查出监听某个本机端口的进程。「什么时候该查」在 ``LocalProxyOriginDiscovery``。
public protocol LocalProcessIdentityResolving: Sendable {
    /// 同一个端口可能有好几个进程在监听(主进程加几个工作进程),都要。没人监听时为空,这很常见,不是错误。
    func identities(forListeningPort port: UInt16) async -> [LocalProcessIdentity]
}

/// 测试专用:按端口预置结果,记录查过哪些端口。
public actor MockLocalProcessIdentityResolver: LocalProcessIdentityResolving {
    private let scripted: [UInt16: [LocalProcessIdentity]]
    public private(set) var calls: [UInt16] = []

    public init(scripted: [UInt16: [LocalProcessIdentity]] = [:]) { self.scripted = scripted }

    public func identities(forListeningPort port: UInt16) async -> [LocalProcessIdentity] {
        calls.append(port)
        return scripted[port] ?? []
    }
}

/// 真实实现:逐个进程看它打开的端口。只能在 app 里跑,扩展的沙盒读不到这些。
///
/// `@unchecked Sendable`:没有可变状态,每次都是独立的系统调用。
public final class LibprocSecCodeProcessIdentityResolver: LocalProcessIdentityResolving, @unchecked Sendable {
    public init() {}

    public func identities(forListeningPort port: UInt16) async -> [LocalProcessIdentity] {
        Self.allPids().filter { Self.isListening($0, on: port) }.compactMap { pid in
            let family = ProcessFamily.sample(pid: pid)
            guard let startedAt = family.startedAt else { return nil }
            return LocalProcessIdentity(
                signingIdentifier: Self.signingIdentifier(forPid: pid),
                process: LocalProxyProcess(
                    port: port, pid: pid, startedAt: startedAt, appGroupID: family.appGroupID,
                    appGroupStartedAt: family.appGroupStartedAt, executablePath: Self.executablePath(forPid: pid)
                )
            )
        }
    }

    // MARK: - 谁在监听

    private static func allPids() -> [pid_t] {
        // 先问要多大,再多留一点给这期间新起的进程。
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(max(0, Int(count))).filter { $0 > 0 }
    }

    /// 要看完所有端口:xray 常常同时开 SOCKS 和 HTTP 两个。读不了的进程(别的用户的)当作没有。
    private static func isListening(_ pid: pid_t, on port: UInt16) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)
        guard read > 0 else { return false }
        let socketSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        return fds.prefix(Int(read) / MemoryLayout<proc_fdinfo>.stride).contains { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, socketSize) == socketSize,
                  info.psi.soi_kind == SOCKINFO_TCP, info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN else { return false }
            // 端口以网络字节序放在低 16 位。
            return UInt16(bigEndian: UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)) == port
        }
    }

    // MARK: - SecCode:pid → 签名标识

    /// 用 SecCode 取该 pid 当前运行进程的签名标识(`kSecCodeInfoIdentifier`)。
    /// 未签名/ad-hoc 签名/查询失败一律返回 nil(预期情形,不是错误)。
    private static func signingIdentifier(forPid pid: pid_t) -> String? {
        var guestCode: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode) == errSecSuccess,
              let guestCode else { return nil }

        // SecCode → SecStaticCode 的规范转换方式:直接强转不是文档化的路径,
        // SecCodeCopyStaticCode 才是。
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(guestCode, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }

        var signingInfo: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(
            staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo
        )
        guard infoStatus == errSecSuccess, let info = signingInfo as? [String: Any] else { return nil }

        return info[kSecCodeInfoIdentifier as String] as? String
    }

    // MARK: - libproc:pid → 可执行文件路径

    /// 同一个 pid 顺带查它的可执行文件路径——未签名进程也能拿到这个信号(见类型注释「为什么
    /// 两路信号都要」)。查不到(权限不足/进程已退出的竞态)返回 nil。
    private static func executablePath(forPid pid: pid_t) -> String? {
        var buffer = [Int8](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(MAXPATHLEN)) > 0 else { return nil }
        // `String(cString:)` on `[Int8]` is deprecated；手动截到 NUL 再按 UTF8 解码。
        // 本仓库自定义 lint 规则要 `String(bytes:encoding:)` 而非 `String(decoding:as:)`。
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8)
    }
}
