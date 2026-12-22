import XCTest
@testable import ResearchOS

/// 脚本化 Responses SSE 桩：按序消费状态/响应体，记录请求与请求头。
/// （internal 供 CodexTurnRunnerTests 复用；测试串行执行。）
final class ResponsesStubURLProtocol: URLProtocol {
    struct Scripted {
        var status: Int
        var body: String
        /// 响应前延迟（秒）；超时测试用。
        var delay: TimeInterval = 0
        /// 发出 body 后以 URLError.cancelled 中断（模拟流式连接被取消）。
        var cancelAfterBody: Bool = false
    }

    static let lock = NSLock()
    static var scripted: [Scripted] = []
    static var requests: [URLRequest] = []
    static var requestBodies: [Data] = []
    static var authorizationHeaders: [String?] = []

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        scripted = []
        requests = []
        requestBodies = []
        authorizationHeaders = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        Self.authorizationHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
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
        let next: Scripted
        if Self.scripted.count > 1 {
            next = Self.scripted.removeFirst()
        } else {
            next = Self.scripted.last ?? Scripted(status: 500, body: "{}")
        }
        Self.lock.unlock()

        let respond = { [weak self] in
            guard let self, let client = self.client, let url = self.request.url else { return }
            let response = HTTPURLResponse(
                url: url,
                statusCode: next.status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: Data(next.body.utf8))
            if next.cancelAfterBody {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self else { return }
                    client.urlProtocol(self, didFailWithError: URLError(.cancelled))
                }
            } else {
                client.urlProtocolDidFinishLoading(self)
            }
        }
        if next.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + next.delay, execute: respond)
        } else {
            respond()
        }
    }

    override func stopLoading() {}
}

@MainActor
final class CodexResponsesClientTests: XCTestCase {
    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - 工具

    private func makeClient(
        apiKey: String = "sk-test-key",
        maxRetryCount: Int = 2,
        delay: @escaping @MainActor (Int) async throws -> Void = { _ in }
    ) -> CodexResponsesClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        return CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: apiKey,
            session: URLSession(configuration: configuration),
            maxRetryCount: maxRetryCount,
            delay: delay
        )
    }

    private func jsonLine(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func makeRequest() -> CodexResponsesRequest {
        CodexResponsesRequest(
            model: "gpt-5.1-codex",
            stream: true,
            input: [
                .message(CodexInputMessage(
                    role: "user",
                    content: [CodexInputContent(type: "input_text", text: "读取 a.txt")]
                ))
            ],
            tools: [
                CodexToolDefinition(
                    name: "read_file",
                    description: "读取文件",
                    strict: false,
                    parameters: .object(["type": .string("object")])
                )
            ],
            toolChoice: .string("auto"),
            parallelToolCalls: true,
            store: false
        )
    }

    private let messageItem: [String: Any] = [
        "type": "message",
        "id": "msg_1",
        "role": "assistant",
        "content": [["type": "output_text", "text": "你好"]]
    ]

    private let functionCallItem: [String: Any] = [
        "type": "function_call",
        "status": "completed",
        "id": "fc_1",
        "name": "read_file",
        "namespace": "mcp__aetheris_research",
        "arguments": #"{"path":"a.txt"}"#,
        "call_id": "call_1"
    ]

    private let usageObject: [String: Any] = [
        "input_tokens": 100,
        "output_tokens": 20,
        "total_tokens": 120,
        "input_tokens_details": ["cached_tokens": 5],
        "output_tokens_details": ["reasoning_tokens": 7]
    ]

    // MARK: - 流式全事件

    func testStreamingToolScriptDeliversAllEventsInOrder() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: sse([
            ["type": "response.created", "response": ["id": "resp_1"]],
            ["type": "response.output_item.added", "item": messageItem],
            ["type": "response.output_text.delta", "delta": "你"],
            ["type": "response.output_text.delta", "delta": "好"],
            ["type": "response.output_item.done", "item": messageItem],
            ["type": "response.output_item.added", "item": functionCallItem],
            ["type": "response.output_item.done", "item": functionCallItem],
            ["type": "response.completed", "response": ["id": "resp_1", "usage": usageObject]]
        ]))]

        let client = makeClient()
        var events: [CodexModelStreamEvent] = []
        let result = try await client.stream(makeRequest()) { events.append($0) }

        XCTAssertEqual(events.count, 8)
        guard case .created(let responseID) = events[0] else { return XCTFail("首个事件应为 created：\(events[0])") }
        XCTAssertEqual(responseID, "resp_1")
        XCTAssertEqual(events[1], .outputItemAdded(item: .message(CodexInputMessage(
            id: "msg_1",
            role: "assistant",
            content: [CodexInputContent(type: "output_text", text: "你好")]
        ))))
        XCTAssertEqual(events[2], .outputTextDelta("你"))
        XCTAssertEqual(events[3], .outputTextDelta("好"))
        guard case .outputItemDone = events[4] else { return XCTFail("应有 output_item.done：\(events[4])") }
        guard case .outputItemDone(.functionCall(let call)) = events[6] else {
            return XCTFail("第 7 个事件应为 function_call done：\(events[6])")
        }
        XCTAssertEqual(call.name, "read_file")
        XCTAssertEqual(call.callID, "call_1")
        XCTAssertEqual(call.namespace, "mcp__aetheris_research")
        XCTAssertEqual(call.arguments, #"{"path":"a.txt"}"#)
        guard case .completed = events[7] else { return XCTFail("末事件应为 completed：\(events[7])") }

        XCTAssertEqual(result.responseID, "resp_1")
        XCTAssertEqual(result.outputItems.count, 2)
        XCTAssertEqual(result.usage?.inputTokens, 100)
        XCTAssertEqual(result.usage?.cachedTokens, 5)
        XCTAssertEqual(result.usage?.reasoningTokens, 7)
        XCTAssertEqual(result.usage?.totalTokens, 120)

        // 请求形态与鉴权
        let request = try XCTUnwrap(ResponsesStubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:9/v1/responses")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(ResponsesStubURLProtocol.authorizationHeaders.first ?? nil, "Bearer sk-test-key")
        let body = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.first)
        let decoded = try JSONDecoder().decode(CodexResponsesRequest.self, from: body)
        XCTAssertEqual(decoded.model, "gpt-5.1-codex")
        XCTAssertEqual(decoded.stream, true)
        XCTAssertEqual(decoded.tools.map(\.name), ["read_file"])
        XCTAssertEqual(decoded.toolChoice, .string("auto"))
    }

    // MARK: - 重试

    func testRetryOn503ThenSuccess() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 503, body: #"{"error":{"message":"busy"}}"#),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_retry"]],
                ["type": "response.completed", "response": ["id": "resp_retry", "usage": usageObject]]
            ]))
        ]

        let client = makeClient(maxRetryCount: 2)
        let result = try await client.stream(makeRequest()) { _ in }

        XCTAssertEqual(result.responseID, "resp_retry")
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 2)
    }

    func testNoRetryAfterRetryBudgetExhausted() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 503, body: #"{"error":{"message":"busy"}}"#)
        ]

        let client = makeClient(maxRetryCount: 1)
        do {
            _ = try await client.stream(makeRequest()) { _ in }
            XCTFail("应抛出 HTTP 错误")
        } catch let error as CodexResponsesError {
            XCTAssertEqual(error, .http(status: 503, message: "busy"))
        }
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 2, "1 次原始 + 1 次重试")
    }

    // MARK: - 错误与密钥脱敏

    func testResponseFailedEventIsSanitized() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: sse([
            ["type": "response.failed", "response": [
                "error": ["code": "invalid_api_key", "message": "Incorrect API key: sk-super-secret-abc"]
            ]]
        ]))]

        let client = makeClient(apiKey: "sk-super-secret-abc")
        do {
            _ = try await client.stream(makeRequest()) { _ in }
            XCTFail("应抛出 response.failed")
        } catch let error as CodexResponsesError {
            guard case .api(let code, let message) = error else {
                return XCTFail("应为 api 错误：\(error)")
            }
            XCTAssertEqual(code, "invalid_api_key")
            XCTAssertTrue(message.contains("Incorrect API key"), message)
            XCTAssertFalse(message.contains("sk-super-secret-abc"), "错误消息不得含密钥：\(message)")
            XCTAssertFalse(error.localizedDescription.contains("sk-super-secret-abc"))
        }
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 1, "流事件后的失败不重试")
    }

    func testHTTPErrorBodyIsSanitized() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(
            status: 401,
            body: #"{"error":{"message":"Incorrect API key provided: sk-http-secret"}}"#
        )]

        let client = makeClient(apiKey: "sk-http-secret", maxRetryCount: 0)
        do {
            _ = try await client.stream(makeRequest()) { _ in }
            XCTFail("应抛出 401")
        } catch let error as CodexResponsesError {
            guard case .http(let status, let message) = error else {
                return XCTFail("应为 http 错误：\(error)")
            }
            XCTAssertEqual(status, 401)
            XCTAssertFalse(message.contains("sk-http-secret"), "错误消息不得含密钥：\(message)")
            XCTAssertTrue(message.contains("Incorrect API key"), message)
        }
    }

    // MARK: - 流终止语义

    func testStreamEndingWithoutCompletionThrows() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: sse([
            ["type": "response.created", "response": ["id": "resp_x"]]
        ]))]

        let client = makeClient()
        do {
            _ = try await client.stream(makeRequest()) { _ in }
            XCTFail("应抛出流提前结束")
        } catch let error as CodexResponsesError {
            XCTAssertEqual(error, .streamEndedWithoutCompletion)
        }
    }

    func testIncompleteInterruptedIsTreatedAsCompletedAndOtherReasonFails() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: sse([
            ["type": "response.incomplete", "response": [
                "id": "resp_int",
                "incomplete_details": ["reason": "interrupted"],
                "usage": usageObject
            ]]
        ]))]
        let client = makeClient()
        let interrupted = try await client.stream(makeRequest()) { _ in }
        XCTAssertEqual(interrupted.responseID, "resp_int")
        XCTAssertEqual(interrupted.usage?.outputTokens, 20)

        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: sse([
            ["type": "response.incomplete", "response": [
                "id": "resp_bad",
                "incomplete_details": ["reason": "content_filter"]
            ]]
        ]))]
        do {
            _ = try await client.stream(makeRequest()) { _ in }
            XCTFail("content_filter 应抛错")
        } catch let error as CodexResponsesError {
            XCTAssertEqual(error, .incomplete(reason: "content_filter"))
        }
    }

    // MARK: - 真实最小单轮（需用户批准；未提供凭据时显式 skip）

    func testRealOpenAISmallestTurnIfApproved() async throws {
        guard let key = ProcessInfo.processInfo.environment["AETHERIS_OPENAI_REAL_KEY"],
              !key.isEmpty else {
            throw XCTSkip("未经用户批准的凭据不执行真实调用：设置 AETHERIS_OPENAI_REAL_KEY 后运行")
        }
        let model = ProcessInfo.processInfo.environment["AETHERIS_OPENAI_MODEL"] ?? "gpt-4.1-mini"
        // 默认 OpenAI 官方；第三方 Responses 兼容服务（如 MiMo）可用 BASE_URL 覆盖。
        let baseURL = URL(string: ProcessInfo.processInfo.environment["AETHERIS_OPENAI_BASE_URL"]
            ?? "https://api.openai.com/v1")!
        let client = CodexResponsesClient(
            baseURL: baseURL,
            apiKey: key
        )
        let request = CodexResponsesRequest(
            model: model,
            stream: true,
            input: [.message(CodexInputMessage(
                role: "user",
                content: [CodexInputContent(type: "input_text", text: "Reply with OK only.")]
            ))],
            tools: [],
            store: false
        )
        var sawCompletion = false
        let result = try await client.stream(request) { event in
            if case .completed = event { sawCompletion = true }
        }
        XCTAssertTrue(sawCompletion)
        XCTAssertNotNil(result.usage)
        XCTAssertGreaterThan(result.usage?.totalTokens ?? 0, 0)
    }
}
