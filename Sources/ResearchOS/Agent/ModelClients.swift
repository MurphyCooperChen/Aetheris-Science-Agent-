import Foundation

@MainActor
enum AgentClientFactory {
    static func make(
        profile: ModelProfile,
        apiKey: String,
        session: URLSession = ConnectionPolicy.credentialedAPISession,
        timeoutInterval: TimeInterval = 120
    ) -> any AgentModelClient {
        switch profile.provider {
        case .openAICompatible, .aetherisCloud:
            return OpenAICompatibleClient(
                profile: profile,
                apiKey: apiKey,
                session: session,
                timeoutInterval: timeoutInterval
            )
        case .anthropic:
            return AnthropicClient(
                profile: profile,
                apiKey: apiKey,
                session: session,
                timeoutInterval: timeoutInterval
            )
        }
    }
}

enum ModelErrorSanitizer {
    static func displayMessage(for error: Error, secrets: [String] = []) -> String {
        let description: String
        if let localized = error as? LocalizedError, let message = localized.errorDescription {
            description = message
        } else {
            description = error.localizedDescription
        }
        return SecurityRedactor.redact(description, knownSecrets: secrets)
    }

    static func sanitize(_ message: String, secrets: [String] = []) -> String {
        SecurityRedactor.redact(message, knownSecrets: secrets)
    }
}

enum ModelEndpointBuilder {
    static func chatCompletions(baseURL: String) throws -> URL {
        try endpoint(baseURL: baseURL, suffix: "/chat/completions")
    }

    /// OpenAI Responses API 端点（Codex 架构 Swift 移植的直连模型链路）。
    static func responses(baseURL: String) throws -> URL {
        try endpoint(baseURL: baseURL, suffix: "/responses")
    }

    static func messages(baseURL: String) throws -> URL {
        let validated = try ModelEndpointPolicy.validate(baseURL: baseURL)
        var trimmed = validated.absoluteString
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/messages") {
            return try url(trimmed)
        }
        if trimmed.hasSuffix("/v1") {
            return try url(trimmed + "/messages")
        }
        return try url(trimmed + "/v1/messages")
    }

    static func models(baseURL: String, provider: ModelProvider) throws -> URL {
        switch provider {
        case .aetherisCloud:
            // 推理请求走 /v1/relay/chat/completions；模型目录在 /v1/models。
            // 从当前中继 baseURL 去掉 /relay，而不是写死官方域名，
            // 这样 Debug/测试中继与官方配置使用同一套路径规则。
            let validated = try ModelEndpointPolicy.validate(baseURL: baseURL)
            var trimmed = validated.absoluteString
            while trimmed.hasSuffix("/") { trimmed.removeLast() }
            if trimmed.hasSuffix("/models") { return try url(trimmed) }
            if trimmed.hasSuffix("/relay") { trimmed.removeLast("/relay".count) }
            if trimmed.hasSuffix("/v1") { return try url(trimmed + "/models") }
            return try url(trimmed + "/v1/models")
        case .openAICompatible:
            return try endpoint(baseURL: baseURL, suffix: "/models")
        case .anthropic:
            let validated = try ModelEndpointPolicy.validate(baseURL: baseURL)
            var trimmed = validated.absoluteString
            while trimmed.hasSuffix("/") { trimmed.removeLast() }
            if trimmed.hasSuffix("/models") { return try url(trimmed) }
            if trimmed.hasSuffix("/v1") { return try url(trimmed + "/models") }
            return try url(trimmed + "/v1/models")
        }
    }

    private static func endpoint(baseURL: String, suffix: String) throws -> URL {
        let validated = try ModelEndpointPolicy.validate(baseURL: baseURL)
        var trimmed = validated.absoluteString
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix(suffix) { return try url(trimmed) }
        return try url(trimmed + suffix)
    }

    private static func url(_ value: String) throws -> URL {
        guard let url = URL(string: value) else {
            throw AgentModelError.invalidConfiguration("无法构造请求 URL：\(value)")
        }
        return url
    }
}

enum ModelEndpointPolicy {
    static func validate(baseURL: String) throws -> URL {
        do {
            return try ConnectionPolicy.validate(
                baseURL,
                target: .model,
                allowsQuery: false,
                allowsLoopbackHTTP: true
            )
        } catch let error as ConnectionPolicyError {
            throw AgentModelError.invalidConfiguration(error.localizedDescription)
        }
    }

    static func isLoopback(_ host: String) -> Bool {
        ConnectionPolicy.isLoopback(host)
    }
}

private enum NetworkHelpers {
    static func makeRequest(
        url: URL,
        apiKey: String,
        provider: ModelProvider,
        body: [String: Any],
        timeoutInterval: TimeInterval = 120
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try authorize(&request, url: url, apiKey: apiKey, provider: provider)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func makeGETRequest(
        url: URL,
        apiKey: String,
        provider: ModelProvider,
        timeoutInterval: TimeInterval = 30
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try authorize(&request, url: url, apiKey: apiKey, provider: provider)
        return request
    }

    private static func authorize(
        _ request: inout URLRequest,
        url: URL,
        apiKey: String,
        provider: ModelProvider
    ) throws {
        _ = try ModelEndpointPolicy.validate(baseURL: url.absoluteString)
        if provider == .aetherisCloud {
            do {
                let cloudURL = try ConnectionPolicy.validateCloudModelBaseURL(url.absoluteString)
                if try ConnectionPolicy.origin(from: cloudURL) != ConnectionPolicy.officialCloudOrigin,
                   !apiKey.isEmpty {
                    throw AgentModelError.invalidConfiguration("Debug 自定义云端测试 origin 不能接收官方账户凭证；请使用无官方会话的测试请求。")
                }
            } catch let error as AgentModelError {
                throw error
            } catch {
                throw AgentModelError.invalidConfiguration("Aetheris 云端会话只能发送到官方云端 origin。")
            }
        }
        if !apiKey.isEmpty {
            do {
                try ConnectionPolicy.validateCredentialHeaderValue(apiKey)
            } catch {
                throw AgentModelError.invalidConfiguration("API Key 包含控制字符或过长，已阻止发送。")
            }
        }
        switch provider {
        case .openAICompatible, .aetherisCloud:
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        case .anthropic:
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if url.host?.lowercased() == "api.xiaomimimo.com" {
                // MiMo's Anthropic endpoint documents `api-key` and Bearer,
                // rather than Anthropic's x-api-key header.
                request.setValue(apiKey, forHTTPHeaderField: "api-key")
                if !apiKey.isEmpty {
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                }
            } else {
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
        }
    }

    static func errorText(from data: Data) -> String {
        guard !data.isEmpty else { return "服务未返回错误详情" }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any],
               let message = error["message"] as? String {
                return String(message.prefix(1_000))
            }
            if let error = object["error"] as? String, !error.isEmpty {
                return String(error.prefix(1_000))
            }
            for key in ["message", "Message", "err_msg", "error_msg"] {
                if let message = object[key] as? String, !message.isEmpty {
                    return String(message.prefix(1_000))
                }
            }
        }
        let text = String(data: data, encoding: .utf8) ?? "无错误详情"
        return String(text.prefix(1_000))
    }

    static func values(in object: Any?) -> [String: Any]? {
        object as? [String: Any]
    }
}

@MainActor
enum ModelConnectionTester {
    /// Sends a real, non-streaming minimal completion. Saving a profile never
    /// calls this method, so save success cannot be mistaken for connectivity.
    static func testConnection(
        profile: ModelProfile,
        apiKey: String,
        session: URLSession = ConnectionPolicy.credentialedAPISession,
        timeoutInterval: TimeInterval = 30
    ) async throws {
        let modelID = profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelID.isEmpty else {
            throw AgentModelError.invalidConfiguration("请先填写模型 ID")
        }

        let url: URL
        let body: [String: Any]
        switch profile.provider {
        case .openAICompatible, .aetherisCloud:
            url = try ModelEndpointBuilder.chatCompletions(baseURL: profile.baseURL)
            var openAIBody: [String: Any] = [
                "model": modelID,
                "messages": [["role": "user", "content": "ping"]],
                "max_tokens": 64,
                "stream": false
            ]
            if profile.reasoningKind == .deepseek {
                if let effort = profile.reasoningEffort, let apiValue = effort.apiReasoningValue {
                    openAIBody["thinking"] = ["type": "enabled"]
                    openAIBody["reasoning_effort"] = apiValue
                } else {
                    openAIBody["thinking"] = ["type": "disabled"]
                }
            }
            body = openAIBody
        case .anthropic:
            url = try ModelEndpointBuilder.messages(baseURL: profile.baseURL)
            body = [
                "model": modelID,
                "max_tokens": 8,
                "messages": [["role": "user", "content": "ping"]],
                "stream": false
            ]
        }

        if apiKey.isEmpty, profile.provider != .aetherisCloud,
           let host = url.host, !ModelEndpointPolicy.isLoopback(host) {
            throw AgentModelError.missingAPIKey
        }

        let request = try NetworkHelpers.makeRequest(
            url: url,
            apiKey: apiKey,
            provider: profile.provider,
            body: body,
            timeoutInterval: timeoutInterval
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AgentModelError.invalidResponse("非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = ModelErrorSanitizer.sanitize(
                NetworkHelpers.errorText(from: data),
                secrets: [apiKey]
            )
            throw AgentModelError.http(http.statusCode, message)
        }
        try validateSuccess(data: data, provider: profile.provider)
    }

    /// Model discovery is best-effort. Providers without /models return an
    /// explicit HTTP error and the setting UI keeps manual model entry.
    static func fetchModelIDs(
        profile: ModelProfile,
        apiKey: String,
        session: URLSession = ConnectionPolicy.credentialedAPISession,
        timeoutInterval: TimeInterval = 30
    ) async throws -> [String] {
        let url = try ModelEndpointBuilder.models(baseURL: profile.baseURL, provider: profile.provider)
        if apiKey.isEmpty, profile.provider != .aetherisCloud,
           let host = url.host, !ModelEndpointPolicy.isLoopback(host) {
            throw AgentModelError.missingAPIKey
        }
        let request = try NetworkHelpers.makeGETRequest(
            url: url,
            apiKey: apiKey,
            provider: profile.provider,
            timeoutInterval: timeoutInterval
        )
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AgentModelError.invalidResponse("非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = ModelErrorSanitizer.sanitize(
                NetworkHelpers.errorText(from: data),
                secrets: [apiKey]
            )
            throw AgentModelError.http(http.statusCode, message)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentModelError.invalidResponse("模型列表不是有效 JSON")
        }
        let items = (object["data"] as? [Any]) ?? (object["models"] as? [Any]) ?? []
        let ids = items.compactMap { item -> String? in
            guard let item = item as? [String: Any] else { return nil }
            let id = (item["id"] as? String) ?? (item["model"] as? String)
            let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        guard !ids.isEmpty else {
            throw AgentModelError.invalidResponse("模型列表中没有可选择的模型 ID；请手动填写")
        }
        return Array(Set(ids)).sorted()
    }

    private static func validateSuccess(data: Data, provider: ModelProvider) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentModelError.invalidResponse("HTTP 成功，但响应不是有效 JSON；请检查协议与 Base URL")
        }
        if let error = object["error"] {
            let message: String
            if let detail = error as? [String: Any], let text = detail["message"] as? String {
                message = text
            } else if let text = error as? String {
                message = text
            } else {
                message = String(describing: error)
            }
            throw AgentModelError.invalidResponse("服务返回错误：\(ModelErrorSanitizer.sanitize(message))")
        }

        switch provider {
        case .openAICompatible, .aetherisCloud:
            guard let choices = object["choices"] as? [Any], !choices.isEmpty else {
                throw AgentModelError.invalidResponse("HTTP 成功，但响应缺少 choices；该端点可能不是 OpenAI Chat Completions")
            }
        case .anthropic:
            let isMessage = object["type"] as? String == "message"
            guard isMessage || object["content"] is [Any] else {
                throw AgentModelError.invalidResponse("HTTP 成功，但响应不是 Anthropic Messages；请检查协议与 Base URL")
            }
        }
    }
}

@MainActor
final class OpenAICompatibleClient: AgentModelClient {
    private let profile: ModelProfile
    private let apiKey: String
    private let session: URLSession
    private let cloudSession: CloudSessionCoordinator?

    private let timeoutInterval: TimeInterval

    init(profile: ModelProfile, apiKey: String, session: URLSession = ConnectionPolicy.credentialedAPISession, timeoutInterval: TimeInterval = 120, cloudSession: CloudSessionCoordinator? = nil) {
        self.profile = profile
        self.apiKey = apiKey
        self.session = session
        self.cloudSession = cloudSession ?? (profile.provider == .aetherisCloud ? .shared : nil)
        self.timeoutInterval = timeoutInterval
    }

    private func credential() async throws -> String {
        guard profile.provider == .aetherisCloud else { return apiKey }
        // 优先个人账户令牌；未登录/恢复中/无本地会话时回落匿名试用，
        // 不能让 validAccessToken() 的 unauthorized 中断云端请求。
        if let token = try? await cloudSession?.validAccessToken(), !token.isEmpty {
            return token
        }
        return apiKey
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        let url = try ModelEndpointBuilder.chatCompletions(baseURL: profile.baseURL)
        let body = try makeRequestBody(systemPrompt: systemPrompt, messages: messages, tools: tools)
        let token = try await credential()
        let request = try NetworkHelpers.makeRequest(
            url: url,
            apiKey: token,
            provider: profile.provider,
            body: body,
            timeoutInterval: timeoutInterval
        )
        return try await stream(request: request, apiKey: token, onText: onText)
    }

    func makeRequestBody(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition]
    ) throws -> [String: Any] {
        var payloadMessages: [[String: Any]] = [["role": "system", "content": systemPrompt]]
        for message in messages {
            var item: [String: Any] = ["role": message.role]
            if let content = message.content { item["content"] = content } else { item["content"] = NSNull() }
            if !message.toolCalls.isEmpty {
                item["tool_calls"] = message.toolCalls.map { call in
                    [
                        "id": call.id,
                        "type": "function",
                        "function": ["name": call.name, "arguments": call.argumentsJSON]
                    ]
                }
            }
            if let toolCallID = message.toolCallID { item["tool_call_id"] = toolCallID }
            if let name = message.name { item["name"] = name }
            if let reasoning = message.reasoningContent, !reasoning.isEmpty {
                item["reasoning_content"] = reasoning
            }
            payloadMessages.append(item)
        }

        let toolPayload = tools.map { tool -> [String: Any] in
            let parameters = (try? JSONSerialization.jsonObject(with: Data(tool.parametersJSON.utf8))) ?? [:]
            return [
                "type": "function",
                "function": [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": parameters
                ]
            ]
        }

        var body: [String: Any] = [
            "model": profile.modelID,
            "messages": payloadMessages,
            "tools": toolPayload,
            "tool_choice": "auto",
            "stream": true
        ]
        if profile.reasoningKind == .deepseek,
           let effort = profile.reasoningEffort, let apiValue = effort.apiReasoningValue {
            // 上游仅接受 high/max；界面的更多档位另用于上下文与工具步数预算。
            body["thinking"] = ["type": "enabled"]
            body["reasoning_effort"] = apiValue
        } else if profile.reasoningKind == .deepseek {
            body["thinking"] = ["type": "disabled"]
        }
        return body
    }

    func stream(
        request: URLRequest,
        apiKey: String,
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AgentModelError.invalidResponse("非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 20_000 { break }
            }
            let serverMessage = ModelErrorSanitizer.sanitize(
                NetworkHelpers.errorText(from: data),
                secrets: [apiKey]
            )
            ModelAuthErrorStore.record(statusCode: http.statusCode, profile: profile, message: serverMessage)
            throw AgentModelError.http(http.statusCode, serverMessage)
        }

        var text = ""
        var reasoning = ""
        var callBuilders: [Int: (id: String, name: String, arguments: String)] = [:]

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if value == "[DONE]" { break }
            guard let data = value.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = object["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any] else { continue }

            if let fragment = delta["content"] as? String, !fragment.isEmpty {
                text += fragment
                onText(fragment)
            }
            let reasoningFragment = (delta["reasoning_content"] as? String)
                ?? (delta["reasoning"] as? String)
                ?? (delta["reasoning_text"] as? String)
            if let reasoningFragment, !reasoningFragment.isEmpty {
                reasoning += reasoningFragment
            }
            if let calls = delta["tool_calls"] as? [[String: Any]] {
                for call in calls {
                    let index = call["index"] as? Int ?? 0
                    var builder = callBuilders[index] ?? ("", "", "")
                    if let id = call["id"] as? String { builder.id += id }
                    if let function = call["function"] as? [String: Any] {
                        if let name = function["name"] as? String { builder.name += name }
                        if let arguments = function["arguments"] as? String { builder.arguments += arguments }
                    }
                    callBuilders[index] = builder
                }
            }
        }

        let calls = callBuilders.sorted { $0.key < $1.key }.map { _, builder in
            ModelWireToolCall(id: builder.id, name: builder.name, argumentsJSON: builder.arguments)
        }
        return ModelTurn(text: text, toolCalls: calls, reasoning: reasoning.isEmpty ? nil : reasoning)
    }
}

@MainActor
final class AnthropicClient: AgentModelClient {
    private let profile: ModelProfile
    private let apiKey: String
    private let session: URLSession

    private let timeoutInterval: TimeInterval

    init(profile: ModelProfile, apiKey: String, session: URLSession = ConnectionPolicy.credentialedAPISession, timeoutInterval: TimeInterval = 120) {
        self.profile = profile
        self.apiKey = apiKey
        self.session = session
        self.timeoutInterval = timeoutInterval
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        let url = try ModelEndpointBuilder.messages(baseURL: profile.baseURL)
        let body = try makeRequestBody(systemPrompt: systemPrompt, messages: messages, tools: tools)
        let request = try NetworkHelpers.makeRequest(
            url: url,
            apiKey: apiKey,
            provider: .anthropic,
            body: body,
            timeoutInterval: timeoutInterval
        )
        return try await stream(request: request, apiKey: apiKey, onText: onText)
    }

    func makeRequestBody(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition]
    ) throws -> [String: Any] {
        var payload: [[String: Any]] = []
        for message in messages where message.role != "system" {
            if message.role == "tool" {
                let block: [String: Any] = [
                    "type": "tool_result",
                    "tool_use_id": message.toolCallID ?? "",
                    "content": message.content ?? "",
                    "is_error": false
                ]
                if var last = payload.last, last["role"] as? String == "user",
                   var content = last["content"] as? [[String: Any]] {
                    content.append(block)
                    last["content"] = content
                    payload[payload.count - 1] = last
                } else {
                    payload.append(["role": "user", "content": [block]])
                }
                continue
            }

            var blocks: [[String: Any]] = []
            if let content = message.content, !content.isEmpty {
                blocks.append(["type": "text", "text": content])
            }
            for call in message.toolCalls {
                let input = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
                blocks.append(["type": "tool_use", "id": call.id, "name": call.name, "input": input])
            }
            if blocks.isEmpty { blocks = [["type": "text", "text": ""]] }
            payload.append(["role": message.role == "assistant" ? "assistant" : "user", "content": blocks])
        }

        let toolPayload = tools.map { tool -> [String: Any] in
            let schema = (try? JSONSerialization.jsonObject(with: Data(tool.parametersJSON.utf8))) ?? [:]
            return ["name": tool.name, "description": tool.description, "input_schema": schema]
        }
        return [
            "model": profile.modelID,
            "max_tokens": 4096,
            "system": systemPrompt,
            "messages": payload,
            "tools": toolPayload,
            "stream": true
        ]
    }

    func stream(
        request: URLRequest,
        apiKey: String,
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AgentModelError.invalidResponse("非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 20_000 { break }
            }
            let serverMessage = ModelErrorSanitizer.sanitize(
                NetworkHelpers.errorText(from: data),
                secrets: [apiKey]
            )
            ModelAuthErrorStore.record(statusCode: http.statusCode, profile: profile, message: serverMessage)
            throw AgentModelError.http(http.statusCode, serverMessage)
        }

        var text = ""
        var reasoning = ""
        var calls: [Int: (id: String, name: String, json: String)] = [:]
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let value = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = value.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["type"] as? String else { continue }

            if type == "content_block_start",
               let index = object["index"] as? Int,
               let block = object["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use" {
                let id = block["id"] as? String ?? ""
                let name = block["name"] as? String ?? ""
                calls[index] = (id, name, "")
            } else if type == "content_block_delta",
                      let index = object["index"] as? Int,
                      let delta = object["delta"] as? [String: Any] {
                if delta["type"] as? String == "text_delta",
                   let fragment = delta["text"] as? String, !fragment.isEmpty {
                    text += fragment
                    onText(fragment)
                } else if delta["type"] as? String == "thinking_delta",
                          let fragment = delta["thinking"] as? String, !fragment.isEmpty {
                    reasoning += fragment
                } else if delta["type"] as? String == "input_json_delta",
                          let partial = delta["partial_json"] as? String {
                    var builder = calls[index] ?? ("", "", "")
                    builder.json += partial
                    calls[index] = builder
                }
            }
        }

        let wireCalls = calls.sorted { $0.key < $1.key }.map { _, call in
            ModelWireToolCall(id: call.id, name: call.name, argumentsJSON: call.json.isEmpty ? "{}" : call.json)
        }
        return ModelTurn(text: text, toolCalls: wireCalls, reasoning: reasoning.isEmpty ? nil : reasoning)
    }
}

/// Remembers the most recent authentication failure (HTTP 401/403) from a real
/// conversation request so the model settings window can surface an invalid
/// API key without the user digging through chat logs.
enum ModelAuthErrorStore {
    struct Entry: Codable, Equatable {
        var profileID: UUID
        var profileName: String
        var statusCode: Int
        var message: String
        var date: Date
    }

    private static let key = "LabCrewLastModelAuthError"

    static func record(statusCode: Int, profile: ModelProfile, message: String) {
        guard statusCode == 401 || statusCode == 403 else { return }
        let entry = Entry(
            profileID: profile.id,
            profileName: profile.name,
            statusCode: statusCode,
            message: String(message.prefix(300)),
            date: Date()
        )
        if let data = try? JSONEncoder().encode(entry) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func read() -> Entry? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
