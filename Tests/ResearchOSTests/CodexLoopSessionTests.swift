import XCTest
@testable import ResearchOS

/// TR-10.1：五场景渲染分支——流式文本、活动项、审批卡、打断/恢复、usage/错误。
/// 断言 `CodexLoopSession.displayState()` 的分支优先级与状态迁移。
@MainActor
final class CodexLoopSessionTests: XCTestCase {
    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        super.tearDown()
    }

    // MARK: 夹具

    private func makeClient() -> CodexResponsesClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        return CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test-key",
            session: URLSession(configuration: configuration),
            maxRetryCount: 0,
            delay: { _ in }
        )
    }

    private func makeHost(
        approve: @escaping CodexToolApprovalHandler = { _ in .approved }
    ) throws -> CodexToolHost {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-loop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return CodexToolHost(rootURL: root, writeGate: WorkspaceWriteGate(), approve: approve)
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

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func fire() { lock.lock(); on = true; lock.unlock() }
        var isOn: Bool { lock.lock(); defer { lock.unlock() }; return on }
    }

    // MARK: 场景1：流式文本

    func testStreamingScenarioAccumulatesDeltasThenCompletes() async throws {
        ResponsesStubURLProtocol.reset()
        // r1：delta + function_call（工具执行期间提供流式观察窗口）；r2：收尾
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_text.delta", "delta": "正在"],
                ["type": "response.output_item.done", "item": [
                    "type": "function_call", "status": "completed", "id": "fc_1",
                    "name": "read_file", "arguments": #"{"path":"a.txt"}"#, "call_id": "call_1",
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(120, 40)]],
            ])),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "正在回答。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(30, 20)]],
            ])),
        ]

        let flag = Flag()
        let session = CodexLoopSession()
        session.start(initialInput: userInput()) {
            CodexTurnRunner(
                client: self.makeClient(),
                model: "m",
                tools: [CodexToolDefinition(name: "read_file")],
                maxModelRequests: 3,
                executeTool: { _ in
                    flag.fire()
                    // 工具执行窗口：给测试留出观察流式态的时间
                    try await Task.sleep(nanoseconds: 1_500_000_000)
                    return "alpha"
                }
            )
        }

        // 工具执行期间：r1 的 delta 已到达且 turn 未结束 → 流式分支
        let observed = await waitUntil { flag.isOn && !session.streamingText.isEmpty }
        XCTAssertTrue(observed, "工具执行窗口内应观察到流式增量")
        if case .streaming(let text) = session.displayState() {
            XCTAssertTrue(text.contains("正在"), text)
        } else {
            XCTFail("有增量且未结束时应为 .streaming，实际 \(session.displayState())")
        }

        let finished = await waitUntil {
            if case .completed = session.phase { return true }
            return false
        }
        XCTAssertTrue(finished, "应完成本轮")
        if case .completed(let result) = session.phase {
            XCTAssertEqual(result.text, "正在回答。")
            XCTAssertEqual(result.usage?.inputTokens, 150, "usage 跨请求合计 120+30")
        } else {
            XCTFail("应为 completed")
        }
        // 完成后显示 completed（含 turn 汇总 usage）
        if case .completed = session.displayState() {} else {
            XCTFail("完成后应为 .completed，实际 \(session.displayState())")
        }
    }

    // MARK: 场景2：活动项

    func testActivityScenarioShowsRunningThenCompletedRow() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "function_call", "status": "completed", "id": "fc_1",
                    "name": "read_file", "arguments": #"{"path":"a.txt"}"#, "call_id": "call_1",
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(10, 5)]],
            ])),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "已读取。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(10, 5)]],
            ])),
        ]

        let flag = Flag()
        let session = CodexLoopSession()
        session.start(initialInput: userInput()) {
            CodexTurnRunner(
                client: self.makeClient(),
                model: "m",
                tools: [CodexToolDefinition(name: "read_file")],
                maxModelRequests: 3,
                executeTool: { _ in
                    flag.fire()
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                    return "unused"
                }
            )
        }

        // 工具执行中：活动项 running 分支
        let running = await waitUntil {
            session.activity.first?.status == .running
        }
        XCTAssertTrue(running, "应出现 running 活动项")
        if case .activity(let items, let isActive) = session.displayState() {
            XCTAssertEqual(items.first?.name, "read_file")
            XCTAssertTrue(isActive)
        } else {
            XCTFail("工具执行中应为 .activity，实际 \(session.displayState())")
        }

        // 打断 → 已完成观察保留（活动项未完成则不标记 completed）
        session.interrupt()
        let interrupted = await waitUntil {
            if case .interrupted = session.phase { return true }
            return false
        }
        XCTAssertTrue(interrupted, "打断应进入 interrupted")
        _ = flag
    }

    // MARK: 场景3：审批卡

    func testApprovalScenarioSurfacesCardAndResolvesDecision() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "function_call", "status": "completed", "id": "fc_1",
                    "name": "exec_command", "arguments": #"{"cmd":"echo hi"}"#, "call_id": "call_1",
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(10, 5)]],
            ])),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "命令已执行。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(10, 5)]],
            ])),
        ]

        let session = CodexLoopSession()
        let host = try makeHost(approve: session.approvalHandler)
        session.start(initialInput: userInput()) {
            CodexTurnRunner(
                client: self.makeClient(),
                model: "m",
                tools: CodexToolHost.definitions,
                maxModelRequests: 3,
                executeTool: { call in try await host.execute(call: call) }
            )
        }

        // 审批卡浮出（displayState 审批优先）
        let surfaced = await waitUntil { session.pendingApproval != nil }
        XCTAssertTrue(surfaced, "应浮出审批请求")
        if case .approval(let request) = session.displayState() {
            XCTAssertEqual(request.toolName, "exec_command")
            XCTAssertTrue(request.reviewText.contains("echo hi"))
        } else {
            XCTFail("pendingApproval 非空时应为 .approval，实际 \(session.displayState())")
        }

        // 批准 → 本轮继续并完成
        session.resolveApproval(.approved)
        let finished = await waitUntil {
            if case .completed = session.phase { return true }
            return false
        }
        XCTAssertTrue(finished, "批准后应完成")
        XCTAssertNil(session.pendingApproval)
        if case .completed(let result) = session.phase {
            XCTAssertEqual(result.text, "命令已执行。")
        }
    }

    // MARK: 场景4：打断 / 恢复

    func testInterruptScenarioPreservesPartialAndAcknowledges() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": "已完成的观察。"]],
                ]],
                ["type": "response.output_item.done", "item": [
                    "type": "function_call", "status": "completed", "id": "fc_1",
                    "name": "read_file", "arguments": #"{"path":"a.txt"}"#, "call_id": "call_1",
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(77, 11)]],
            ])),
        ]

        let session = CodexLoopSession()
        let host = try makeHost()
        session.start(initialInput: userInput()) {
            CodexTurnRunner(
                client: self.makeClient(),
                model: "m",
                tools: CodexToolHost.definitions,
                maxModelRequests: 3,
                executeTool: { _ in
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                    return "never"
                }
            )
        }

        let running = await waitUntil { !session.activity.isEmpty }
        XCTAssertTrue(running)
        session.interrupt()

        let interrupted = await waitUntil {
            if case .interrupted = session.phase { return true }
            return false
        }
        XCTAssertTrue(interrupted)

        // 已完成观察保留（partial）
        guard case .interrupted(let partial) = session.phase else {
            return XCTFail("应为 interrupted")
        }
        XCTAssertEqual(partial.text, "已完成的观察。")
        XCTAssertEqual(partial.responseIDs, ["resp_1"])
        XCTAssertEqual(partial.usage?.inputTokens, 77)

        // displayState 中断分支（无 pending 审批时）
        if case .interrupted(let shown) = session.displayState() {
            XCTAssertEqual(shown.text, "已完成的观察。")
        } else {
            XCTFail("应为 .interrupted，实际 \(session.displayState())")
        }

        // 恢复：acknowledge → idle（可重新发起）
        session.acknowledgeInterrupt()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.displayState(), .idle)
        _ = host
    }

    // MARK: 场景5：usage 与错误

    func testUsageAndErrorScenario() async throws {
        // usage：完成态带 turn 汇总
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": "好。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(200, 60)]],
            ])),
        ]
        let session = CodexLoopSession()
        session.start(initialInput: userInput()) {
            CodexTurnRunner(client: self.makeClient(), model: "m", tools: [], maxModelRequests: 3, executeTool: { _ in "" })
        }
        let finished = await waitUntil {
            if case .completed = session.phase { return true }
            return false
        }
        XCTAssertTrue(finished)
        XCTAssertEqual(session.lastRequestUsage?.inputTokens, 200)
        XCTAssertEqual(session.lastRequestUsage?.totalTokens, 260)
        XCTAssertEqual(session.displayState(), session.displayState(), "稳定态可重复求值")

        // 错误：maxModelRequests 超限 → failed 分支
        ResponsesStubURLProtocol.reset()
        let forever = sse([
            ["type": "response.created", "response": ["id": "resp_x"]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_1",
                "name": "read_file", "arguments": "{}", "call_id": "call_1",
            ]],
            ["type": "response.completed", "response": ["id": "resp_x", "usage": usage(1, 1)]],
        ])
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: forever)]
        let errorSession = CodexLoopSession()
        errorSession.start(initialInput: userInput()) {
            CodexTurnRunner(client: self.makeClient(), model: "m", tools: [CodexToolDefinition(name: "read_file")], maxModelRequests: 2, executeTool: { _ in "ok" })
        }
        let failed = await waitUntil {
            if case .failed = errorSession.phase { return true }
            return false
        }
        XCTAssertTrue(failed, "超限应进入 failed")
        if case .failed(let message) = errorSession.displayState() {
            XCTAssertTrue(message.contains("最多 2 次"), message)
        } else {
            XCTFail("应为 .failed，实际 \(errorSession.displayState())")
        }
    }

    // MARK: rollout 落盘（会话层接线）

    func testSessionRecordsPromptAndLifecycleToRollout() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": "完成。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(5, 5)]],
            ])),
        ]
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-loop-rollout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try CodexThreadStore(directory: dir)
        let session = CodexLoopSession(threadID: "loop-1", threadStore: store)
        session.start(initialInput: userInput()) {
            CodexTurnRunner(client: self.makeClient(), model: "m", tools: [], maxModelRequests: 3, executeTool: { _ in "" })
        }
        let finished = await waitUntil {
            if case .completed = session.phase { return true }
            return false
        }
        XCTAssertTrue(finished)

        let prompts = try store.userPrompts(threadID: "loop-1")
        XCTAssertEqual(prompts, ["开始"])
        let events = try store.events(threadID: "loop-1")
        XCTAssertEqual(events.first, .threadStarted(threadID: "loop-1"))
        XCTAssertTrue(events.contains(.turnStarted))
        guard case .turnCompleted = events.last else {
            return XCTFail("末事件应为 turn.completed：\(events)")
        }
    }
}
