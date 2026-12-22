import XCTest
@testable import ResearchOS

/// TR-6.1：interrupt / steer / 超时 / 取消（含包装型）四路径；
/// TR-6.2：rollout 落盘后新实例（模拟重启）resume 回放事件序列与中断前一致。
@MainActor
final class CodexControlTests: XCTestCase {
    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        super.tearDown()
    }

    // MARK: 夹具

    private final class ToolSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false

        func fire() {
            lock.lock()
            fired = true
            lock.unlock()
        }

        var isFired: Bool {
            lock.lock()
            defer { lock.unlock() }
            return fired
        }
    }

    private func makeClient(
        timeoutInterval: TimeInterval = 120
    ) -> CodexResponsesClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        return CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test-key",
            session: URLSession(configuration: configuration),
            timeoutInterval: timeoutInterval,
            maxRetryCount: 0,
            delay: { _ in }
        )
    }

    private func jsonLine(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func usage(_ input: Int, _ output: Int) -> [String: Any] {
        [
            "input_tokens": input,
            "output_tokens": output,
            "total_tokens": input + output,
        ]
    }

    private func userInput() -> [CodexResponseInputItem] {
        [.message(CodexInputMessage(
            role: "user",
            content: [CodexInputContent(type: "input_text", text: "开始")]
        ))]
    }

    /// 请求1：assistant 文本 + function_call；请求2：收尾 message。
    private func twoRoundScript() -> [[String: Any]] {
        [
            [
                "type": "response.created", "response": ["id": "resp_1"],
            ],
            [
                "type": "response.output_item.done",
                "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": "先准备一下。"]],
                ],
            ],
            [
                "type": "response.output_item.done",
                "item": [
                    "type": "function_call", "status": "completed", "id": "fc_1",
                    "name": "read_file", "arguments": #"{"path":"a.txt"}"#, "call_id": "call_1",
                ],
            ],
            [
                "type": "response.completed", "response": ["id": "resp_1", "usage": usage(100, 20)],
            ],
        ]
    }

    // MARK: interrupt（保留已完成观察）

    func testInterruptPreservesCompletedObservations() async throws {
        ResponsesStubURLProtocol.reset()
        let secondRound: [[String: Any]] = [
            ["type": "response.created", "response": ["id": "resp_2"]],
            [
                "type": "response.output_item.done",
                "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "不应到达"]],
                ],
            ],
            ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(1, 1)]],
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(twoRoundScript())),
            .init(status: 200, body: sse(secondRound)),
        ]

        let signal = ToolSignal()
        let runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 5,
            executeTool: { _ in
                signal.fire()
                // 长工具：等待外部 cancel（30s 上限）
                try await Task.sleep(nanoseconds: 30_000_000_000)
                return "unreachable"
            }
        )

        var events: [CodexTurnEvent] = []
        let task = Task { try await runner.run(initialInput: self.userInput()) { events.append($0) } }

        for _ in 0..<500 where !signal.isFired {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(signal.isFired, "工具应已开始执行")
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("interrupt 应抛 CodexTurnInterrupted")
        } catch let error as CodexTurnInterrupted {
            // 已完成观察保留：第一轮 assistant 文本、usage、responseID
            XCTAssertEqual(error.partial.text, "先准备一下。")
            XCTAssertEqual(error.partial.responseIDs, ["resp_1"])
            XCTAssertEqual(error.partial.modelRequestCount, 1)
            XCTAssertEqual(error.partial.toolCallCount, 0)
            XCTAssertEqual(error.partial.usage?.inputTokens, 100)
        }

        // 工具未完成 → 无 toolCompleted；未发起第二次模型请求
        XCTAssertFalse(events.contains { if case .toolCompleted = $0 { return true }; return false })
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 1)
    }

    // MARK: steer（追加输入不重启轮）

    func testSteerInjectsInputIntoSameTurnWithoutRestart() async throws {
        ResponsesStubURLProtocol.reset()
        let secondRound: [[String: Any]] = [
            ["type": "response.created", "response": ["id": "resp_2"]],
            [
                "type": "response.output_item.done",
                "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "已按追加指令完成。"]],
                ],
            ],
            ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(10, 5)]],
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(twoRoundScript())),
            .init(status: 200, body: sse(secondRound)),
        ]

        var runner: CodexTurnRunner!
        runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 5,
            executeTool: { _ in
                // turn 进行中追加用户输入
                runner.steer("追加指令：顺便检查 b.txt")
                return "alpha"
            }
        )

        let result = try await runner.run(initialInput: userInput()) { _ in }

        // 同一轮：2 次模型请求、一个结果（text 跨请求累计）
        XCTAssertEqual(result.modelRequestCount, 2)
        XCTAssertEqual(result.text, "先准备一下。已按追加指令完成。")
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 2)

        // 第二次请求 input：initial user + 请求1 的 assistant message + function_call
        // + function_call_output，之后追加 steer 的 user message
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        let types = secondRequest.input.map(\.type)
        XCTAssertEqual(types, ["message", "message", "function_call", "function_call_output", "message"])
        guard case .message(let steerMessage) = secondRequest.input.last else {
            return XCTFail("末项应为 steer 注入的 user message：\(secondRequest.input)")
        }
        XCTAssertEqual(steerMessage.role, "user")
        XCTAssertEqual(steerMessage.content.first?.text, "追加指令：顺便检查 b.txt")
    }

    // MARK: Review P1-6：steer 在模型直接收尾时到达也必须被消费

    func testSteerArrivingAtFinalResponseTriggersAnotherRequest() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": "第一轮直接回答"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(10, 5)]],
            ]), delay: 0.4),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "已处理追加指令"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(10, 5)]],
            ])),
        ]

        let runner = CodexTurnRunner(
            client: makeClient(), model: "m", tools: [], maxModelRequests: 3,
            executeTool: { _ in "" }
        )
        // 在第一个响应即将收尾时追加（0.15s 后；delay 0.4s 保证 pending 在收尾前入队）。
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            runner.steer("补充：请再检查一次")
        }

        let result = try await runner.run(initialInput: userInput()) { _ in }

        XCTAssertEqual(result.modelRequestCount, 2, "收尾前的 steer 应触发续跑而非丢弃")
        XCTAssertEqual(result.text, "第一轮直接回答已处理追加指令")
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        let lastText: String? = {
            guard case .message(let message) = secondRequest.input.last else { return nil }
            return message.content.first?.text
        }()
        XCTAssertEqual(lastText, "补充：请再检查一次")
    }

    // MARK: 超时

    func testModelRequestTimeoutMapsToRequestTimedOut() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(twoRoundScript()), delay: 2.0),
        ]

        let runner = CodexTurnRunner(
            client: makeClient(timeoutInterval: 0.3),
            model: "m",
            tools: [],
            maxModelRequests: 2,
            executeTool: { _ in "unreachable" }
        )

        do {
            _ = try await runner.run(initialInput: userInput()) { _ in }
            XCTFail("超时应抛 CodexTurnError.requestTimedOut")
        } catch let error as CodexTurnError {
            XCTAssertEqual(error, .requestTimedOut)
        }
    }

    // MARK: 包装型取消（工具抛 URLError.cancelled）

    func testWrappedCancellationAbortsTurnInsteadOfFeedingBack() async throws {
        ResponsesStubURLProtocol.reset()
        let secondRound: [[String: Any]] = [
            ["type": "response.created", "response": ["id": "resp_2"]],
            ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(1, 1)]],
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(twoRoundScript())),
            .init(status: 200, body: sse(secondRound)),
        ]

        let runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 5,
            executeTool: { _ in
                // 包装型取消：CancellationError 以外的取消形态
                throw URLError(.cancelled)
            }
        )

        var events: [CodexTurnEvent] = []
        do {
            _ = try await runner.run(initialInput: userInput()) { events.append($0) }
            XCTFail("包装型取消应中止 turn")
        } catch let error as CodexTurnInterrupted {
            XCTAssertEqual(error.partial.responseIDs, ["resp_1"])
        }

        // 不回填继续：无 toolCompleted、无第二次请求
        XCTAssertFalse(events.contains { if case .toolCompleted = $0 { return true }; return false })
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 1)
    }

    // MARK: rollout 落盘 / resume / fork / 分页

    private func makeStore() throws -> (CodexThreadStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-rollout-\(UUID().uuidString)", isDirectory: true)
        return (try CodexThreadStore(directory: dir), dir)
    }

    private let sampleEvents: [CodexEvent] = [
        .threadStarted(threadID: "t-1"),
        .turnStarted,
        .itemStarted(item: .agentMessage(id: "msg_1", text: "你好", phase: nil)),
        .itemCompleted(item: .agentMessage(id: "msg_1", text: "你好", phase: nil)),
        .turnCompleted(usage: CodexUsage(inputTokens: 10, outputTokens: 5)),
    ]

    func testRolloutResumeReplaysIdenticalSequenceAfterRestart() throws {
        let (store, dir) = try makeStore()
        for event in sampleEvents {
            try store.append(threadID: "t-1", record: .init(payload: .event(event)))
        }
        try store.recordUserPrompt(threadID: "t-1", text: "开始吧")

        // 模拟重启：同目录新建实例
        let reopened = try CodexThreadStore(directory: dir)
        XCTAssertEqual(try reopened.events(threadID: "t-1"), sampleEvents, "回放序列必须与中断前一致")
        XCTAssertEqual(try reopened.userPrompts(threadID: "t-1"), ["开始吧"])
        XCTAssertTrue(reopened.exists(threadID: "t-1"))
        XCTAssertEqual(reopened.threadIDs(), ["t-1"])
    }

    func testRolloutPagination() throws {
        let (store, _) = try makeStore()
        for index in 0..<5 {
            try store.append(
                threadID: "t-page",
                record: .init(payload: .event(.error(message: "e\(index)")))
            )
        }
        let page = try store.records(threadID: "t-page", offset: 2, limit: 2)
        XCTAssertEqual(page.count, 2)
        XCTAssertEqual(page.first?.payload, .event(.error(message: "e2")))
        XCTAssertEqual(page.last?.payload, .event(.error(message: "e3")))
        XCTAssertEqual(try store.records(threadID: "t-page", offset: 4).count, 1)
        XCTAssertEqual(try store.records(threadID: "t-page", offset: 9).count, 0)
    }

    func testForkCreatesIndependentHistoryFork() throws {
        let (store, _) = try makeStore()
        try store.append(threadID: "src", record: .init(payload: .event(.threadStarted(threadID: "src"))))
        try store.append(threadID: "src", record: .init(payload: .event(.turnStarted)))

        try store.fork(from: "src", to: "branch")
        XCTAssertEqual(try store.events(threadID: "branch"), try store.events(threadID: "src"))

        // 分叉后互不影响
        try store.append(threadID: "branch", record: .init(payload: .event(.turnFailed(message: "仅分支"))))
        XCTAssertEqual(try store.records(threadID: "src").count, 2)
        XCTAssertEqual(try store.records(threadID: "branch").count, 3)
    }

    func testInvalidThreadIDIsRejected() throws {
        let (store, _) = try makeStore()
        for bad in ["../evil", "a/b", "", ".."] {
            XCTAssertThrowsError(try store.append(
                threadID: bad,
                record: .init(payload: .event(.turnStarted))
            ), "应拒绝非法 thread ID：\(bad)")
        }
    }

    func testRolloutDirectoryIsReservedAgainstWorkspaceWrites() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-reserved-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = WorkspaceWriteGate()
        let workspace = AgentWorkspaceTools(rootURL: root, writeGate: gate)

        XCTAssertThrowsError(
            try workspace.proposeWrite(
                path: "\(CodexThreadStore.directoryName)/stolen.jsonl",
                content: "x",
                callID: "c1"
            )
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("内部状态目录"), error.localizedDescription)
        }
    }
}
