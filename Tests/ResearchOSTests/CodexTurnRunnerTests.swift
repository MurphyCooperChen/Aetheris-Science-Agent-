import XCTest
@testable import ResearchOS

/// TR-3.1：端到端合成测试断言完整事件序列（含两轮工具往返）与 usage 数值。
/// 合成 Responses 剧本经 ResponsesStubURLProtocol 提供（与 Task 2 共用桩）。
@MainActor
final class CodexTurnRunnerTests: XCTestCase {
    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        super.tearDown()
    }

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

    private func jsonLine(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func usage(_ input: Int, _ output: Int) -> [String: Any] {
        [
            "input_tokens": input,
            "output_tokens": output,
            "total_tokens": input + output,
            "input_tokens_details": ["cached_tokens": 1],
            "output_tokens_details": ["reasoning_tokens": 2]
        ]
    }

    private let functionCallItem: [String: Any] = [
        "type": "function_call",
        "status": "completed",
        "id": "fc_1",
        "name": "read_file",
        "arguments": #"{"path":"a.txt"}"#,
        "call_id": "call_1"
    ]

    private func makeRunner(
        executeTool: @escaping @MainActor (CodexToolCall) async throws -> String
    ) -> CodexTurnRunner {
        CodexTurnRunner(
            client: makeClient(),
            model: "gpt-5.1-codex",
            tools: [CodexToolDefinition(name: "read_file", description: "读文件")],
            maxModelRequests: 5,
            executeTool: executeTool
        )
    }

    private func userInput() -> [CodexResponseInputItem] {
        [.message(CodexInputMessage(
            role: "user",
            content: [CodexInputContent(type: "input_text", text: "读取 a.txt")]
        ))]
    }

    func testTwoRoundToolScriptProducesCompleteEventSequenceAndUsage() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            // 第一次模型请求：发起工具调用
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_text.delta", "delta": "先读文件。"],
                ["type": "response.output_item.done", "item": functionCallItem],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(100, 20)]]
            ])),
            // 第二次模型请求：基于工具结果收尾
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "文件内容是 alpha marker。"]]
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(150, 30)]]
            ]))
        ]

        var executed: [CodexToolCall] = []
        let runner = makeRunner { call in
            executed.append(call)
            return "alpha marker"
        }

        var events: [CodexTurnEvent] = []
        let result = try await runner.run(initialInput: userInput()) { events.append($0) }

        // 事件序列：模型流(created/delta/itemDone/completed) → 工具开始/结束 → 第二轮模型流 → 收尾
        let kinds = events.map { event -> String in
            switch event {
            case .model(.created): return "created"
            case .model(.outputTextDelta(let delta)): return "delta:\(delta)"
            case .model(.outputItemDone): return "itemDone"
            case .model(.completed): return "completed"
            case .model(let other): return "other:\(other)"
            case .toolStarted(let call): return "toolStarted:\(call.name)"
            case .toolCompleted(let call, let output): return "toolCompleted:\(call.name):\(output)"
            case .compactionApplied: return "compactionApplied"
            case .compactionFailed: return "compactionFailed"
            }
        }
        XCTAssertEqual(kinds, [
            "created",
            "delta:先读文件。",
            "itemDone",
            "completed",
            "toolStarted:read_file",
            "toolCompleted:read_file:alpha marker",
            "created",
            "itemDone",
            "completed"
        ])

        XCTAssertEqual(executed.count, 1)
        XCTAssertEqual(executed.first?.name, "read_file")
        XCTAssertEqual(executed.first?.arguments, #"{"path":"a.txt"}"#)
        XCTAssertEqual(executed.first?.callID, "call_1")

        XCTAssertEqual(result.text, "文件内容是 alpha marker。")
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertEqual(result.modelRequestCount, 2)
        XCTAssertEqual(result.responseIDs, ["resp_1", "resp_2"])
        // usage 跨两次模型请求合计
        XCTAssertEqual(result.usage?.inputTokens, 250)
        XCTAssertEqual(result.usage?.outputTokens, 50)
        XCTAssertEqual(result.usage?.totalTokens, 300)
        XCTAssertEqual(result.usage?.cachedTokens, 2)
        XCTAssertEqual(result.usage?.reasoningTokens, 4)

        // 第二次请求体应回填 function_call + function_call_output
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 2)
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        let types = secondRequest.input.map(\.type)
        XCTAssertEqual(types, ["message", "function_call", "function_call_output"])
        guard case .functionCallOutput(let output) = secondRequest.input.last else {
            return XCTFail("末项应回填 function_call_output：\(secondRequest.input)")
        }
        XCTAssertEqual(output.callID, "call_1")
        XCTAssertEqual(output.output.first?.text, "alpha marker")
    }

    func testToolExecutorErrorIsFedBackInsteadOfAbortingTurn() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": functionCallItem],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(10, 5)]]
            ])),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "工具失败了，我说明情况。"]]
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(10, 5)]]
            ]))
        ]

        let runner = makeRunner { _ in
            throw AgentSubagentRunnerError.executionFailed("模拟工具故障")
        }

        var events: [CodexTurnEvent] = []
        let result = try await runner.run(initialInput: userInput()) { events.append($0) }

        XCTAssertEqual(result.text, "工具失败了，我说明情况。")
        XCTAssertEqual(result.toolCallCount, 1)
        guard case .toolCompleted(_, let output) = events.last(where: {
            if case .toolCompleted = $0 { return true }
            return false
        }) else {
            return XCTFail("应有 toolCompleted 事件")
        }
        XCTAssertTrue(output.contains("工具执行失败"), output)
        XCTAssertTrue(output.contains("模拟工具故障"), output)

        // 第二轮回填的是失败文本
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        guard case .functionCallOutput(let fill) = secondRequest.input.last else {
            return XCTFail("应回填失败输出")
        }
        XCTAssertTrue((fill.output.first?.text ?? "").contains("工具执行失败"))
    }

    func testMaxModelRequestsExceededThrows() async throws {
        ResponsesStubURLProtocol.reset()
        // 每次请求都发起工具调用，永远不收尾
        let foreverCall = sse([
            ["type": "response.created", "response": ["id": "resp_x"]],
            ["type": "response.output_item.done", "item": functionCallItem],
            ["type": "response.completed", "response": ["id": "resp_x", "usage": usage(1, 1)]]
        ])
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: foreverCall)]

        let runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 2,
            executeTool: { _ in "ok" }
        )

        do {
            _ = try await runner.run(initialInput: userInput()) { _ in }
            XCTFail("应达到上限抛错")
        } catch let error as CodexTurnError {
            XCTAssertEqual(error, .maxModelRequestsExceeded(2))
        }
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 2)
    }
}
