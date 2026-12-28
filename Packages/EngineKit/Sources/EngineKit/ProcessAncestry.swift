import Darwin

/// Who started a process: the process itself first, then outwards, e.g. python3, zsh, login, iTerm2.
///
/// Works inside the extension's sandbox because every pid is asked about directly; the full process list isn't readable there.
/// It has to run while the flow is being decided: a `curl` may be gone by the time the app hears about it.
public struct ProcessAncestry: Sendable {
    public struct Member: Sendable, Equatable {
        public let path: String
        /// The kernel's record of the code signature, "" when unsigned. Unlike a file name it can't be borrowed by another vendor's
        /// properly signed app, but unsigned and ad-hoc signed programs choose it freely.
        public let identifier: String

        public init(path: String, identifier: String) { (self.path, self.identifier) = (path, identifier) }
    }

    public static let limit = 12
    private let path: @Sendable (Int32) -> String?
    private let identifier: @Sendable (Int32) -> String?
    private let parent: @Sendable (Int32) -> Int32?
    private let responsible: @Sendable (Int32) -> Int32?

    public init(
        path: @escaping @Sendable (Int32) -> String?, identifier: @escaping @Sendable (Int32) -> String? = { _ in nil },
        parent: @escaping @Sendable (Int32) -> Int32?, responsible: @escaping @Sendable (Int32) -> Int32?
    ) {
        (self.path, self.identifier, self.parent, self.responsible) = (path, identifier, parent, responsible)
    }

    /// Parents first. The responsible process is added when they don't lead to it: the parent has quit, or launchd
    /// started an XPC service on behalf of an app (WebKit's networking process, for one).
    public func members(ofPid pid: Int32) -> [Member] {
        guard pid > 1, let own = member(pid) else { return [] }
        var members = [own], seen: Set<Int32> = [pid], current = pid
        while members.count < Self.limit, let next = parent(current), next > 1, seen.insert(next).inserted {
            if let ancestor = member(next) { members.append(ancestor) }
            current = next
        }
        if let app = responsible(pid), app > 1, !seen.contains(app), let ancestor = member(app) { members.append(ancestor) }
        return members
    }

    public func paths(ofPid pid: Int32) -> [String] { members(ofPid: pid).paths }

    private func member(_ pid: Int32) -> Member? {
        path(pid).map { Member(path: $0, identifier: identifier(pid) ?? "") }
    }
}

extension [ProcessAncestry.Member] {
    public var paths: [String] { map(\.path) }
    /// Identifiers of everything but the process itself, for rules that also cover what an app starts.
    public var launchers: [String] { dropFirst().map(\.identifier) }
}

extension ProcessAncestry {
    public static let system = ProcessAncestry(
        path: systemPath, identifier: systemIdentifier, parent: systemParent, responsible: systemResponsible
    )

    private static let systemPath: @Sendable (Int32) -> String? = { pid in
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(bytes: buffer.prefix(Int(length)), encoding: .utf8) : nil
    }

    /// The same identifier the system reports for a flow's own process. Also absent from the public headers.
    private static let systemIdentifier: @Sendable (Int32) -> String? = { pid in
        guard let codeSigningStatus else { return nil }
        let identity: UInt32 = 11, header = 8 // CS_OPS_IDENTITY answers with a type and a length before the text.
        var buffer = [UInt8](repeating: 0, count: 1024)
        guard codeSigningStatus(pid, identity, &buffer, buffer.count) == 0 else { return nil }
        return String(bytes: buffer.dropFirst(header).prefix { $0 != 0 }, encoding: .utf8)
    }

    private static let codeSigningStatus: (@convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32)? = {
        let anyImage = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let symbol = dlsym(anyImage, "csops") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t, UInt32, UnsafeMutableRawPointer?, Int) -> Int32).self)
    }()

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
