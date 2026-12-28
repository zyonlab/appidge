import Foundation
import Network
import Testing
@testable import appidge

/// Real sockets, this Mac only.
@Suite("Proxy probe") struct ProxyProbeTests {
    @Test("a listening port answers; a closed one and a name that doesn't exist don't") func probe() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { $0.cancel() }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
        let port = try #require(listener.port?.rawValue)
        let probe = NWConnectionProxyProbe()
        #expect(await probe.isReachable(host: "127.0.0.1", port: port))
        #expect(await probe.isReachable(host: "localhost", port: port))
        // With a system proxy set, this used to come back as reachable.
        #expect(await probe.isReachable(host: "proxy.invalid", port: port) == false)
        listener.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await probe.isReachable(host: "127.0.0.1", port: port) == false)
    }
}
