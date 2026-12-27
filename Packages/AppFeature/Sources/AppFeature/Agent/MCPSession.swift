import Foundation

/// 一条 MCP 连接:逐行 JSON-RPC。只认协议,不碰状态。
@MainActor
final class MCPSession {
    typealias Object = [String: Any]
    /// 参数:工具名、入参、客户端名。
    typealias ToolCall = @MainActor (String, Object, String) async throws -> Object

    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private let onCall: ToolCall
    /// 对方自称的名字,只供展示。
    private(set) var client = "?"

    init(onCall: @escaping ToolCall) { self.onCall = onCall }

    /// 通知没有回复,返回 nil。
    func handle(_ line: Data) async -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: line) else { return failure(NSNull(), -32700, "Parse error") }
        guard let message = json as? Object, let method = message["method"] as? String else {
            return failure(NSNull(), -32600, "Invalid request")
        }
        guard let id = message["id"], id is String || id is NSNumber else { return nil }
        let params = message["params"] as? Object ?? [:]
        switch method {
        case "initialize": return success(id, greet(params))
        case "ping": return success(id, [:])
        case "tools/list": return success(id, ["tools": AgentToolList.tools])
        case "tools/call": return await call(id, params)
        default: return failure(id, -32601, "Method not found")
        }
    }

    private func greet(_ params: Object) -> Object {
        if let info = params["clientInfo"] as? Object, let name = info["title"] as? String ?? info["name"] as? String {
            client = HostMask.clean(name, limit: 40)
        }
        let asked = params["protocolVersion"] as? String ?? ""
        return [
            "protocolVersion": Self.versions.contains(asked) ? asked : Self.versions[0],
            "capabilities": ["tools": Object()],
            "serverInfo": ["name": "appidge", "version": "1"],
            "instructions": AgentToolList.instructions
        ]
    }

    private func call(_ id: Any, _ params: Object) async -> Data? {
        guard let name = params["name"] as? String else { return failure(id, -32602, "Missing tool name") }
        do {
            return success(id, content(try await onCall(name, params["arguments"] as? Object ?? [:], client)))
        } catch let error as AgentToolError {
            return success(id, ["content": [["type": "text", "text": error.message]], "isError": true])
        } catch {
            return failure(id, -32603, "Internal error")
        }
    }

    private func content(_ result: Object) -> Object {
        let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
        return ["content": [["type": "text", "text": data.map { String(bytes: $0, encoding: .utf8) ?? "" } ?? ""]]]
    }

    private func success(_ id: Any, _ result: Object) -> Data? { encode(["jsonrpc": "2.0", "id": id, "result": result]) }

    private func failure(_ id: Any, _ code: Int, _ message: String) -> Data? {
        encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object])
    }

    private func encode(_ object: Object) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
}
