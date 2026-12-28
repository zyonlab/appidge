import Foundation
import Network
import AppFeature

/// Dials `host:port` once; an established TCP connection counts as reachable.
///
/// The name is resolved here and only addresses are dialled, without proxies: given a name, `NWConnection` follows the
/// system proxy settings even with `preferNoProxies`, and the system's proxy then "reaches" any host, real or not.
struct NWConnectionProxyProbe: ProxyReachabilityProbe {
    var timeout: Duration = .seconds(3)

    func isReachable(host: String, port: UInt16) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: port) else { return false }
        return await withTaskGroup(of: Bool.self) { group in
            for address in await Self.addresses(of: host, within: timeout) {
                group.addTask { await answers(address, port) }
            }
            defer { group.cancelAll() }
            for await isUp in group where isUp { return true }
            return false
        }
    }

    /// A lookup can block far longer than we want to wait; a late answer is dropped.
    private static func addresses(of host: String, within timeout: Duration) async -> [NWEndpoint.Host] {
        let box = ResumeOnce<[NWEndpoint.Host]>()
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            box.resume([])
        }
        defer { timeoutTask.cancel() }
        return await withCheckedContinuation { continuation in
            box.arm(continuation)
            DispatchQueue.global(qos: .utility).async { box.resume(resolve(host)) }
        }
    }

    private static func resolve(_ host: String) -> [NWEndpoint.Host] {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        return sequence(first: list, next: { $0?.pointee.ai_next }).compactMap { item in
            guard let info = item?.pointee else { return nil }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(info.ai_addr, info.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            return name.withUnsafeBufferPointer { $0.baseAddress.map { NWEndpoint.Host(String(cString: $0)) } }
        }
    }

    private func answers(_ host: NWEndpoint.Host, _ port: NWEndpoint.Port) async -> Bool {
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        let connection = NWConnection(host: host, port: port, using: parameters)
        let box = ResumeOnce<Bool>()
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            connection.cancel()
        }
        defer {
            timeoutTask.cancel()
            connection.cancel()
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.arm(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: box.resume(true)
                    case .failed, .cancelled: box.resume(false)
                    // The system keeps retrying a port nobody listens on instead of failing; a refusal is answer enough.
                    case .waiting(.posix(.ECONNREFUSED)): box.resume(false)
                    default: break
                    }
                }
                connection.start(queue: .global(qos: .utility))
            }
        } onCancel: {
            connection.cancel()
        }
    }
}

/// `CheckedContinuation` 只能 resume 一次;stateUpdateHandler 会多次回调,用锁守一次性。
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    func arm(_ continuation: CheckedContinuation<Value, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(_ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }
}

/// `LocalProxyProbing` 的真实现:连 127.0.0.1、发问候、收一小段应答。只碰本机,半秒没回就放弃。
struct NWLocalProxyProbe: LocalProxyProbing {
    var timeout: Duration = .milliseconds(500)

    func reply(to greeting: [UInt8], port: UInt16) async -> [UInt8]? {
        guard let port = NWEndpoint.Port(rawValue: port) else { return nil }
        let connection = NWConnection(to: .hostPort(host: "127.0.0.1", port: port), using: .tcp)
        connection.start(queue: .global(qos: .utility))
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            connection.cancel() // 未完成的收发会带错误回调,下面因此一定返回
        }
        defer {
            timeoutTask.cancel()
            connection.cancel()
        }
        return await withCheckedContinuation { continuation in
            connection.send(content: Data(greeting), completion: .contentProcessed { _ in })
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16) { data, _, _, _ in
                continuation.resume(returning: data.map(Array.init))
            }
        }
    }
}
