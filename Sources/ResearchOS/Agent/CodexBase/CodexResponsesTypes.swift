import Foundation

// MARK: - Responses API 请求类型
// 形态锚定 evidence/s3-synthetic-read3.json 的真实请求体（keys: model, stream,
// input, tools, tool_choice, parallel_tool_calls, reasoning, store, include,
// prompt_cache_key, client_metadata）；源码对照 codex-rs/core/src/client.rs。

/// Responses `input` 内容片段。
struct CodexInputContent: Codable, Equatable {
    var type: String
    var text: String?
    var imageURL: String?

    enum CodingKeys: String, CodingKey {
        case type, text
        case imageURL = "image_url"
    }

    init(type: String, text: String? = nil, imageURL: String? = nil) {
        self.type = type
        self.text = text
        self.imageURL = imageURL
    }
}

/// Responses `input` 消息项（developer/user/assistant/system）。
struct CodexInputMessage: Codable, Equatable {
    var type: String = "message"
    var id: String?
    var role: String
    var content: [CodexInputContent]

    init(type: String = "message", id: String? = nil, role: String, content: [CodexInputContent]) {
        self.type = type
        self.id = id
        self.role = role
        self.content = content
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "message"
        id = try container.decodeIfPresent(String.self, forKey: .id)
        role = try container.decode(String.self, forKey: .role)
        content = try container.decodeIfPresent([CodexInputContent].self, forKey: .content) ?? []
    }
}

/// Responses `function_call` 输入回填项（模型发起的工具调用）。
struct CodexFunctionCallInput: Codable, Equatable {
    var type: String = "function_call"
    var status: String?
    var id: String
    var name: String
    var namespace: String?
    var arguments: String
    var callID: String

    enum CodingKeys: String, CodingKey {
        case type, status, id, name, namespace, arguments
        case callID = "call_id"
    }

    init(
        type: String = "function_call",
        status: String? = nil,
        id: String,
        name: String,
        namespace: String? = nil,
        arguments: String,
        callID: String
    ) {
        self.type = type
        self.status = status
        self.id = id
        self.name = name
        self.namespace = namespace
        self.arguments = arguments
        self.callID = callID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "function_call"
        status = try container.decodeIfPresent(String.self, forKey: .status)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        namespace = try container.decodeIfPresent(String.self, forKey: .namespace)
        arguments = try container.decode(String.self, forKey: .arguments)
        callID = try container.decode(String.self, forKey: .callID)
    }
}

/// Responses `function_call_output` 工具结果回填项。
struct CodexFunctionCallOutput: Codable, Equatable {
    var type: String = "function_call_output"
    var id: String
    var callID: String
    var output: [CodexInputContent]

    enum CodingKeys: String, CodingKey {
        case type, id, output
        case callID = "call_id"
    }

    init(type: String = "function_call_output", id: String, callID: String, output: [CodexInputContent]) {
        self.type = type
        self.id = id
        self.callID = callID
        self.output = output
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "function_call_output"
        id = try container.decode(String.self, forKey: .id)
        callID = try container.decode(String.self, forKey: .callID)
        output = try container.decodeIfPresent([CodexInputContent].self, forKey: .output) ?? []
    }
}

/// Responses `input` 联合体；未识别类型原样保留。
enum CodexResponseInputItem: Equatable {
    case message(CodexInputMessage)
    case functionCall(CodexFunctionCallInput)
    case functionCallOutput(CodexFunctionCallOutput)
    case unknown(type: String, payload: [String: CodexJSONValue])

    var type: String {
        switch self {
        case .message: return "message"
        case .functionCall: return "function_call"
        case .functionCallOutput: return "function_call_output"
        case .unknown(let type, _): return type
        }
    }
}

extension CodexResponseInputItem: Codable {
    init(from decoder: Decoder) throws {
        let raw = try [String: CodexJSONValue](from: decoder)
        guard case .string(let type)? = raw["type"] else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "input item 缺少字符串 type"
                )
            )
        }
        let data = try JSONEncoder().encode(raw)
        switch type {
        case "message":
            self = .message(try JSONDecoder().decode(CodexInputMessage.self, from: data))
        case "function_call":
            self = .functionCall(try JSONDecoder().decode(CodexFunctionCallInput.self, from: data))
        case "function_call_output":
            self = .functionCallOutput(try JSONDecoder().decode(CodexFunctionCallOutput.self, from: data))
        default:
            self = .unknown(type: type, payload: raw)
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .message(let value):
            try value.encode(to: encoder)
        case .functionCall(let value):
            try value.encode(to: encoder)
        case .functionCallOutput(let value):
            try value.encode(to: encoder)
        case .unknown(_, let payload):
            try payload.encode(to: encoder)
        }
    }
}

/// Responses `tools[]` 中的 function 工具定义。
struct CodexToolDefinition: Codable, Equatable {
    var type: String = "function"
    var name: String
    var description: String?
    var strict: Bool?
    var parameters: CodexJSONValue?

    init(
        type: String = "function",
        name: String,
        description: String? = nil,
        strict: Bool? = nil,
        parameters: CodexJSONValue? = nil
    ) {
        self.type = type
        self.name = name
        self.description = description
        self.strict = strict
        self.parameters = parameters
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "function"
        name = try container.decode(String.self, forKey: .name)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        strict = try container.decodeIfPresent(Bool.self, forKey: .strict)
        parameters = try container.decodeIfPresent(CodexJSONValue.self, forKey: .parameters)
    }
}

/// Codex 发往 `/v1/responses` 的请求体（直连 OpenAI / 合成 server 共用）。
struct CodexResponsesRequest: Codable, Equatable {
    var model: String
    var stream: Bool
    var input: [CodexResponseInputItem]
    var tools: [CodexToolDefinition]
    var toolChoice: CodexJSONValue?
    var parallelToolCalls: Bool?
    var reasoning: CodexJSONValue?
    var store: Bool?
    var include: CodexJSONValue?
    var promptCacheKey: CodexJSONValue?
    var clientMetadata: CodexJSONValue?

    enum CodingKeys: String, CodingKey {
        case model, stream, input, tools, reasoning, store, include
        case toolChoice = "tool_choice"
        case parallelToolCalls = "parallel_tool_calls"
        case promptCacheKey = "prompt_cache_key"
        case clientMetadata = "client_metadata"
    }

    init(
        model: String,
        stream: Bool,
        input: [CodexResponseInputItem],
        tools: [CodexToolDefinition],
        toolChoice: CodexJSONValue? = nil,
        parallelToolCalls: Bool? = nil,
        reasoning: CodexJSONValue? = nil,
        store: Bool? = nil,
        include: CodexJSONValue? = nil,
        promptCacheKey: CodexJSONValue? = nil,
        clientMetadata: CodexJSONValue? = nil
    ) {
        self.model = model
        self.stream = stream
        self.input = input
        self.tools = tools
        self.toolChoice = toolChoice
        self.parallelToolCalls = parallelToolCalls
        self.reasoning = reasoning
        self.store = store
        self.include = include
        self.promptCacheKey = promptCacheKey
        self.clientMetadata = clientMetadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode(String.self, forKey: .model)
        stream = try container.decodeIfPresent(Bool.self, forKey: .stream) ?? false
        input = try container.decodeIfPresent([CodexResponseInputItem].self, forKey: .input) ?? []
        tools = try container.decodeIfPresent([CodexToolDefinition].self, forKey: .tools) ?? []
        toolChoice = try container.decodeIfPresent(CodexJSONValue.self, forKey: .toolChoice)
        parallelToolCalls = try container.decodeIfPresent(Bool.self, forKey: .parallelToolCalls)
        reasoning = try container.decodeIfPresent(CodexJSONValue.self, forKey: .reasoning)
        store = try container.decodeIfPresent(Bool.self, forKey: .store)
        include = try container.decodeIfPresent(CodexJSONValue.self, forKey: .include)
        promptCacheKey = try container.decodeIfPresent(CodexJSONValue.self, forKey: .promptCacheKey)
        clientMetadata = try container.decodeIfPresent(CodexJSONValue.self, forKey: .clientMetadata)
    }
}
