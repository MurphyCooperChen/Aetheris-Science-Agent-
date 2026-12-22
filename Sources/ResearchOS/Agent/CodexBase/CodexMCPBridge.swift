import Foundation

// MARK: - MCP 接入新循环（FR-8）

/// MCP 客户端接入新循环（对照 `codex-rs/core/src/mcp.rs`）：
/// 复用 `AgentMCPClient` stdio 传输层；工具名 Codex 形态 `mcp__<server>__<tool>`；
/// 发现转 `CodexToolDefinition`；调用结果回填；工具级错误按 RespondToModel 语义
/// 转文本回传模型（不中断 turn）。
@MainActor
final class CodexMCPBridge {
    static let prefix = "mcp__"

    private let client: AgentMCPClient
    private let serverName: String
    private var cachedDefinitions: [CodexToolDefinition]?

    init(client: AgentMCPClient, serverName: String = "aetheris") {
        self.client = client
        self.serverName = serverName
    }

    /// 是否 MCP 工具调用（限定名形态）。
    static func isMCPTool(_ name: String) -> Bool {
        name.hasPrefix(prefix)
    }

    /// 限定名 `mcp__server__tool` → server 内工具名。
    static func localName(qualified: String) -> String? {
        guard isMCPTool(qualified) else { return nil }
        let rest = String(qualified.dropFirst(prefix.count))
        guard let separator = rest.range(of: "__") else { return nil }
        let tool = String(rest[separator.upperBound...])
        return tool.isEmpty ? nil : tool
    }

    /// 工具发现（带缓存）。首次发现前启动 stdio 子进程；协议/传输错误上抛，
    /// 宿主降级为仅内置工具。生产路径只构造桥而不显式 start 也能工作。
    func discover() async throws -> [CodexToolDefinition] {
        if let cachedDefinitions { return cachedDefinitions }
        try await client.start()
        let descriptors = try await client.listTools()
        let definitions = descriptors.map { descriptor in
            CodexToolDefinition(
                name: Self.prefix + serverName + "__" + descriptor.name,
                description: descriptor.description,
                parameters: (try? JSONDecoder().decode(
                    CodexJSONValue.self,
                    from: Data(descriptor.inputSchemaJSON.utf8)
                )) ?? .object([:])
            )
        }
        cachedDefinitions = definitions
        return definitions
    }

    /// 执行一次 MCP 调用。工具级失败转文本回传（RespondToModel 语义），不抛出。
    func call(_ call: CodexToolCall) async -> String {
        guard let localName = Self.localName(qualified: call.name) else {
            return "MCP 调用失败：非法工具限定名 \(call.name)"
        }
        guard let data = call.arguments.data(using: .utf8),
              let arguments = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return "MCP 调用失败：arguments 不是 JSON 对象"
        }
        do {
            return try await client.callTool(name: localName, arguments: arguments)
        } catch {
            return "MCP 调用失败：\(error.localizedDescription)"
        }
    }

    /// 释放子进程（会话切换/界面销毁时调用）。
    func shutdown() async {
        await client.stop()
    }
}
