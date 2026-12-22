import XCTest
@testable import ResearchOS

@MainActor
private final class FakeAgentModelClient: AgentModelClient {
    var turns: [ModelTurn]
    var delayNanoseconds: UInt64?
    private(set) var requests: [(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition]
    )] = []
    private var turnIndex = 0
    var onRequest: ((Int) -> Void)?
    var delayedRequests: Set<Int>?
    var requestErrors: [Int: Error] = [:]
    var onInjectedCancellation: (() -> Void)?

    init(turns: [ModelTurn] = [], delayNanoseconds: UInt64? = nil) {
        self.turns = turns
        self.delayNanoseconds = delayNanoseconds
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        requests.append((systemPrompt, messages, tools))
        onRequest?(requests.count)
        if let injectedError = requestErrors[requests.count] {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            onInjectedCancellation?()
            throw injectedError
        }
        let shouldDelay = delayedRequests.map { $0.contains(requests.count) } ?? (delayNanoseconds != nil)
        if shouldDelay, let delayNanoseconds {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        guard turnIndex < turns.count else {
            throw AgentModelError.invalidResponse("测试没有更多 fake turn")
        }
        defer { turnIndex += 1 }
        return turns[turnIndex]
    }
}

private actor SubagentTimeoutTrigger {
    var action: (() -> Void)?

    func set(_ action: @escaping () -> Void) {
        self.action = action
    }

    func fire() async {
        action?()
    }
}

@MainActor
final class AgentSubagentRunnerTests: XCTestCase {
    func testFiltersToolsAndParsesBoundedSuccessfulSummary() async {
        let longSummary = String(repeating: "摘", count: 700)
        let finalText = jsonText([
            "summary_md": longSummary,
            "findings": [["claim": "存在只读证据", "source": "Notes/A.md"]],
            "artifacts": ["Artifacts/report.md"],
            "status": "ok"
        ])
        let client = FakeAgentModelClient(turns: [
            ModelTurn(
                text: "",
                toolCalls: [ModelWireToolCall(id: "call-1", name: "read_file", argumentsJSON: "{\"path\":\"Notes/A.md\"}")]
            ),
            ModelTurn(text: finalText, toolCalls: [])
        ])
        var executedCalls: [String] = []
        let request = makeRequest(maxTurns: 4, maxToolCalls: 3)
        let runner = AgentSubagentRunner()

        let result = await runner.run(request: request, client: client, tools: [
            tool("read_file"), tool("write_file")
        ]) { call in
            executedCalls.append(call.name)
            return "文件内容"
        }

        XCTAssertEqual(result.status, .ok)
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertEqual(result.summaryMarkdown.count, 500)
        XCTAssertEqual(result.findings.first?.source, "Notes/A.md")
        XCTAssertEqual(result.artifactPaths, ["Artifacts/report.md"])
        XCTAssertEqual(executedCalls, ["read_file"])
        XCTAssertEqual(client.requests.count, 2)
        XCTAssertEqual(client.requests[0].tools.map(\.name), ["read_file"])
        XCTAssertEqual(client.requests[0].systemPrompt, request.role.systemPrompt)
        XCTAssertEqual(client.requests[0].messages.count, 1)
        XCTAssertEqual(client.requests[0].messages[0].role, "user")
        let initial = client.requests[0].messages[0].content ?? ""
        XCTAssertTrue(initial.contains("独立目标"))
        XCTAssertTrue(initial.contains("仅使用这段摘要"))
        XCTAssertFalse(initial.contains("父会话秘密"))
        XCTAssertEqual(client.requests[1].messages.map(\.role), ["user", "assistant", "tool"])
        XCTAssertEqual(client.requests[1].messages.last?.toolCallID, "call-1")
        XCTAssertEqual(client.requests[1].messages.last?.content, "文件内容")
    }

    func testStopsAtToolBudgetWithoutExecutingExcessCall() async {
        let client = FakeAgentModelClient(turns: [
            ModelTurn(text: "", toolCalls: [
                ModelWireToolCall(id: "call-1", name: "read_file", argumentsJSON: "{}"),
                ModelWireToolCall(id: "call-2", name: "glob", argumentsJSON: "{}")
            ])
        ])
        var executedCalls: [String] = []
        let request = makeRequest(maxTurns: 4, maxToolCalls: 1)

        let result = await AgentSubagentRunner().run(
            request: request,
            client: client,
            tools: [tool("read_file"), tool("glob")]
        ) { call in
            executedCalls.append(call.id)
            return "ok"
        }

        XCTAssertEqual(result.status, .partial)
        XCTAssertEqual(result.stopReason, "budget_exceeded")
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertEqual(executedCalls, ["call-1"])
        XCTAssertEqual(client.requests.count, 1)
        XCTAssertNotNil(result.errorMessage)
    }

    func testToolBudgetReturnsPartialWithCompletedObservationsAndStopReason() async {
        let client = FakeAgentModelClient(turns: [
            ModelTurn(text: "", toolCalls: [
                ModelWireToolCall(id: "call-1", name: "read_file", argumentsJSON: "{}")
            ]),
            ModelTurn(text: "", toolCalls: [
                ModelWireToolCall(id: "call-2", name: "glob", argumentsJSON: "{}")
            ])
        ])
        let request = makeRequest(maxTurns: 4, maxToolCalls: 1)
        let result = await AgentSubagentRunner().run(
            request: request, client: client,
            tools: [tool("read_file"), tool("glob")]
        ) { call in
            "已观察到文件 \(call.id)"
        }

        XCTAssertEqual(result.status, .partial)
        XCTAssertEqual(result.stopReason, "budget_exceeded")
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertTrue(result.summaryMarkdown.contains("已观察到文件 call-1"), result.summaryMarkdown)
        XCTAssertTrue(result.summaryMarkdown.contains("不是最终结论"))
        XCTAssertNotNil(result.errorMessage)
        XCTAssertTrue(result.parentMessage().count < 4_500)
    }

    func testTimeoutWhileWaitingForNextModelTurnKeepsObservationAfterCancellationError() async {
        await assertTimeoutKeepsObservation(error: CancellationError())
    }

    func testTimeoutWhileWaitingForNextModelTurnKeepsObservationAfterURLErrorCancelled() async {
        await assertTimeoutKeepsObservation(error: URLError(.cancelled))
    }

    func testTimeoutWhileWaitingForNextModelTurnKeepsObservationAfterModelCancelled() async {
        await assertTimeoutKeepsObservation(error: AgentModelError.cancelled)
    }

    func testUserCancellationWithURLErrorCancelledDoesNotBecomeTimeoutPartial() async {
        await assertUserCancellation(error: URLError(.cancelled))
    }

    func testUserCancellationWithModelCancelledDoesNotBecomeTimeoutPartial() async {
        await assertUserCancellation(error: AgentModelError.cancelled)
    }

    func testUserCancellationBeforeDeadlineWithDelayedRecoveryStaysCancelledForCancellationError() async {
        await assertUserCancellationBeforeDeadlineWithDelayedRecovery(error: CancellationError())
    }

    func testUserCancellationBeforeDeadlineWithDelayedRecoveryStaysCancelledForURLError() async {
        await assertUserCancellationBeforeDeadlineWithDelayedRecovery(error: URLError(.cancelled))
    }

    func testUserCancellationBeforeDeadlineWithDelayedRecoveryStaysCancelledForModelError() async {
        await assertUserCancellationBeforeDeadlineWithDelayedRecovery(error: AgentModelError.cancelled)
    }

    func testDeadlineCheckAfterDeadlineWithoutTaskCancellationReturnsPartial() async {
        let client = FakeAgentModelClient(turns: [ModelTurn(text: "{}", toolCalls: [])])
        let start = Date()
        var deadlinePassed = false
        client.onRequest = { _ in deadlinePassed = true }
        let runner = AgentSubagentRunner(now: {
            deadlinePassed ? start.addingTimeInterval(3600) : start
        })
        let result = await runner.run(
            request: makeRequest(maxTurns: 4, maxToolCalls: 3),
            client: client,
            tools: [tool("read_file")]
        ) { _ in "未执行" }

        XCTAssertEqual(result.status, .partial)
        XCTAssertEqual(result.stopReason, "timedOut")
        XCTAssertTrue(result.summaryMarkdown.contains("没有已完成的工具观察"))
    }

    private func assertTimeoutKeepsObservation(error: Error) async {
        let client = makeObservationThenFailingSecondTurn(error: error)
        let secondTurnStarted = XCTestExpectation(description: "第二轮模型请求已开始")
        client.onRequest = { count in
            if count == 2 { secondTurnStarted.fulfill() }
        }
        let trigger = SubagentTimeoutTrigger()
        var timedOut = false
        let start = Date()
        let runner = AgentSubagentRunner(
            scheduleTimeout: { _, action in
                Task { await trigger.set {
                    timedOut = true
                    action()
                } }
                return Task {}
            },
            now: { timedOut ? start.addingTimeInterval(3600) : start }
        )
        let request = makeRequest(maxTurns: 4, maxToolCalls: 3)
        let task = Task { @MainActor in
            await runner.run(request: request, client: client, tools: [tool("read_file")]) { _ in
                "超时前已读取的观察"
            }
        }
        await fulfillment(of: [secondTurnStarted], timeout: 2)
        for _ in 0..<100 {
            let installed = await trigger.action != nil
            if installed { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        await trigger.fire()
        let result = await task.value

        XCTAssertEqual(result.status, .partial)
        XCTAssertEqual(result.stopReason, "timedOut")
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertTrue(result.summaryMarkdown.contains("超时前已读取的观察"), result.summaryMarkdown)
        XCTAssertTrue(result.summaryMarkdown.contains("不是最终结论"), result.summaryMarkdown)
    }

    private func assertUserCancellation(error: Error) async {
        let client = makeObservationThenFailingSecondTurn(error: error)
        let secondTurnStarted = XCTestExpectation(description: "第二轮模型请求已开始")
        client.onRequest = { count in
            if count == 2 { secondTurnStarted.fulfill() }
        }
        let start = Date()
        let runner = AgentSubagentRunner(now: { start })
        let task = Task { @MainActor in
            await runner.run(
                request: makeRequest(maxTurns: 4, maxToolCalls: 3),
                client: client,
                tools: [tool("read_file")]
            ) { _ in "用户取消前已读取的观察" }
        }
        await fulfillment(of: [secondTurnStarted], timeout: 2)
        task.cancel()
        let result = await task.value

        XCTAssertEqual(result.status, .cancelled)
        XCTAssertNil(result.stopReason)
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertFalse(result.summaryMarkdown.contains("不是最终结论"), result.summaryMarkdown)
        XCTAssertFalse(result.summaryMarkdown.contains("用户取消前已读取的观察"), result.summaryMarkdown)
    }

    private func assertUserCancellationBeforeDeadlineWithDelayedRecovery(error: Error) async {
        let client = makeObservationThenFailingSecondTurn(error: error)
        let secondTurnStarted = XCTestExpectation(description: "第二轮模型请求已开始")
        client.onRequest = { count in
            if count == 2 { secondTurnStarted.fulfill() }
        }
        let start = Date()
        var recoveryPassedDeadline = false
        client.onInjectedCancellation = { recoveryPassedDeadline = true }
        let runner = AgentSubagentRunner(now: {
            recoveryPassedDeadline ? start.addingTimeInterval(3600) : start
        })
        let task = Task { @MainActor in
            await runner.run(
                request: makeRequest(maxTurns: 4, maxToolCalls: 3),
                client: client,
                tools: [tool("read_file")]
            ) { _ in "用户取消前已读取的观察" }
        }
        await fulfillment(of: [secondTurnStarted], timeout: 2)
        task.cancel()
        let result = await task.value

        XCTAssertTrue(recoveryPassedDeadline)
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertNil(result.stopReason)
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertFalse(result.summaryMarkdown.contains("不是最终结论"), result.summaryMarkdown)
    }

    private func makeObservationThenFailingSecondTurn(error: Error) -> FakeAgentModelClient {
        let client = FakeAgentModelClient(turns: [
            ModelTurn(text: "", toolCalls: [
                ModelWireToolCall(id: "call-before-cancel", name: "read_file", argumentsJSON: "{}")
            ]),
            ModelTurn(text: "不应返回", toolCalls: [])
        ])
        client.requestErrors = [2: error]
        return client
    }

    func testRejectsDisallowedToolBeforeExecution() async {
        let client = FakeAgentModelClient(turns: [
            ModelTurn(
                text: "",
                toolCalls: [ModelWireToolCall(id: "call-write", name: "write_file", argumentsJSON: "{}")]
            )
        ])
        var didExecute = false
        let request = makeRequest()

        let result = await AgentSubagentRunner().run(
            request: request,
            client: client,
            tools: [tool("read_file"), tool("write_file")]
        ) { _ in
            didExecute = true
            return "不应执行"
        }

        XCTAssertEqual(result.status, .denied)
        XCTAssertFalse(didExecute)
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertTrue(result.errorMessage?.contains("write_file") == true)
        XCTAssertEqual(client.requests.count, 1)
    }

    func testTaskCancellationReturnsCancelled() async {
        let client = FakeAgentModelClient(delayNanoseconds: 30_000_000_000)
        let request = makeRequest()
        let task = Task { @MainActor in
            await AgentSubagentRunner().run(
                request: request,
                client: client,
                tools: [tool("read_file")]
            ) { _ in "未执行" }
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let result = await task.value

        XCTAssertEqual(result.status, .cancelled)
        XCTAssertNotNil(result.errorMessage)
    }

    private func makeRequest(
        maxTurns: Int = 4,
        maxToolCalls: Int = 3
    ) -> AgentSubagentRequest {
        AgentSubagentRequest(
            role: .fileExplorer,
            objective: "独立目标",
            contextDigest: "仅使用这段摘要",
            deliverableFormat: "摘要与证据",
            budget: AgentSubagentBudget(
                maxTurns: maxTurns,
                maxToolCalls: maxToolCalls,
                timeoutSeconds: 5,
                maxSummaryCharacters: 500
            ),
            explicitlyRequested: true
        )
    }

    private func tool(_ name: String) -> ModelToolDefinition {
        ModelToolDefinition(name: name, description: name, parametersJSON: "{\"type\":\"object\"}")
    }

    private func jsonText(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            fatalError("无法构造测试 JSON")
        }
        return text
    }
}
