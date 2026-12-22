import XCTest
@testable import ResearchOS

/// TR-1.1：事件与请求类型对固定 Codex 真实 JSON 形态编解码往返一致；
/// 旧 JSON（缺省字段）可解码；未知类型无损保留。
/// fixture 形态锚定 .build/codex-spike/evidence/s3-synthetic-*.json 的
/// stdout JSONL 与请求体（内联以保持测试自包含）。
final class CodexProtocolTests: XCTestCase {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private func decodeEvent(_ line: String) throws -> CodexEvent {
        try JSONDecoder().decode(CodexEvent.self, from: Data(line.utf8))
    }

    private func assertRoundTrip(_ line: String, file: StaticString = #filePath, sourceLine: UInt = #line) throws -> CodexEvent {
        let first = try decodeEvent(line)
        let encoded = try encoder.encode(first)
        let second = try JSONDecoder().decode(CodexEvent.self, from: encoded)
        XCTAssertEqual(first, second, "事件往返不一致：\(line)", file: file, line: sourceLine)
        return first
    }

    // MARK: - 真实事件往返

    func testRealThreadAndTurnEventsRoundTrip() throws {
        let thread = try assertRoundTrip(
            #"{"type": "thread.started", "thread_id": "01a2778e-4cc1-77d1-92dc-f0fe746d796f"}"#
        )
        XCTAssertEqual(thread, .threadStarted(threadID: "01a2778e-4cc1-77d1-92dc-f0fe746d796f"))

        let turnStarted = try assertRoundTrip(#"{"type": "turn.started"}"#)
        XCTAssertEqual(turnStarted, .turnStarted)

        let completed = try assertRoundTrip(
            #"{"type": "turn.completed", "usage": {"input_tokens": 200, "cached_input_tokens": 0, "cache_write_input_tokens": 0, "output_tokens": 40, "reasoning_output_tokens": 0}}"#
        )
        guard case .turnCompleted(let usage) = completed else {
            return XCTFail("应为 turn.completed：\(completed)")
        }
        XCTAssertEqual(usage.inputTokens, 200)
        XCTAssertEqual(usage.outputTokens, 40)
        XCTAssertEqual(usage.reasoningOutputTokens, 0)
    }

    func testRealItemEventsRoundTrip() throws {
        let mcpStarted = try assertRoundTrip(
            #"{"type": "item.started", "item": {"id": "item_1", "type": "mcp_tool_call", "server": "aetheris_research", "tool": "aetheris_read_file", "arguments": {"path": "../outside.txt"}, "result": null, "error": null, "status": "in_progress"}}"#
        )
        guard case .itemStarted(.mcpToolCall(let id, let call)) = mcpStarted else {
            return XCTFail("应为 mcp_tool_call item.started：\(mcpStarted)")
        }
        XCTAssertEqual(id, "item_1")
        XCTAssertEqual(call.server, "aetheris_research")
        XCTAssertEqual(call.argumentObject["path"]?.stringValue, "../outside.txt")
        XCTAssertEqual(call.status, .inProgress)

        let errorMessage = try assertRoundTrip(
            #"{"type": "item.completed", "item": {"id": "item_0", "type": "error", "message": "Model metadata for `synthetic-error` not found."}}"#
        )
        guard case .itemCompleted(.error(let id, let message)) = errorMessage else {
            return XCTFail("应为 error item：\(errorMessage)")
        }
        XCTAssertEqual(id, "item_0")
        XCTAssertTrue(message.contains("synthetic-error"))

        let agentMessage = try assertRoundTrip(
            #"{"type": "item.completed", "item": {"id": "item_2", "type": "agent_message", "text": "AETHERIS_MCP_CALL_DONE"}}"#
        )
        guard case .itemCompleted(.agentMessage(let id, let text, let phase)) = agentMessage else {
            return XCTFail("应为 agent_message item：\(agentMessage)")
        }
        XCTAssertEqual(id, "item_2")
        XCTAssertEqual(text, "AETHERIS_MCP_CALL_DONE")
        XCTAssertNil(phase)
    }

    func testMCPToolCallCompletedWithResultRoundTrip() throws {
        let line = #"{"type": "item.completed", "item": {"id": "item_3", "type": "mcp_tool_call", "server": "aetheris_research", "tool": "aetheris_read_file", "arguments": {"path": "notes.txt"}, "result": {"content": [{"type": "text", "text": "alpha marker"}]}, "error": null, "status": "completed"}}"#
        let event = try assertRoundTrip(line)
        guard case .itemCompleted(.mcpToolCall(_, let call)) = event else {
            return XCTFail("应为完成态 mcp_tool_call：\(event)")
        }
        XCTAssertEqual(call.status, .completed)
        let text = call.result?.objectValue?["content"]?.arrayValue?.first?
            .objectValue?["text"]?.stringValue
        XCTAssertEqual(text, "alpha marker")
    }

    // MARK: - 源码定义的新 item 形态（codex-rs/exec/src/exec_events.rs）

    func testCommandExecutionFileChangeAndReasoningRoundTrip() throws {
        // CommandExecutionItem: {command, aggregated_output, exit_code, status}
        let commandLine = #"{"type": "item.completed", "item": {"id": "item_5", "type": "command_execution", "command": "ls -la", "aggregated_output": "file.txt\n", "exit_code": 0, "status": "completed"}}"#
        let commandEvent = try assertRoundTrip(commandLine)
        guard case .itemCompleted(.commandExecution(let id, let command, let output, let exitCode, let status)) = commandEvent else {
            return XCTFail("应为 command_execution：\(commandEvent)")
        }
        XCTAssertEqual(id, "item_5")
        XCTAssertEqual(command, "ls -la")
        XCTAssertEqual(output, "file.txt\n")
        XCTAssertEqual(exitCode, 0)
        XCTAssertEqual(status, .completed)

        // 进行中的命令：exit_code 为 null。
        let runningLine = #"{"type": "item.started", "item": {"id": "item_6", "type": "command_execution", "command": "npm run dev", "aggregated_output": "", "exit_code": null, "status": "in_progress"}}"#
        let runningEvent = try assertRoundTrip(runningLine)
        guard case .itemStarted(.commandExecution(_, _, _, let exitCode, let status)) = runningEvent else {
            return XCTFail("应为进行中 command_execution：\(runningEvent)")
        }
        XCTAssertNil(exitCode)
        XCTAssertEqual(status, .inProgress)

        // 审批拒绝的命令状态 declined。
        let declinedLine = #"{"type": "item.completed", "item": {"id": "item_7", "type": "command_execution", "command": "rm -rf /tmp/x", "aggregated_output": "", "exit_code": null, "status": "declined"}}"#
        let declinedEvent = try assertRoundTrip(declinedLine)
        guard case .itemCompleted(.commandExecution(_, _, _, _, let status)) = declinedEvent else {
            return XCTFail("应为 declined command_execution：\(declinedEvent)")
        }
        XCTAssertEqual(status, .declined)

        // FileChangeItem: {changes:[{path,kind}], status}
        let fileLine = #"{"type": "item.completed", "item": {"id": "item_8", "type": "file_change", "changes": [{"path": "src/main.swift", "kind": "update"}, {"path": "src/new.swift", "kind": "add"}, {"path": "old.swift", "kind": "delete"}], "status": "completed"}}"#
        let fileEvent = try assertRoundTrip(fileLine)
        guard case .itemCompleted(.fileChange(let id, let changes, let status)) = fileEvent else {
            return XCTFail("应为 file_change：\(fileEvent)")
        }
        XCTAssertEqual(id, "item_8")
        XCTAssertEqual(changes.count, 3)
        XCTAssertEqual(changes[0], CodexFileChange(path: "src/main.swift", kind: .update))
        XCTAssertEqual(changes[1].kind, .add)
        XCTAssertEqual(changes[2].kind, .delete)
        XCTAssertEqual(status, .completed)

        // ReasoningItem: {text}
        let reasoningLine = #"{"type": "item.updated", "item": {"id": "item_9", "type": "reasoning", "text": "用户想要一个补丁"}}"#
        let reasoningEvent = try assertRoundTrip(reasoningLine)
        guard case .itemUpdated(.reasoning(let id, let text)) = reasoningEvent else {
            return XCTFail("应为 item.updated reasoning：\(reasoningEvent)")
        }
        XCTAssertEqual(id, "item_9")
        XCTAssertEqual(text, "用户想要一个补丁")
    }

    func testAgentMessageWithPhasePreserved() throws {
        let line = #"{"type": "item.completed", "item": {"id": "item_10", "type": "agent_message", "text": "完成", "phase": "final"}}"#
        let event = try assertRoundTrip(line)
        guard case .itemCompleted(.agentMessage(let id, let text, let phase)) = event else {
            return XCTFail("应为带 phase 的 agent_message：\(event)")
        }
        XCTAssertEqual(id, "item_10")
        XCTAssertEqual(text, "完成")
        XCTAssertEqual(phase, "final")
    }

    func testUnknownCollabItemKeepsAllFields() throws {
        // collab_tool_call 属本轮延后能力，必须原样保留（不丢字段）。
        let line = #"{"type": "item.completed", "item": {"id": "item_11", "type": "collab_tool_call", "tool": "spawn_agent", "sender_thread_id": "t-1", "receiver_thread_ids": ["t-2"], "prompt": null, "agents_states": {"t-2": {"status": "running", "message": null}}, "status": "in_progress"}}"#
        let event = try assertRoundTrip(line)
        guard case .itemCompleted(.unknown(let type, let payload)) = event else {
            return XCTFail("collab_tool_call 应走 unknown 保真：\(event)")
        }
        XCTAssertEqual(type, "collab_tool_call")
        XCTAssertEqual(payload["tool"]?.stringValue, "spawn_agent")
        XCTAssertEqual(payload["receiver_thread_ids"]?.arrayValue?.first?.stringValue, "t-2")
        XCTAssertEqual(payload["agents_states"]?.objectValue?["t-2"]?.objectValue?["status"]?.stringValue, "running")
    }

    func testFailureAndErrorEventsRoundTrip() throws {
        let failed = try assertRoundTrip(
            #"{"type": "turn.failed", "error": {"message": "We’re currently experiencing high demand, which may cause temporary errors."}}"#
        )
        guard case .turnFailed(let message) = failed else {
            return XCTFail("应为 turn.failed：\(failed)")
        }
        XCTAssertTrue(message.contains("high demand"))

        let errorEvent = try assertRoundTrip(
            #"{"type": "error", "message": "We’re currently experiencing high demand, which may cause temporary errors."}"#
        )
        guard case .error(let message) = errorEvent else {
            return XCTFail("应为 error 事件：\(errorEvent)")
        }
        XCTAssertTrue(message.contains("high demand"))
    }

    // MARK: - 旧 JSON / 未知类型兼容（NFR-1）

    func testLegacyUsageMissingFieldsDecodesWithDefaults() throws {
        let event = try decodeEvent(
            #"{"type": "turn.completed", "usage": {"input_tokens": 42}}"#
        )
        guard case .turnCompleted(let usage) = event else {
            return XCTFail("应为 turn.completed：\(event)")
        }
        XCTAssertEqual(usage.inputTokens, 42)
        XCTAssertEqual(usage.outputTokens, 0)
        XCTAssertEqual(usage.cachedInputTokens, 0)
    }

    func testUnknownEventAndItemTypePreservePayload() throws {
        let unknownEventLine = #"{"type": "thread.renamed", "thread_id": "t-1", "name": "新线程"}"#
        let unknown = try assertRoundTrip(unknownEventLine)
        guard case .unknown(let type, let payload) = unknown else {
            return XCTFail("未知事件应保留 payload：\(unknown)")
        }
        XCTAssertEqual(type, "thread.renamed")
        XCTAssertEqual(payload["thread_id"]?.stringValue, "t-1")
        XCTAssertEqual(payload["name"]?.stringValue, "新线程")

        let unknownItemLine = #"{"type": "item.completed", "item": {"id": "item_9", "type": "image_view", "path": "/tmp/a.png"}}"#
        let itemEvent = try assertRoundTrip(unknownItemLine)
        guard case .itemCompleted(.unknown(let itemType, let itemPayload)) = itemEvent else {
            return XCTFail("未知 item 类型应保留 payload：\(itemEvent)")
        }
        XCTAssertEqual(itemType, "image_view")
        XCTAssertEqual(itemPayload["id"]?.stringValue, "item_9")
        XCTAssertEqual(itemPayload["path"]?.stringValue, "/tmp/a.png")
    }

    // MARK: - Responses 请求体往返

    private func makeRealShapedRequest() -> CodexResponsesRequest {
        // 键集合与 read3 真实请求体一致；内容缩写以保持 fixture 自包含。
        CodexResponsesRequest(
            model: "synthetic-read3",
            stream: true,
            input: [
                .message(CodexInputMessage(
                    role: "developer",
                    content: [CodexInputContent(type: "input_text", text: "You are a coding agent running in the Codex CLI.")]
                )),
                .message(CodexInputMessage(
                    role: "user",
                    content: [CodexInputContent(type: "input_text", text: "Call the available Aetheris read_file tool exactly once for notes.txt.")]
                )),
                .functionCall(CodexFunctionCallInput(
                    status: "completed",
                    id: "fc_1",
                    name: "aetheris_read_file",
                    namespace: "mcp__aetheris_research",
                    arguments: #"{"path":"notes.txt","start_line":1,"max_lines":20}"#,
                    callID: "call_1"
                )),
                .functionCallOutput(CodexFunctionCallOutput(
                    id: "fco_1",
                    callID: "call_1",
                    output: [CodexInputContent(type: "input_text", text: "alpha marker")]
                ))
            ],
            tools: [
                CodexToolDefinition(
                    name: "exec_command",
                    description: "Runs a command in a PTY, returning output or a session ID for ongoing interaction.",
                    strict: false,
                    parameters: .object([
                        "type": .string("object"),
                        "properties": .object(["cmd": .object(["type": .string("string")])]),
                        "required": .array([.string("cmd")])
                    ])
                )
            ],
            toolChoice: .string("auto"),
            parallelToolCalls: true,
            reasoning: .object(["effort": .string("medium")]),
            store: false,
            include: .array([.string("reasoning.encrypted_content")]),
            promptCacheKey: .string("aetheris-thread-1"),
            clientMetadata: .object(["user_id": .string("user-1")])
        )
    }

    func testResponsesRequestRoundTripPreservesAllKeys() throws {
        let request = makeRealShapedRequest()
        let encoded = try encoder.encode(request)
        let decoded = try JSONDecoder().decode(CodexResponsesRequest.self, from: encoded)
        XCTAssertEqual(decoded, request)

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        let expectedKeys: Set<String> = [
            "model", "stream", "input", "tools", "tool_choice", "parallel_tool_calls",
            "reasoning", "store", "include", "prompt_cache_key", "client_metadata"
        ]
        XCTAssertEqual(Set(object.keys), expectedKeys)

        let input = try XCTUnwrap(object["input"] as? [[String: Any]])
        XCTAssertEqual(input.count, 4)
        XCTAssertEqual(input[2]["type"] as? String, "function_call")
        XCTAssertEqual(input[2]["namespace"] as? String, "mcp__aetheris_research")
        XCTAssertEqual(input[3]["type"] as? String, "function_call_output")
        XCTAssertEqual(input[3]["call_id"] as? String, "call_1")
    }

    func testResponsesRequestDecodesNullOptionalFields() throws {
        // 真实请求体中可选字段可能为 null；解码为 nil，不误判失败。
        let json = """
        {"model":"m","stream":false,"input":[],"tools":[],"tool_choice":null,
         "parallel_tool_calls":null,"reasoning":null,"store":null,"include":null,
         "prompt_cache_key":null,"client_metadata":null}
        """
        let request = try JSONDecoder().decode(CodexResponsesRequest.self, from: Data(json.utf8))
        XCTAssertEqual(request.model, "m")
        XCTAssertNil(request.toolChoice)
        XCTAssertNil(request.reasoning)
        XCTAssertNil(request.store)
    }

    func testUnknownResponseInputItemRoundTrips() throws {
        let json = #"{"type":"custom_item","data":{"x":1}}"#
        let decoded = try JSONDecoder().decode(CodexResponseInputItem.self, from: Data(json.utf8))
        guard case .unknown(let type, let payload) = decoded else {
            return XCTFail("应为 unknown input item：\(decoded)")
        }
        XCTAssertEqual(type, "custom_item")
        XCTAssertEqual(payload["data"]?.objectValue?["x"]?.numberValue, 1)
        let encoded = try encoder.encode(decoded)
        let again = try JSONDecoder().decode(CodexResponseInputItem.self, from: encoded)
        XCTAssertEqual(again, decoded)
    }
}
