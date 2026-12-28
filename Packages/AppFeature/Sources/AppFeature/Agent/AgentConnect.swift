import Foundation

/// AI 工具接进 appidge 的几种写法,供提示词引用。
public struct AgentConnect: Sendable {
    public let codex: String
    public let claudeCode: String
    /// 其他工具通用的 MCP 配置。
    public let config: String
    /// 不装 MCP,在终端里直接问一次。
    public let direct: String

    /// `tool` 是终端里直接问的那一次调用。
    public init(socketPath: String, tool: String = "get_status", arguments: [String: String] = [:]) {
        // The prompt goes to an AI service, so the account name in the path is left for the shell to fill in.
        let home = NSHomeDirectory()
        let path = socketPath.hasPrefix(home + "/") ? "$HOME" + socketPath.dropFirst(home.count) : socketPath
        codex = "codex mcp add appidge -- /usr/bin/nc -U \"\(path)\""
        claudeCode = "claude mcp add --scope user appidge -- /usr/bin/nc -U \"\(path)\""
        config = #"{"mcpServers":{"appidge":{"command":"/bin/sh","args":["-c","exec /usr/bin/nc -U \""# + path + #"\""]}}}"#
        let hello = #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"AI agent","version":"1"}}"#
        // 这条命令会被放进终端跑。应用标识是别的程序自己起的,带引号这类字符就不放进来,免得变成别的命令。
        let isSafe = arguments.values.joined().unicodeScalars.allSatisfy {
            !"'\"\\".unicodeScalars.contains($0) && $0.properties.generalCategory != .control
        }
        let (tool, arguments) = isSafe ? (tool, arguments) : ("get_status", [:])
        let pairs = arguments.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",")
        // 输入一结束 nc 就会断开,留几秒等回复。
        direct = """
        (echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":\(hello)}'
         echo '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
         echo '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"\(tool)","arguments":{\(pairs)}}}'
         sleep 3) | /usr/bin/nc -U "\(path)"
        """
    }
}
