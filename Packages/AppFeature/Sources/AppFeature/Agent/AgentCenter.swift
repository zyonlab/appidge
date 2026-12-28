import Core
import Foundation
import Observation

/// AI 助手的总开关、权限、待确认的建议和最近的调用。界面只读它。
@MainActor
@Observable
public final class AgentCenter {
    /// 一次调用;只在内存里,退出就没了。
    public struct Call: Sendable, Identifiable {
        public let id: Int
        public let date: Date
        public let client: String
        public let tool: String
        /// 问的是哪个应用,没有就空着。
        public let subject: String?
        public let failed: Bool
    }

    public private(set) var isEnabled = false
    /// 开了却没开成的原因。
    public private(set) var startError: String?
    public private(set) var calls: [Call] = []
    public private(set) var proposals: [AgentProposal] = []
    public private(set) var access: AgentAccess
    /// 正连着的客户端自称的名字。
    public var clients: [String] { _ = clientsVersion; return sessions.values.map(\.client).filter { $0 != "?" }.sorted() }
    public var pending: AgentProposal? { proposals.first { $0.status == .pending } }
    /// 有新建议要用户决定。
    @ObservationIgnored public var onProposal: (@MainActor () -> Void)?

    public let socketPath: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let tools: AgentTools
    @ObservationIgnored private var socket: AgentSocket?
    @ObservationIgnored private var sessions: [AgentSocket.ConnectionID: MCPSession] = [:]
    private var clientsVersion = 0

    public static var defaultSocketPath: String {
        ConnectionLogFileStore.defaultFileURL.deletingLastPathComponent().appendingPathComponent("mcp.sock").path
    }

    public init(
        store: Store, socketPath: String = AgentCenter.defaultSocketPath, defaults: UserDefaults = .standard,
        isStopped: @escaping @MainActor () -> Bool
    ) {
        self.socketPath = socketPath
        self.defaults = defaults
        tools = AgentTools(store: store, isStopped: isStopped)
        access = AgentAccess(canPropose: defaults.bool(forKey: "agent.canPropose"), showsHosts: defaults.bool(forKey: "agent.showsHosts"))
    }

    /// 启动时按上次的选择打开。
    public func restore() {
        if defaults.bool(forKey: "agent.enabled"), !isEnabled { setEnabled(true) }
    }

    public func setEnabled(_ isOn: Bool) {
        defaults.set(isOn, forKey: "agent.enabled")
        if isOn { start() } else { stop() }
    }

    public func setAccess(_ access: AgentAccess) {
        self.access = access
        defaults.set(access.canPropose, forKey: "agent.canPropose")
        defaults.set(access.showsHosts, forKey: "agent.showsHosts")
    }

    /// 用户选中一条连接交给 AI;返回写进提示词的编号。
    public func share(_ entry: ConnectionLogEntry) -> String { tools.share(entry) }

    /// 写进提示词的应用名和标识。它们来自外部程序,去掉换行和控制字符。
    public func name(of app: ProcessID) -> String { tools.name(app) }
    public func identifier(of app: ProcessID) -> String { HostMask.clean(tools.shown(app), limit: 200) }

    /// What `diagnose_app` takes for this app; unlike `identifier`, never shortened.
    public func query(for app: ProcessID) -> String { tools.shown(app) }

    /// 清除记录时一起忘掉选过的连接。
    public func forgetRecords() { tools.forgetRecords() }

    public func resolve(_ proposal: AgentProposal, accept: Bool) {
        tools.resolve(proposal.id, accept: accept)
        proposals = tools.proposals
    }

    /// 退出时关掉套接字,不改开关。
    public func stop() {
        socket?.stop()
        socket = nil
        sessions = [:]
        clientsVersion += 1
        (isEnabled, startError, proposals) = (false, nil, [])
        tools.forget()
    }

    private func start() {
        guard socket == nil else { return }
        let socket = AgentSocket(path: socketPath) { [weak self] id, line in
            Task { @MainActor in await self?.receive(line, from: id) }
        } onClose: { [weak self] id in
            Task { @MainActor in self?.closed(id) }
        }
        do {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: socketPath).deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try socket.start()
            (self.socket, isEnabled, startError) = (socket, true, nil)
        } catch {
            startError = (error as? AgentSocket.Failure)?.message ?? error.localizedDescription
        }
    }

    private func receive(_ line: Data, from id: AgentSocket.ConnectionID) async {
        guard let socket else { return }
        let session = sessions[id] ?? MCPSession { [weak self] name, arguments, client in
            guard let self else { throw AgentToolError(message: "appidge is closing.") }
            return try await run(name, arguments, client)
        }
        sessions[id] = session
        let client = session.client
        let reply = await session.handle(line)
        if session.client != client { clientsVersion += 1 }
        if let reply { socket.send(reply, to: id) }
    }

    private func closed(_ id: AgentSocket.ConnectionID) {
        sessions[id] = nil
        clientsVersion += 1
    }

    private func run(_ name: String, _ arguments: [String: Any], _ client: String) async throws -> [String: Any] {
        let subject = (arguments["app"] as? String).map { HostMask.clean($0, limit: 60) }
        do {
            let known = proposals.count { $0.status == .pending }
            let result = try await tools.call(name, arguments, access: access, client: client)
            note(name, subject, client, failed: false)
            if tools.proposals != proposals {
                proposals = tools.proposals
                if proposals.count(where: { $0.status == .pending }) > known { onProposal?() }
            }
            return result
        } catch {
            note(name, subject, client, failed: true)
            throw error
        }
    }

    private func note(_ tool: String, _ subject: String?, _ client: String, failed: Bool) {
        calls.insert(Call(id: (calls.first?.id ?? 0) + 1, date: Date(), client: client,
                          tool: HostMask.clean(tool, limit: 40), subject: subject, failed: failed), at: 0)
        if calls.count > 50 { calls.removeLast() }
    }
}
