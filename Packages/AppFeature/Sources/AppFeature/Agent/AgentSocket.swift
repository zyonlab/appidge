import Darwin
import Foundation

/// 只给本机当前用户用的 Unix 套接字,逐行收发。没人连接时不占 CPU。
/// 全部状态只在 `queue` 上读写,`@unchecked Sendable` 担这份线程安全。
final class AgentSocket: @unchecked Sendable {
    typealias ConnectionID = Int32

    struct Failure: Error { let message: String }

    private struct Connection {
        let source: any DispatchSourceRead
        var buffer = Data()
    }

    private static let connectionCap = 4
    private static let lineCap = 64 << 10

    private let path: String
    private let onLine: @Sendable (ConnectionID, Data) -> Void
    private let onClose: @Sendable (ConnectionID) -> Void
    private let queue = DispatchQueue(label: "com.appidge.agent", qos: .utility)
    private var listener: (any DispatchSourceRead)?
    private var fileID: ino_t = 0
    private var connections: [ConnectionID: Connection] = [:]

    init(path: String, onLine: @escaping @Sendable (ConnectionID, Data) -> Void, onClose: @escaping @Sendable (ConnectionID) -> Void) {
        (self.path, self.onLine, self.onClose) = (path, onLine, onClose)
    }

    func start() throws { try queue.sync { try listen() } }

    func stop() {
        queue.sync {
            guard listener != nil else { return }
            listener?.cancel()
            listener = nil
            connections.keys.forEach(close)
            // 重启时接班的实例可能已经换上了自己的套接字,别删错。
            if Self.inode(path) == fileID { unlink(path) }
        }
    }

    func send(_ line: Data, to id: ConnectionID) {
        queue.async { [self] in
            guard connections[id] != nil else { return }
            var rest = line + [0x0A]
            while !rest.isEmpty {
                let sent = rest.withUnsafeBytes { write(id, $0.baseAddress, $0.count) }
                if sent < 0, errno == EINTR { continue }
                guard sent > 0 else { return close(id) }
                rest.removeFirst(sent)
            }
        }
    }

    private func listen() throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8), capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw Failure(message: "path too long") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Self.lastError() }
        // 只清掉上次留下的套接字,别的文件不碰。
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK { unlink(path) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // 先收紧权限再开始接受连接。
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(descriptor, 4) == 0 else {
            let error = Self.lastError()
            Darwin.close(descriptor)
            throw error
        }
        fileID = Self.inode(path)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.accept(descriptor) }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
        listener = source
    }

    private func accept(_ descriptor: Int32) {
        let id = Darwin.accept(descriptor, nil, nil)
        guard id >= 0 else { return }
        var user = uid_t.max, group = gid_t.max
        guard getpeereid(id, &user, &group) == 0, user == getuid(), connections.count < Self.connectionCap else {
            Darwin.close(id)
            return
        }
        var isOn: Int32 = 1, timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(id, SOL_SOCKET, SO_NOSIGPIPE, &isOn, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(id, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let source = DispatchSource.makeReadSource(fileDescriptor: id, queue: queue)
        source.setEventHandler { [weak self] in self?.receive(id) }
        source.setCancelHandler { Darwin.close(id) }
        connections[id] = Connection(source: source)
        source.resume()
    }

    private func receive(_ id: ConnectionID) {
        var chunk = [UInt8](repeating: 0, count: 16 << 10)
        let count = read(id, &chunk, chunk.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0, var buffer = connections[id]?.buffer else { return close(id) }
        buffer.append(contentsOf: chunk[..<count])
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            if !line.isEmpty { onLine(id, line) }
        }
        guard buffer.count <= Self.lineCap else { return close(id) }
        connections[id]?.buffer = buffer
    }

    private func close(_ id: ConnectionID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.source.cancel()
        onClose(id)
    }

    private static func inode(_ path: String) -> ino_t {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : 0
    }

    private static func lastError() -> Failure { Failure(message: String(cString: strerror(errno))) }
}
