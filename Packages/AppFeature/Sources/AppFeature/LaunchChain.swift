import Core
import Foundation

/// Readable form of ``ConnectionLogEntry/processPaths``: which app started this process, and through what.
public struct LaunchChain: Sendable, Equatable {
    /// The nearest app that isn't the process's own; nil for an app started normally, or when no app is involved (cron, launchd).
    public let app: String?
    /// Bundle of ``app``, for its icon.
    public let appPath: String?
    /// Signing identifier of ``app``, to write a rule for it; nil when unknown.
    public let appIdentifier: String?
    /// Everything worth naming, outermost first, ending with the process itself: iTerm, claude, python3.
    public let steps: [String]

    public init(_ paths: [String], launchers: [String] = []) {
        let own = paths.first.flatMap(Self.bundle)
        let appPath = paths.dropFirst().lazy.compactMap(Self.bundle).first { $0 != own }
        self.appPath = appPath
        app = appPath.map(Self.name)
        // The outermost process of the bundle is the app itself; inner ones are its helpers.
        let main = appPath.flatMap { app in paths.lastIndex { Self.bundle($0) == app } }
        appIdentifier = main.flatMap { launchers.indices.contains($0 - 1) ? launchers[$0 - 1] : nil }.flatMap { $0.isEmpty ? nil : $0 }
        var steps: [String] = []
        for path in paths {
            let name = Self.name(Self.bundle(path) ?? path)
            if !Self.plumbing.contains(name), !name.hasPrefix("iTermServer"), steps.last != name { steps.append(name) }
        }
        self.steps = steps.reversed()
    }

    /// The apps that started this process lately, most recent first.
    public static func apps(startingAnyOf log: [ConnectionLogEntry], _ process: ProcessID) -> [String] {
        var names: [String] = []
        for entry in log.filter({ $0.processID == process }).sorted(by: { $0.openedAt > $1.openedAt }) {
            if let app = entry.launchChain.app, !names.contains(app) { names.append(app) }
        }
        return names
    }

    private static let plumbing: Set = ["login", "sh", "bash", "zsh", "fish", "dash", "env", "sudo", "xpcproxy", "launchd"]

    /// The outermost app a path belongs to. Tools that merely live inside one don't count: git and python3 come from
    /// `Xcode.app/Contents/Developer`, and Python's framework carries a `Python.app`.
    static func bundle(_ path: String) -> String? {
        guard let end = path.range(of: ".app/Contents/") else { return nil }
        let isTool = path[..<end.lowerBound].contains(".framework/") || path[end.upperBound...].hasPrefix("Developer/")
        return isTool ? nil : String(path[..<end.lowerBound]) + ".app"
    }

    /// `…/claude/versions/2.1.3` is "claude", not "2.1.3".
    static func name(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let named = parts.last { $0.first?.isNumber == false && $0 != "versions" } ?? parts.last ?? path
        return named.hasSuffix(".app") ? String(named.dropLast(4)) : named
    }
}

extension ConnectionLogEntry {
    public var launchChain: LaunchChain { LaunchChain(processPaths ?? [], launchers: launchers ?? []) }
}
