import Foundation

// MARK: - Usage

/// turn 级 token 用量；字段与 Codex `codex-rs/exec/src/exec_events.rs` 的
/// `Usage` 一致（真实形态见 evidence/s3-synthetic-*.json 的 turn.completed）。
struct CodexUsage: Codable, Equatable {
    var inputTokens: Int = 0
    var cachedInputTokens: Int = 0
    var cacheWriteInputTokens: Int = 0
    var outputTokens: Int = 0
    var reasoningOutputTokens: Int = 0

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case cacheWriteInputTokens = "cache_write_input_tokens"
        case outputTokens = "output_tokens"
        case reasoningOutputTokens = "reasoning_output_tokens"
    }

    init(
        inputTokens: Int = 0,
        cachedInputTokens: Int = 0,
        cacheWriteInputTokens: Int = 0,
        outputTokens: Int = 0,
        reasoningOutputTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteInputTokens = cacheWriteInputTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        cachedInputTokens = try container.decodeIfPresent(Int.self, forKey: .cachedInputTokens) ?? 0
        cacheWriteInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheWriteInputTokens) ?? 0
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        reasoningOutputTokens = try container.decodeIfPresent(Int.self, forKey: .reasoningOutputTokens) ?? 0
    }
}

// MARK: - 状态枚举（对照 exec_events.rs 的 snake_case 状态）

/// 通用 item 状态（mcp_tool_call 等）。
enum CodexItemStatus: String, Codable, Equatable {
    case inProgress = "in_progress"
    case completed
    case failed
}

/// command_execution 状态；源码多出 `declined`（审批拒绝）。
enum CodexCommandStatus: String, Codable, Equatable {
    case inProgress = "in_progress"
    case completed
    case failed
    case declined
}

/// file_change 补丁状态。
enum CodexPatchStatus: String, Codable, Equatable {
    case inProgress = "in_progress"
    case completed
    case failed
}

/// 单个文件变更类型（add/delete/update）。
enum CodexPatchChangeKind: String, Codable, Equatable {
    case add
    case delete
    case update
}

/// file_change 中的单条变更。
struct CodexFileChange: Codable, Equatable {
    var path: String
    var kind: CodexPatchChangeKind
}

// MARK: - Items

/// 单个 thread item：`{id, type, ...}`（ThreadItem + flatten details，
/// 见 codex-rs/exec/src/exec_events.rs `ThreadItem`/`ThreadItemDetails`）。
/// 本循环会产出的类型有强类型 case；其余（collab_tool_call、web_search、
/// todo_list 等本轮延后能力）以 `.unknown` 原样保留，新旧 JSON 双向兼容。
enum CodexItem: Equatable {
    case agentMessage(id: String, text: String, phase: String?)
    case reasoning(id: String, text: String)
    case commandExecution(id: String, command: String, aggregatedOutput: String, exitCode: Int?, status: CodexCommandStatus)
    case fileChange(id: String, changes: [CodexFileChange], status: CodexPatchStatus)
    case mcpToolCall(id: String, CodexMCPToolCallItem)
    case error(id: String, message: String)
    case unknown(type: String, payload: [String: CodexJSONValue])

    var id: String {
        switch self {
        case .agentMessage(let id, _, _), .error(let id, _), .reasoning(let id, _):
            return id
        case .commandExecution(let id, _, _, _, _), .fileChange(let id, _, _):
            return id
        case .mcpToolCall(let id, _):
            return id
        case .unknown(_, let payload):
            if case .string(let id)? = payload["id"] { return id }
            return ""
        }
    }

    var type: String {
        switch self {
        case .agentMessage: return "agent_message"
        case .reasoning: return "reasoning"
        case .commandExecution: return "command_execution"
        case .fileChange: return "file_change"
        case .mcpToolCall: return "mcp_tool_call"
        case .error: return "error"
        case .unknown(let type, _): return type
        }
    }
}

/// MCP 工具调用项负载（不含 id/type 外层）；字段与 `McpToolCallItem` 一致：
/// arguments 为任意 JSON、result/error 为可选对象。
struct CodexMCPToolCallItem: Equatable {
    var server: String
    var tool: String
    var arguments: CodexJSONValue
    var result: CodexJSONValue?
    var error: CodexJSONValue?
    var status: CodexItemStatus

    init(
        server: String,
        tool: String,
        arguments: CodexJSONValue = .null,
        result: CodexJSONValue? = nil,
        error: CodexJSONValue? = nil,
        status: CodexItemStatus
    ) {
        self.server = server
        self.tool = tool
        self.arguments = arguments
        self.result = result
        self.error = error
        self.status = status
    }

    /// 便捷访问：arguments 为对象时返回其键值，否则空字典。
    var argumentObject: [String: CodexJSONValue] {
        arguments.objectValue ?? [:]
    }
}

extension CodexItem: Codable {
    init(from decoder: Decoder) throws {
        // 两遍解码：整对象保留，未识别类型/额外字段无损往返。
        let raw = try [String: CodexJSONValue](from: decoder)
        guard case .string(let type)? = raw["type"],
              case .string(let id)? = raw["id"] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "item 缺少字符串 type/id 字段"
                )
            )
        }
        switch type {
        case "agent_message":
            guard case .string(let text)? = raw["text"] else {
                throw Self.corrupted("agent_message 缺少 text", decoder.codingPath)
            }
            self = .agentMessage(
                id: id,
                text: text,
                phase: raw["phase"]?.stringValue
            )
        case "reasoning":
            guard case .string(let text)? = raw["text"] else {
                throw Self.corrupted("reasoning 缺少 text", decoder.codingPath)
            }
            self = .reasoning(id: id, text: text)
        case "command_execution":
            guard case .string(let command)? = raw["command"],
                  case .string(let output)? = raw["aggregated_output"],
                  case .string(let statusRaw)? = raw["status"],
                  let status = CodexCommandStatus(rawValue: statusRaw) else {
                throw Self.corrupted("command_execution 字段缺失或 status 非法", decoder.codingPath)
            }
            let exitCode: Int?
            switch raw["exit_code"] {
            case .none, .some(.null): exitCode = nil
            case .some(.number(let value)): exitCode = Int(value)
            default: throw Self.corrupted("exit_code 非法", decoder.codingPath)
            }
            self = .commandExecution(
                id: id, command: command, aggregatedOutput: output,
                exitCode: exitCode, status: status
            )
        case "file_change":
            guard case .array(let changesValue)? = raw["changes"],
                  case .string(let statusRaw)? = raw["status"],
                  let status = CodexPatchStatus(rawValue: statusRaw) else {
                throw Self.corrupted("file_change 字段缺失或 status 非法", decoder.codingPath)
            }
            let changes: [CodexFileChange] = try changesValue.map { value in
                guard case .object(let change) = value,
                      case .string(let path)? = change["path"],
                      case .string(let kindRaw)? = change["kind"],
                      let kind = CodexPatchChangeKind(rawValue: kindRaw) else {
                    throw Self.corrupted("file_change.changes 条目非法", decoder.codingPath)
                }
                return CodexFileChange(path: path, kind: kind)
            }
            self = .fileChange(id: id, changes: changes, status: status)
        case "mcp_tool_call":
            guard case .string(let server)? = raw["server"],
                  case .string(let tool)? = raw["tool"],
                  case .string(let statusRaw)? = raw["status"],
                  let status = CodexItemStatus(rawValue: statusRaw) else {
                throw Self.corrupted("mcp_tool_call 字段缺失或 status 非法", decoder.codingPath)
            }
            self = .mcpToolCall(
                id: id,
                CodexMCPToolCallItem(
                    server: server,
                    tool: tool,
                    arguments: raw["arguments"] ?? .null,
                    result: raw["result"] ?? .null,
                    error: raw["error"] ?? .null,
                    status: status
                )
            )
        case "error":
            guard case .string(let message)? = raw["message"] else {
                throw Self.corrupted("error item 缺少 message", decoder.codingPath)
            }
            self = .error(id: id, message: message)
        default:
            self = .unknown(type: type, payload: raw)
        }
    }

    func encode(to encoder: Encoder) throws {
        var raw: [String: CodexJSONValue]
        switch self {
        case .agentMessage(let id, let text, let phase):
            raw = ["type": .string("agent_message"), "id": .string(id), "text": .string(text)]
            if let phase { raw["phase"] = .string(phase) }
        case .reasoning(let id, let text):
            raw = ["type": .string("reasoning"), "id": .string(id), "text": .string(text)]
        case .commandExecution(let id, let command, let output, let exitCode, let status):
            raw = [
                "type": .string("command_execution"),
                "id": .string(id),
                "command": .string(command),
                "aggregated_output": .string(output),
                "exit_code": exitCode.map { .number(Double($0)) } ?? .null,
                "status": .string(status.rawValue)
            ]
        case .fileChange(let id, let changes, let status):
            raw = [
                "type": .string("file_change"),
                "id": .string(id),
                "changes": .array(changes.map { change in
                    .object(["path": .string(change.path), "kind": .string(change.kind.rawValue)])
                }),
                "status": .string(status.rawValue)
            ]
        case .mcpToolCall(let id, let call):
            raw = [
                "type": .string("mcp_tool_call"),
                "id": .string(id),
                "server": .string(call.server),
                "tool": .string(call.tool),
                "arguments": call.arguments,
                "result": call.result ?? .null,
                "error": call.error ?? .null,
                "status": .string(call.status.rawValue)
            ]
        case .error(let id, let message):
            raw = ["type": .string("error"), "id": .string(id), "message": .string(message)]
        case .unknown(_, let payload):
            raw = payload
        }
        try raw.encode(to: encoder)
    }

    private static func corrupted(_ message: String, _ codingPath: [CodingKey]) -> DecodingError {
        DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: codingPath, debugDescription: message)
        )
    }
}

// MARK: - Events

/// thread/turn/item 事件；JSONL `type` 判别，与 `codex-rs/exec/src/exec_events.rs`
/// 的 `ThreadEvent` 一一对应（含 item.updated），未知类型原样保留。
enum CodexEvent: Equatable {
    case threadStarted(threadID: String)
    case turnStarted
    case turnCompleted(usage: CodexUsage)
    case turnFailed(message: String)
    case error(message: String)
    case itemStarted(item: CodexItem)
    case itemUpdated(item: CodexItem)
    case itemCompleted(item: CodexItem)
    case unknown(type: String, payload: [String: CodexJSONValue])

    var type: String {
        switch self {
        case .threadStarted: return "thread.started"
        case .turnStarted: return "turn.started"
        case .turnCompleted: return "turn.completed"
        case .turnFailed: return "turn.failed"
        case .error: return "error"
        case .itemStarted: return "item.started"
        case .itemUpdated: return "item.updated"
        case .itemCompleted: return "item.completed"
        case .unknown(let type, _): return type
        }
    }
}

extension CodexEvent: Codable {
    init(from decoder: Decoder) throws {
        // 整对象两遍解码：未知事件/字段才能无损保留（固定 CodingKeys 会丢未声明键）。
        let raw = try [String: CodexJSONValue](from: decoder)
        guard case .string(let type)? = raw["type"] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "事件缺少字符串 type 字段"
                )
            )
        }
        switch type {
        case "thread.started":
            guard case .string(let threadID)? = raw["thread_id"] else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath,
                        debugDescription: "thread.started 缺少 thread_id"
                    )
                )
            }
            self = .threadStarted(threadID: threadID)
        case "turn.started":
            self = .turnStarted
        case "turn.completed":
            let usage: CodexUsage
            if let value = raw["usage"], value != .null {
                usage = try Self.decodeTyped(CodexUsage.self, from: value)
            } else {
                usage = CodexUsage()
            }
            self = .turnCompleted(usage: usage)
        case "turn.failed":
            let message: String
            if let value = raw["error"], value != .null {
                message = try Self.decodeTyped(CodexErrorPayload.self, from: value).message
            } else {
                message = ""
            }
            self = .turnFailed(message: message)
        case "error":
            self = .error(message: raw["message"]?.stringValue ?? "")
        case "item.started":
            self = .itemStarted(item: try Self.decodeItem(raw, decoder: decoder, event: type))
        case "item.updated":
            self = .itemUpdated(item: try Self.decodeItem(raw, decoder: decoder, event: type))
        case "item.completed":
            self = .itemCompleted(item: try Self.decodeItem(raw, decoder: decoder, event: type))
        default:
            self = .unknown(type: type, payload: raw)
        }
    }

    private static func decodeItem(
        _ raw: [String: CodexJSONValue],
        decoder: Decoder,
        event: String
    ) throws -> CodexItem {
        guard let value = raw["item"] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "\(event) 缺少 item"
                )
            )
        }
        return try decodeTyped(CodexItem.self, from: value)
    }

    private static func decodeTyped<T: Decodable>(_ type: T.Type, from value: CodexJSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func encode(to encoder: Encoder) throws {
        var raw: [String: CodexJSONValue]
        switch self {
        case .threadStarted(let threadID):
            raw = ["type": .string("thread.started"), "thread_id": .string(threadID)]
        case .turnStarted:
            raw = ["type": .string("turn.started")]
        case .turnCompleted(let usage):
            let usageData = try JSONEncoder().encode(usage)
            let usageValue = try JSONDecoder().decode(CodexJSONValue.self, from: usageData)
            raw = ["type": .string("turn.completed"), "usage": usageValue]
        case .turnFailed(let message):
            raw = [
                "type": .string("turn.failed"),
                "error": .object(["message": .string(message)])
            ]
        case .error(let message):
            raw = ["type": .string("error"), "message": .string(message)]
        case .itemStarted(let item), .itemUpdated(let item), .itemCompleted(let item):
            let itemData = try JSONEncoder().encode(item)
            let itemValue = try JSONDecoder().decode(CodexJSONValue.self, from: itemData)
            raw = ["type": .string(type), "item": itemValue]
        case .unknown(_, let payload):
            raw = payload
            raw["type"] = .string(type)
        }
        try raw.encode(to: encoder)
    }
}

/// `turn.failed.error` 载荷；兼容对象 `{"message": ...}` 与纯字符串两种形态。
struct CodexErrorPayload: Codable, Equatable {
    var message: String

    init(message: String) {
        self.message = message
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.singleValueContainer(),
           let string = try? container.decode(String.self) {
            message = string
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(message, forKey: .message)
    }

    enum CodingKeys: String, CodingKey {
        case message
    }
}
