import Foundation

// MARK: - Usage

/// `/v1/responses` 的 `response.usage`；嵌套 details 展平为便捷字段。
struct CodexResponsesUsage: Codable, Equatable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    var cachedTokens: Int = 0
    var reasoningTokens: Int = 0

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case totalTokens = "total_tokens"
        case inputTokensDetails = "input_tokens_details"
        case outputTokensDetails = "output_tokens_details"
    }

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        totalTokens: Int = 0,
        cachedTokens: Int = 0,
        reasoningTokens: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
        self.cachedTokens = cachedTokens
        self.reasoningTokens = reasoningTokens
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens) ?? 0
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens) ?? 0
        totalTokens = try container.decodeIfPresent(Int.self, forKey: .totalTokens) ?? 0
        let inputDetails = try container.decodeIfPresent([String: Int].self, forKey: .inputTokensDetails)
        cachedTokens = inputDetails?["cached_tokens"] ?? 0
        let outputDetails = try container.decodeIfPresent([String: Int].self, forKey: .outputTokensDetails)
        reasoningTokens = outputDetails?["reasoning_tokens"] ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(inputTokens, forKey: .inputTokens)
        try container.encode(outputTokens, forKey: .outputTokens)
        try container.encode(totalTokens, forKey: .totalTokens)
        try container.encode(["cached_tokens": cachedTokens], forKey: .inputTokensDetails)
        try container.encode(["reasoning_tokens": reasoningTokens], forKey: .outputTokensDetails)
    }
}

// MARK: - 流事件

/// 客户端流事件面；wire 事件名对照 `codex-rs/codex-api/src/sse/responses.rs`
/// 的 `process_responses_event`（response.created / output_text.delta /
/// reasoning_* / output_item.* / completed / incomplete / failed / error）。
enum CodexModelStreamEvent: Equatable {
    case created(responseID: String?)
    case outputTextDelta(String)
    case reasoningDelta(String)
    case toolCallInputDelta(itemID: String, delta: String)
    case outputItemAdded(item: CodexResponseInputItem)
    case outputItemDone(item: CodexResponseInputItem)
    case completed(responseID: String, usage: CodexResponsesUsage?)
}

/// 一次成功流的结果汇总（Task 3 主循环的输入）。
struct CodexResponsesStreamResult: Equatable {
    var responseID: String?
    var usage: CodexResponsesUsage?
    var outputItems: [CodexResponseInputItem]
}

// MARK: - 错误

enum CodexResponsesError: LocalizedError, Equatable {
    /// HTTP 非 2xx；message 已做密钥脱敏。
    case http(status: Int, message: String)
    /// `response.failed` / 顶层 `error` 事件；message 已脱敏。
    case api(code: String?, message: String)
    /// `response.incomplete` 且 reason 非 interrupted。
    case incomplete(reason: String)
    /// 流在 completed 前结束。
    case streamEndedWithoutCompletion

    var errorDescription: String? {
        switch self {
        case .http(let status, let message):
            return "模型请求失败（HTTP \(status)）：\(message)"
        case .api(let code, let message):
            let prefix = code.map { "模型请求失败（\($0)）：" } ?? "模型请求失败："
            return prefix + message
        case .incomplete(let reason):
            return "模型响应不完整（\(reason)）。"
        case .streamEndedWithoutCompletion:
            return "模型流在 response.completed 前结束。"
        }
    }
}

// MARK: - Client

/// OpenAI Responses 直连客户端（Codex 架构移植的模型链路第一步）。
/// 生产中继适配为后续能力；本客户端只讲 `/v1/responses`。
@MainActor
final class CodexResponsesClient {
    private let baseURL: URL
    private let apiKey: String
    private let session: URLSession
    private let timeoutInterval: TimeInterval
    private let maxRetryCount: Int
    private let delay: @MainActor (Int) async throws -> Void

    init(
        baseURL: URL,
        apiKey: String,
        session: URLSession = ConnectionPolicy.credentialedAPISession,
        timeoutInterval: TimeInterval = 120,
        maxRetryCount: Int = 2,
        delay: @escaping @MainActor (Int) async throws -> Void = { attempt in
            let nanoseconds = UInt64(min(pow(2.0, Double(attempt - 1)), 8.0) * 200_000_000)
            try await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
        self.timeoutInterval = timeoutInterval
        self.maxRetryCount = maxRetryCount
        self.delay = delay
    }

    /// 发起一次流式 Responses 请求，按序回调事件；成功返回汇总结果。
    /// - 仅在尚未发出任何流事件、且状态可重试（429/5xx）时重试。
    /// - API Key 只进入请求头，错误消息经 `ModelErrorSanitizer` 脱敏。
    func stream(
        _ request: CodexResponsesRequest,
        onEvent: @escaping @MainActor (CodexModelStreamEvent) -> Void
    ) async throws -> CodexResponsesStreamResult {
        let url = try ModelEndpointBuilder.responses(baseURL: baseURL.absoluteString)
        let body = try JSONEncoder().encode(request)
        try ConnectionPolicy.validateCredentialHeaderValue(apiKey)

        var attempt = 0
        var emittedAnyEvent = false
        while true {
            attempt += 1
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.timeoutInterval = timeoutInterval
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !apiKey.isEmpty {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            urlRequest.httpBody = body
            do {
                return try await perform(urlRequest) { event in
                    emittedAnyEvent = true
                    onEvent(event)
                }
            } catch let error as CodexResponsesError {
                guard case .http(let status, _) = error,
                      Self.isRetryable(status),
                      attempt <= maxRetryCount,
                      !emittedAnyEvent else {
                    throw error
                }
                try await delay(attempt)
            }
        }
    }

    private static func isRetryable(_ status: Int) -> Bool {
        status == 429 || [500, 502, 503, 504].contains(status)
    }

    private func perform(
        _ urlRequest: URLRequest,
        onEvent: @escaping @MainActor (CodexModelStreamEvent) -> Void
    ) async throws -> CodexResponsesStreamResult {
        let (bytes, response) = try await session.bytes(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw CodexResponsesError.http(status: -1, message: "非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 20_000 { break }
            }
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw CodexResponsesError.http(
                status: http.statusCode,
                message: ModelErrorSanitizer.sanitize(Self.serverMessage(from: raw), secrets: [apiKey])
            )
        }

        var responseID: String?
        var usage: CodexResponsesUsage?
        var outputItems: [CodexResponseInputItem] = []

        for try await line in bytes.lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["type"] as? String else { continue }

            switch type {
            case "response.created":
                let id = (object["response"] as? [String: Any])?["id"] as? String
                responseID = id
                onEvent(.created(responseID: id))

            case "response.output_text.delta":
                if let delta = object["delta"] as? String, !delta.isEmpty {
                    onEvent(.outputTextDelta(delta))
                }

            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let delta = object["delta"] as? String, !delta.isEmpty {
                    onEvent(.reasoningDelta(delta))
                }

            case "response.custom_tool_call_input.delta":
                let itemID = (object["item_id"] as? String) ?? (object["call_id"] as? String) ?? ""
                if let delta = object["delta"] as? String {
                    onEvent(.toolCallInputDelta(itemID: itemID, delta: delta))
                }

            case "response.output_item.added":
                if let item = Self.decodeItem(object["item"]) {
                    onEvent(.outputItemAdded(item: item))
                }

            case "response.output_item.done":
                if let item = Self.decodeItem(object["item"]) {
                    outputItems.append(item)
                    onEvent(.outputItemDone(item: item))
                }

            case "response.completed":
                let resp = object["response"] as? [String: Any]
                responseID = (resp?["id"] as? String) ?? responseID
                usage = Self.decodeUsage(resp?["usage"])
                onEvent(.completed(responseID: responseID ?? "", usage: usage))
                return CodexResponsesStreamResult(responseID: responseID, usage: usage, outputItems: outputItems)

            case "response.incomplete":
                let resp = object["response"] as? [String: Any]
                let reason = ((resp?["incomplete_details"] as? [String: Any])?["reason"] as? String) ?? "unknown"
                // 与 Codex 一致：interrupted 视为正常收尾，其余按不完整错误处理。
                guard reason == "interrupted" else {
                    throw CodexResponsesError.incomplete(reason: reason)
                }
                responseID = (resp?["id"] as? String) ?? responseID
                usage = Self.decodeUsage(resp?["usage"])
                onEvent(.completed(responseID: responseID ?? "", usage: usage))
                return CodexResponsesStreamResult(responseID: responseID, usage: usage, outputItems: outputItems)

            case "response.failed":
                let resp = object["response"] as? [String: Any]
                let error = resp?["error"] as? [String: Any]
                let code = error?["code"] as? String
                let message = (error?["message"] as? String) ?? "未知错误"
                throw CodexResponsesError.api(
                    code: code,
                    message: ModelErrorSanitizer.sanitize(message, secrets: [apiKey])
                )

            case "error":
                let message = (object["message"] as? String) ?? "模型流错误"
                throw CodexResponsesError.api(
                    code: nil,
                    message: ModelErrorSanitizer.sanitize(message, secrets: [apiKey])
                )

            default:
                // 未知 wire 事件忽略：Codex 同样只消费已知 kind。
                continue
            }
        }
        throw CodexResponsesError.streamEndedWithoutCompletion
    }

    private static func decodeItem(_ value: Any?) -> CodexResponseInputItem? {
        guard let dictionary = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dictionary) else { return nil }
        return try? JSONDecoder().decode(CodexResponseInputItem.self, from: data)
    }

    private static func decodeUsage(_ value: Any?) -> CodexResponsesUsage? {
        guard let dictionary = value as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dictionary) else { return nil }
        return try? JSONDecoder().decode(CodexResponsesUsage.self, from: data)
    }

    /// 从错误响应体提取可读消息（兼容 {"error":{"message":...}} 与 {"message":...}）。
    private static func serverMessage(from raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return raw.isEmpty ? "无错误详情" : raw
        }
        if let error = object["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        if let message = object["message"] as? String {
            return message
        }
        return raw.isEmpty ? "无错误详情" : raw
    }
}
