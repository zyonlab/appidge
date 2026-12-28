import Foundation
import IPCContract

/// 替远程代理提前连好几条,下一条连接省掉「连代理 + 问好」的来回。
///
/// 只在划算时才预备:代理够远(本机的不预备),而且刚刚连着用过。没用上的 10 秒后关掉,不补;
/// 不用网时这里没有连接,也没有定时器。预备的那条万一已经断了,换一条新的重来,用户察觉不到。
public final class WarmPool<Stream: DialableStream>: @unchecked Sendable {
    private struct Spare {
        let server: ProxyServerDTO
        let stream: Stream
        let readyAt: ContinuousClock.Instant
    }

    private let lifetime: Duration
    private let worthwhile: Duration
    private let maxSpares: Int
    private let isUsable: @Sendable (Stream) -> Bool
    private let makeStream: @Sendable (ProxyServerDTO) -> Stream
    private let clock = ContinuousClock()

    private let lock = NSLock()
    private var spares: [Spare] = []
    private var preparing: [ProxyServerDTO] = []
    private var recentDials: [(server: ProxyServerDTO, at: ContinuousClock.Instant)] = []
    private var distant: [ProxyServerDTO] = []
    /// 清空后,清空前开始预备的那些不许再放进来。
    private var generation = 0

    public init(
        lifetime: Duration = .seconds(10), worthwhile: Duration = .milliseconds(5), maxSpares: Int = 4,
        isUsable: @escaping @Sendable (Stream) -> Bool, makeStream: @escaping @Sendable (ProxyServerDTO) -> Stream
    ) {
        self.lifetime = lifetime
        self.worthwhile = worthwhile
        self.maxSpares = maxSpares
        self.isUsable = isUsable
        self.makeStream = makeStream
    }

    /// 经 `server` 连到目标。
    public func dial(
        _ server: ProxyServerDTO, toHost host: String, port: UInt16, limits: ProxyTunnel.Limits = .standard
    ) async throws -> Stream {
        if let stream = take(server) {
            do {
                try await ProxyTunnel.request(server, toHost: host, port: port, over: stream, limits: limits)
                refill(server)
                return stream
            } catch let error as DialError where [.reset, .closedEarly].contains(error.failure.cause) {
                // 闲着时被代理关掉了。还没送过应用的数据,重来是安全的。
            }
        }
        let stream = makeStream(server)
        try await prepare(server, stream, limits)
        try await ProxyTunnel.request(server, toHost: host, port: port, over: stream, limits: limits)
        refill(server)
        return stream
    }

    public func removeAll() {
        let dropped = lock.withLock {
            generation += 1
            defer { (spares, preparing, recentDials, distant) = ([], [], [], []) }
            return spares
        }
        dropped.forEach { $0.stream.close() }
    }

    var spareCount: Int { lock.withLock { spares.count } }

    private func take(_ server: ProxyServerDTO) -> Stream? {
        while true {
            let spare: Spare? = lock.withLock {
                spares.firstIndex { $0.server == server }.map { spares.remove(at: $0) }
            }
            guard let spare else { return nil }
            if clock.now - spare.readyAt < lifetime, isUsable(spare.stream) { return spare.stream }
            spare.stream.close()
        }
    }

    /// 顺便量一下前半段要多久,决定这台值不值得预备。
    private func prepare(_ server: ProxyServerDTO, _ stream: Stream, _ limits: ProxyTunnel.Limits) async throws {
        let start = clock.now
        try await ProxyTunnel.prepare(server, over: stream, limits: limits)
        let isDistant = clock.now - start >= worthwhile
        lock.withLock {
            distant.removeAll { $0 == server }
            if isDistant { distant.append(server) }
        }
    }

    /// 最近 10 秒拨了几次,就预备「几次 - 1」条:偶尔一条连接不会多占代理。
    private func refill(_ server: ProxyServerDTO) {
        let now = clock.now
        let (missing, current) = lock.withLock {
            recentDials.removeAll { now - $0.at >= lifetime }
            recentDials.append((server, now))
            guard distant.contains(server) else { return (0, generation) }
            let wanted = min(recentDials.count { $0.server == server } - 1, maxSpares)
            let missing = max(0, wanted - spares.count { $0.server == server } - preparing.count { $0 == server })
            preparing += Array(repeating: server, count: missing)
            return (missing, generation)
        }
        for _ in 0..<missing { Task { await addSpare(server, current) } }
    }

    private func addSpare(_ server: ProxyServerDTO, _ startedIn: Int) async {
        let stream = makeStream(server)
        let isReady = (try? await prepare(server, stream, .hasFallback)) != nil
        let isKept = lock.withLock {
            guard startedIn == generation else { return false }
            if let index = preparing.firstIndex(of: server) { preparing.remove(at: index) }
            if isReady { spares.append(Spare(server: server, stream: stream, readyAt: clock.now)) }
            return isReady
        }
        guard isKept else { return stream.close() }
        try? await Task.sleep(for: lifetime)
        let expired = lock.withLock { spares.firstIndex { $0.stream === stream }.map { spares.remove(at: $0) } }
        expired?.stream.close()
    }
}
