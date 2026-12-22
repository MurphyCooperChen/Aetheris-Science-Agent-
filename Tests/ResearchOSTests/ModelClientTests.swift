import XCTest
@testable import ResearchOS

@MainActor
final class ModelClientTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        StubURLProtocol.requests = []
        StubURLProtocol.requestBodies = []
        StubURLProtocol.statusCode = 200
        StubURLProtocol.responseBody = Data()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        session.finishTasksAndInvalidate()
        session = nil
        StubURLProtocol.requests = []
        super.tearDown()
    }

    func testPresetEndpointsProtocolsAndEditableModelIDs() throws {
        let expected: [(ModelServicePreset, ModelProvider, String)] = [
            (.mimoOpenAI, .openAICompatible, "https://api.xiaomimimo.com/v1"),
            (.mimoAnthropic, .anthropic, "https://api.xiaomimimo.com/anthropic"),
            (.deepSeekOpenAI, .openAICompatible, "https://api.deepseek.com"),
            (.deepSeekAnthropic, .anthropic, "https://api.deepseek.com/anthropic"),
            (.qwenOpenAI, .openAICompatible, "https://dashscope.aliyuncs.com/compatible-mode/v1"),
            (.qwenAnthropic, .anthropic, "https://dashscope.aliyuncs.com/apps/anthropic"),
            (.volcengineArk, .openAICompatible, "https://ark.cn-beijing.volces.com/api/v3")
        ]

        for (preset, provider, baseURL) in expected {
            XCTAssertEqual(preset.provider, provider, preset.displayName)
            XCTAssertEqual(preset.defaultBaseURL, baseURL, preset.displayName)
            XCTAssertEqual(preset.defaultModelID, "", preset.displayName)
            XCTAssertNoThrow(try ModelEndpointPolicy.validate(baseURL: baseURL))

            var profile = ModelProfile(name: "Editable", provider: .openAICompatible, baseURL: "https://old.example/v1", modelID: "user-model")
            preset.apply(to: &profile)
            XCTAssertEqual(profile.provider, provider)
            XCTAssertEqual(profile.baseURL, baseURL)
            XCTAssertEqual(profile.modelID, "user-model", "切换预设不得覆盖手填/拉取的模型 ID")
        }

        XCTAssertNil(ModelServicePreset.customOpenAI.defaultBaseURL)
        XCTAssertNil(ModelServicePreset.customAnthropic.defaultBaseURL)
        XCTAssertEqual(ModelServicePreset.custom(for: .openAICompatible), .customOpenAI)
        XCTAssertEqual(ModelServicePreset.custom(for: .anthropic), .customAnthropic)
    }

    func testCloudRelayAllowsAnonymousConnectionAndModelDiscovery() async throws {
        let profile = ModelProfile(
            name: "MiMo",
            provider: .aetherisCloud,
            baseURL: ModelProvider.aetherisCloud.defaultBaseURL,
            modelID: "mimo-v2.6-flash"
        )
        StubURLProtocol.responseBody = Data("""
        {"choices":[{"message":{"role":"assistant","content":"ok"}}]}
        """.utf8)

        try await ModelConnectionTester.testConnection(
            profile: profile, apiKey: "", session: session
        )
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertNil(StubURLProtocol.requests[0].value(forHTTPHeaderField: "Authorization"))

        StubURLProtocol.responseBody = Data("""
        {"data":[{"id":"mimo-v2.6-flash"},{"id":"deepseek-flash"}]}
        """.utf8)
        let ids = try await ModelConnectionTester.fetchModelIDs(
            profile: profile, apiKey: "", session: session
        )
        XCTAssertEqual(ids, ["deepseek-flash", "mimo-v2.6-flash"])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
        XCTAssertEqual(
            StubURLProtocol.requests[1].url?.absoluteString,
            "https://aetheris-api.pages.dev/v1/models"
        )
    }

    func testNonCloudRemoteProviderStillRequiresKey() async {
        let profile = ModelProfile(
            name: "DeepSeek Direct",
            provider: .openAICompatible,
            baseURL: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        do {
            try await ModelConnectionTester.testConnection(
                profile: profile, apiKey: "", session: session
            )
            XCTFail("直连远程服务商空 Key 应继续被拦截")
        } catch let error as AgentModelError {
            guard case .missingAPIKey = error else {
                return XCTFail("应为 missingAPIKey，实际 \(error)")
            }
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }

    func testDeepSeekThinkingAndToolReasoningPayload() throws {
        var profile = ModelProfile(
            name: "DeepSeek V4 Pro", provider: .aetherisCloud,
            baseURL: ModelProvider.aetherisCloud.defaultBaseURL,
            modelID: "deepseek-v4-pro"
        )
        profile.reasoningKind = .deepseek
        profile.reasoningEffort = .max
        let client = OpenAICompatibleClient(profile: profile, apiKey: "")
        let toolCall = ModelWireToolCall(id: "call-1", name: "search_literature", argumentsJSON: "{}")
        let messages = [
            ModelWireMessage(role: "user", content: "查找文献"),
            ModelWireMessage(
                role: "assistant", content: nil, toolCalls: [toolCall],
                reasoningContent: "需要检索 DOI"
            ),
            ModelWireMessage(role: "tool", content: "[]", toolCallID: "call-1", name: "search_literature"),
        ]
        let body = try client.makeRequestBody(systemPrompt: "system", messages: messages, tools: [])
        XCTAssertEqual(body["reasoning_effort"] as? String, "max")
        XCTAssertEqual(body["thinking"] as? [String: String], ["type": "enabled"])
        let encoded = try JSONSerialization.data(withJSONObject: body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let wireMessages = try XCTUnwrap(object["messages"] as? [[String: Any]])
        XCTAssertEqual(wireMessages[2]["reasoning_content"] as? String, "需要检索 DOI")

        profile.reasoningEffort = .off
        let offClient = OpenAICompatibleClient(profile: profile, apiKey: "")
        let offBody = try offClient.makeRequestBody(systemPrompt: "", messages: [], tools: [])
        XCTAssertEqual(offBody["thinking"] as? [String: String], ["type": "disabled"])
        XCTAssertNil(offBody["reasoning_effort"])

        profile.reasoningKind = .none
        let mimoClient = OpenAICompatibleClient(profile: profile, apiKey: "")
        let mimoBody = try mimoClient.makeRequestBody(systemPrompt: "", messages: [], tools: [])
        XCTAssertNil(mimoBody["thinking"])
        XCTAssertNil(mimoBody["reasoning_effort"])
    }

    func testAnthropicPathConstructionMatchesVendorBaseURLs() throws {
        let cases: [(String, String)] = [
            ("https://api.xiaomimimo.com/anthropic", "https://api.xiaomimimo.com/anthropic/v1/messages"),
            ("https://api.deepseek.com/anthropic/", "https://api.deepseek.com/anthropic/v1/messages"),
            ("https://dashscope.aliyuncs.com/apps/anthropic", "https://dashscope.aliyuncs.com/apps/anthropic/v1/messages"),
            ("https://api.anthropic.com/v1", "https://api.anthropic.com/v1/messages"),
            ("http://127.0.0.1:9/v1/messages", "http://127.0.0.1:9/v1/messages")
        ]
        for (baseURL, expected) in cases {
            XCTAssertEqual(try ModelEndpointBuilder.messages(baseURL: baseURL).absoluteString, expected)
        }
        XCTAssertEqual(
            try ModelEndpointBuilder.chatCompletions(baseURL: "https://api.deepseek.com").absoluteString,
            "https://api.deepseek.com/chat/completions"
        )
        XCTAssertEqual(
            try ModelEndpointBuilder.chatCompletions(baseURL: "https://ark.cn-beijing.volces.com/api/v3").absoluteString,
            "https://ark.cn-beijing.volces.com/api/v3/chat/completions"
        )
    }

    func testErrorSanitizerRemovesSecretsAndAuthFields() {
        let secret = "sk-live-super-secret-value"
        let raw = """
        401 invalid \(secret); Authorization: Bearer \(secret);
        x-api-key: \(secret); https://example.test?api_key=\(secret)&page=1
        """
        let sanitized = ModelErrorSanitizer.sanitize(raw, secrets: [secret])
        XCTAssertFalse(sanitized.contains(secret))
        XCTAssertFalse(sanitized.contains("Bearer sk-"))
        XCTAssertTrue(sanitized.contains("HTTP") == false)
        XCTAssertTrue(sanitized.contains("page=1"))
        XCTAssertTrue(sanitized.contains("[REDACTED]"))
    }

    func testSuccessfulOpenAIConnectionSendsMinimalRequestAndValidatesResponse() async throws {
        StubURLProtocol.responseBody = Data(#"{"id":"chatcmpl-test","choices":[{"index":0,"message":{"role":"assistant","content":"pong"}}]}"#.utf8)
        let profile = ModelProfile(
            name: "MiMo",
            provider: .openAICompatible,
            baseURL: "http://127.0.0.1:9/v1",
            modelID: "user-entered-model"
        )

        try await ModelConnectionTester.testConnection(profile: profile, apiKey: "connection-secret", session: session)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:9/v1/chat/completions")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer connection-secret")
        let body = try XCTUnwrap(firstRequestBody())
        XCTAssertEqual(body["model"] as? String, "user-entered-model")
        XCTAssertEqual(body["max_tokens"] as? Int, 64)
        XCTAssertEqual(body["stream"] as? Bool, false)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["content"] as? String, "ping")
    }

    func testSuccessfulAnthropicConnectionUsesMessagesResponseAndAPIKeyHeader() async throws {
        StubURLProtocol.responseBody = Data(#"{"id":"msg-test","type":"message","content":[{"type":"text","text":"pong"}]}"#.utf8)
        let profile = ModelProfile(
            name: "Anthropic",
            provider: .anthropic,
            baseURL: "https://api.anthropic.com/v1",
            modelID: "user-entered-model"
        )
        try await ModelConnectionTester.testConnection(profile: profile, apiKey: "anthropic-secret", session: session)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "anthropic-secret")
        let body = try XCTUnwrap(firstRequestBody())
        XCTAssertEqual(body["model"] as? String, "user-entered-model")
        XCTAssertEqual(body["max_tokens"] as? Int, 8)
        XCTAssertEqual(body["stream"] as? Bool, false)
    }

    func testMiMoUsesDocumentedAPIKeyHeaders() async throws {
        // URLProtocol intercepts HTTPS before any network access, so the real
        // preset host is safe to use in this mocked request.
        StubURLProtocol.responseBody = Data(#"{"type":"message","content":[]}"#.utf8)
        let profile = ModelProfile(
            name: "MiMo",
            provider: .anthropic,
            baseURL: "https://api.xiaomimimo.com/anthropic",
            modelID: "user-model"
        )
        try await ModelConnectionTester.testConnection(profile: profile, apiKey: "mimo-secret", session: session)
        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.xiaomimimo.com/anthropic/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "api-key"), "mimo-secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mimo-secret")
        XCTAssertNil(request.value(forHTTPHeaderField: "x-api-key"))
    }

    func testConnectionHTTP401And429ExposeStatusAndSanitizedServerMessage() async throws {
        let secret = "sk-super-secret-value"
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "stub")

        for status in [401, 429, 500] {
            StubURLProtocol.requests = []
            StubURLProtocol.statusCode = status
            StubURLProtocol.responseBody = Data(#"{"error":{"message":"bad key sk-super-secret-value"}}"#.utf8)
            do {
                try await ModelConnectionTester.testConnection(profile: profile, apiKey: secret, session: session)
                XCTFail("Expected HTTP \(status) to fail")
            } catch let error as AgentModelError {
                guard case .http(let actualStatus, let message) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertEqual(actualStatus, status)
                XCTAssertTrue(message.contains("bad key"))
                XCTAssertFalse(message.contains(secret))
                let display = ModelErrorSanitizer.displayMessage(for: error, secrets: [secret])
                XCTAssertTrue(display.contains("HTTP \(status)"))
                XCTAssertFalse(display.contains(secret))
            } catch {
                XCTFail("Unexpected error type: \(error)")
            }
        }
    }

    func testHTTP200ButInvalidCompletionIsNotReportedAsSuccess() async throws {
        StubURLProtocol.responseBody = Data(#"{"data":[]}"#.utf8)
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "stub")
        do {
            try await ModelConnectionTester.testConnection(profile: profile, apiKey: "key", session: session)
            XCTFail("Expected structurally invalid success to fail")
        } catch let error as AgentModelError {
            guard case .invalidResponse(let message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("choices"))
        }
    }

    func testModelListSuccessAndUnsupportedEndpointRetainManualModel() async throws {
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "typed-by-user")
        StubURLProtocol.responseBody = Data(#"{"data":[{"id":"model-b"},{"id":"model-a"}]}"#.utf8)
        let ids = try await ModelConnectionTester.fetchModelIDs(profile: profile, apiKey: "key", session: session)
        XCTAssertEqual(ids, ["model-a", "model-b"])
        XCTAssertEqual(profile.modelID, "typed-by-user")
        XCTAssertEqual(StubURLProtocol.requests.first?.httpMethod, "GET")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.absoluteString, "http://127.0.0.1:9/v1/models")

        StubURLProtocol.statusCode = 404
        StubURLProtocol.responseBody = Data(#"{"error":{"message":"models not supported"}}"#.utf8)
        do {
            _ = try await ModelConnectionTester.fetchModelIDs(profile: profile, apiKey: "key", session: session)
            XCTFail("Expected /models 404 to be explicit")
        } catch let error as AgentModelError {
            guard case .http(404, let message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("models not supported"))
        }
        XCTAssertEqual(profile.modelID, "typed-by-user")
    }

    func testMissingRemoteKeyFailsBeforeAnyRequestAndProfileCanSaveWithoutKey() async throws {
        let profile = ModelProfile(name: "Remote", provider: .openAICompatible, baseURL: "https://api.example.com/v1", modelID: "model")
        do {
            try await ModelConnectionTester.testConnection(profile: profile, apiKey: "", session: session)
            XCTFail("Expected missing key")
        } catch let error as AgentModelError {
            guard case .missingAPIKey = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = AgentStore(storageDirectory: directory)
        let keyless = ModelProfile(name: "Keyless", provider: .openAICompatible, baseURL: "https://api.example.com/v1", modelID: "")
        try store.addProfile(keyless, apiKey: "")
        let data = try Data(contentsOf: directory.appendingPathComponent("agent-workspace.json"))
        let text = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(text.contains("Keyless"))
        XCTAssertFalse(text.contains("apiKey"))
        XCTAssertFalse(text.contains("Authorization"))
    }

    func testOpenAIStreamMergesTextAndToolCallFragments() async throws {
        let response = """
        data: {"choices":[{"delta":{"content":"我先"}}]}

        data: {"choices":[{"delta":{"content":"读取。","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read_paper","arguments":""}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"paper_id\\":\\"11111111-1111-1111-1111-111111111111\\","}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"start_page\\":2}"}}]}}]}

        data: [DONE]
        """
        StubURLProtocol.responseBody = Data(response.utf8)
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "stub-model")
        let client = OpenAICompatibleClient(profile: profile, apiKey: "test-key", session: session)
        var streamed = ""
        let turn = try await client.streamTurn(
            systemPrompt: "system",
            messages: [ModelWireMessage(role: "user", content: "read")],
            tools: []
        ) { fragment in
            streamed += fragment
        }

        XCTAssertEqual(streamed, "我先读取。")
        XCTAssertEqual(turn.text, "我先读取。")
        XCTAssertEqual(turn.toolCalls.count, 1)
        XCTAssertEqual(turn.toolCalls.first?.id, "call_1")
        XCTAssertEqual(turn.toolCalls.first?.name, "read_paper")
        let arguments = try XCTUnwrap(turn.toolCalls.first?.argumentsJSON.data(using: .utf8))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: arguments) as? [String: Any])
        XCTAssertEqual(object["start_page"] as? Int, 2)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:9/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try XCTUnwrap(firstRequestBody())
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertNotNil(body["tools"])
    }

    func testOpenAIReasoningIsKeptSeparateFromAnswer() async throws {
        let response = """
        data: {"choices":[{"delta":{"reasoning_content":"先比较研究方法。"}}]}

        data: {"choices":[{"delta":{"content":"结论如下。"}}]}

        data: [DONE]
        """
        StubURLProtocol.responseBody = Data(response.utf8)
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "stub-model")
        let client = OpenAICompatibleClient(profile: profile, apiKey: "test-key", session: session)
        var streamed = ""
        let turn = try await client.streamTurn(systemPrompt: "system", messages: [], tools: []) { streamed += $0 }
        XCTAssertEqual(turn.reasoning, "先比较研究方法。")
        XCTAssertEqual(turn.text, "结论如下。")
        XCTAssertEqual(streamed, "结论如下。")
    }

    func testOpenAIWithoutReasoningDoesNotSynthesizeIt() async throws {
        StubURLProtocol.responseBody = Data("""
        data: {"choices":[{"delta":{"content":"普通回答"}}]}
        data: [DONE]
        """.utf8)
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "stub-model")
        let client = OpenAICompatibleClient(profile: profile, apiKey: "test-key", session: session)
        let turn = try await client.streamTurn(systemPrompt: "system", messages: [], tools: []) { _ in }
        XCTAssertNil(turn.reasoning)
        XCTAssertEqual(turn.text, "普通回答")
    }

    func testAnthropicStreamMergesToolInput() async throws {
        let response = """
        event: message_start
        data: {"type":"message_start"}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"正在阅读"}}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"read_paper","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"paper_id\\":\\"11111111-1111-1111-1111-111111111111\\"}"}}

        event: message_stop
        data: {"type":"message_stop"}
        """
        StubURLProtocol.responseBody = Data(response.utf8)
        let profile = ModelProfile(name: "Stub", provider: .anthropic, baseURL: "http://127.0.0.1:9/v1", modelID: "claude-test")
        let client = AnthropicClient(profile: profile, apiKey: "anthropic-key", session: session)
        let turn = try await client.streamTurn(
            systemPrompt: "system",
            messages: [
                ModelWireMessage(role: "user", content: "read"),
                ModelWireMessage(
                    role: "assistant",
                    content: "",
                    toolCalls: [ModelWireToolCall(id: "toolu_0", name: "list_project_resources", argumentsJSON: "{}")]
                ),
                ModelWireMessage(role: "tool", content: "resources", toolCallID: "toolu_0", name: "list_project_resources")
            ],
            tools: []
        ) { _ in }

        XCTAssertEqual(turn.text, "正在阅读")
        XCTAssertEqual(turn.toolCalls.first?.id, "toolu_1")
        XCTAssertEqual(turn.toolCalls.first?.name, "read_paper")
        let arguments = try XCTUnwrap(turn.toolCalls.first?.argumentsJSON.data(using: .utf8))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: arguments))

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:9/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "anthropic-key")
        let body = try XCTUnwrap(firstRequestBody())
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let lastContent = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(lastContent.first?["type"] as? String, "tool_result")
        XCTAssertEqual(lastContent.first?["tool_use_id"] as? String, "toolu_0")
    }

    func testRemotePlainHTTPIsRejectedBeforeRequest() async throws {
        XCTAssertNoThrow(try ModelEndpointPolicy.validate(baseURL: "http://localhost:11434/v1"))
        XCTAssertNoThrow(try ModelEndpointPolicy.validate(baseURL: "http://127.0.0.1:8080/v1"))
        XCTAssertNoThrow(try ModelEndpointPolicy.validate(baseURL: "https://api.example.com/v1"))
        XCTAssertThrowsError(try ModelEndpointPolicy.validate(baseURL: "http://api.example.com/v1")) { error in
            guard case .invalidConfiguration(let message) = error as? AgentModelError else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("HTTPS"))
        }

        let profile = ModelProfile(name: "Remote", provider: .openAICompatible, baseURL: "http://api.example.com/v1", modelID: "test")
        let client = OpenAICompatibleClient(profile: profile, apiKey: "secret", session: session)
        do {
            _ = try await client.streamTurn(systemPrompt: "", messages: [], tools: [], onText: { _ in })
            XCTFail("Expected remote HTTP to be rejected")
        } catch let error as AgentModelError {
            guard case .invalidConfiguration = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testHTTPErrorIncludesServerMessage() async throws {
        StubURLProtocol.statusCode = 401
        StubURLProtocol.responseBody = Data(#"{"error":{"message":"invalid api key"}}"#.utf8)
        let profile = ModelProfile(name: "Stub", provider: .openAICompatible, baseURL: "http://127.0.0.1:9/v1", modelID: "stub")
        let client = OpenAICompatibleClient(profile: profile, apiKey: "bad", session: session)
        do {
            _ = try await client.streamTurn(systemPrompt: "", messages: [], tools: [], onText: { _ in })
            XCTFail("Expected HTTP error")
        } catch let error as AgentModelError {
            guard case .http(401, let message) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(message.contains("invalid api key"))
        }
        StubURLProtocol.statusCode = 200
    }

    private func firstRequestBody() throws -> [String: Any]? {
        if let data = StubURLProtocol.requestBodies.first,
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        guard let data = StubURLProtocol.requests.first?.httpBody else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

private final class StubURLProtocol: URLProtocol {
    static var responseBody = Data()
    static var statusCode = 200
    static var requests: [URLRequest] = []
    static var requestBodies: [Data] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        if let body = request.httpBody {
            Self.requestBodies.append(body)
        } else if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            let bufferSize = 16_384
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer {
                buffer.deallocate()
                stream.close()
            }
            while stream.hasBytesAvailable {
                let count = stream.read(buffer, maxLength: bufferSize)
                if count > 0 { data.append(buffer, count: count) } else { break }
            }
            Self.requestBodies.append(data)
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Self.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.responseBody)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
