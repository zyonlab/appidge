/// AI 工具接进 appidge 的几种写法,供提示词引用。
public struct AgentConnect: Sendable {
    public let codex: String
    public let claudeCode: String
    /// 其他工具通用的 MCP 配置。
    public let config: String
    /// 不装 MCP,在终端里直接问一次。
    public let direct: String

    public init(socketPath: String) {
        codex = "codex mcp add appidge -- /usr/bin/nc -U \"\(socketPath)\""
        claudeCode = "claude mcp add --scope user appidge -- /usr/bin/nc -U \"\(socketPath)\""
        config = #"{"mcpServers":{"appidge":{"command":"/usr/bin/nc","args":["-U",""# + socketPath + #""]}}}"#
        let hello = #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"AI agent","version":"1"}}"#
        // 输入一结束 nc 就会断开,留几秒等回复。
        direct = """
        (echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":\(hello)}'
         echo '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
         echo '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_status","arguments":{}}}'
         sleep 3) | /usr/bin/nc -U "\(socketPath)"
        """
    }
}
