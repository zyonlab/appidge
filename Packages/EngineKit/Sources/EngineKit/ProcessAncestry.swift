import Darwin

/// Who started a process: executable paths from the process itself outwards, e.g. `[python3, zsh, login, iTerm2]`.
///
/// Works inside the extension's sandbox because every pid is asked about directly; the full process list isn't readable there.
/// It has to run while the flow is being decided: a `curl` may be gone by the time the app hears about it.
public struct ProcessAncestry: Sendable {
    public static let limit = 12
    private let path: @Sendable (Int32) -> String?
    private let parent: @Sendable (Int32) -> Int32?
    private let responsible: @Sendable (Int32) -> Int32?

    public init(
        path: @escaping @Sendable (Int32) -> String?, parent: @escaping @Sendable (Int32) -> Int32?,
        responsible: @escaping @Sendable (Int32) -> Int32?
    ) {
        (self.path, self.parent, self.responsible) = (path, parent, responsible)
    }

    /// Parents first. The responsible process is added when they don't lead to it: the parent has quit, or launchd
    /// started an XPC service on behalf of an app (WebKit's networking process, for one).
    public func paths(ofPid pid: Int32) -> [String] {
        guard pid > 1, let own = path(pid) else { return [] }
        var paths = [own], seen: Set<Int32> = [pid], current = pid
        while paths.count < Self.limit, let next = parent(current), next > 1, seen.insert(next).inserted {
            if let nextPath = path(next) { paths.append(nextPath) }
            current = next
        }
        if let app = responsible(pid), app > 1, !seen.contains(app), let appPath = path(app) { paths.append(appPath) }
        return paths
    }
}

extension ProcessAncestry {
    public static let system = ProcessAncestry(path: systemPath, parent: systemParent, responsible: systemResponsible)

    private static let systemPath: @Sendable (Int32) -> String? = { pid in
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(bytes: buffer.prefix(Int(length)), encoding: .utf8) : nil
    }

    /// The short form also answers for other users' processes, such as the root-owned `login` between a terminal and its shell.
    private static let systemParent: @Sendable (Int32) -> Int32? = { pid in
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbsi_ppid)
    }

    /// The system's own record behind "App X wants to access…". Not in the public headers, so its absence must be harmless.
    private static let systemResponsible: @Sendable (Int32) -> Int32? = { pid in
        guard let responsibleFor else { return nil }
        let result = responsibleFor(pid)
        return result > 0 ? result : nil
    }

    private static let responsibleFor: (@convention(c) (pid_t) -> pid_t)? = {
        let anyImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let symbol = dlsym(anyImage, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()
}
