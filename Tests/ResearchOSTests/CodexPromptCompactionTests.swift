import XCTest
@testable import ResearchOS

/// TR-7.1：超阈值触发、失败降级、二次压缩；注入内容断言含环境说明（FR-6/FR-7）。
@MainActor
final class CodexPromptCompactionTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    // MARK: 夹具

    private func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-prompt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }

    private func jsonLine(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func usage() -> [String: Any] {
        ["input_tokens": 10, "output_tokens": 5, "total_tokens": 15]
    }

    /// function_call 轮次剧本（指定 callID 与工具）。
    private func toolRound(responseID: String, callID: String) -> [[String: Any]] {
        [
            ["type": "response.created", "response": ["id": responseID]],
            [
                "type": "response.output_item.done",
                "item": [
                    "type": "function_call", "status": "completed", "id": "fc_\(callID)",
                    "name": "read_file", "arguments": #"{"path":"a.txt"}"#, "call_id": callID,
                ],
            ],
            ["type": "response.completed", "response": ["id": responseID, "usage": usage()]],
        ]
    }

    private func finalRound(responseID: String, text: String) -> [[String: Any]] {
        [
            ["type": "response.created", "response": ["id": responseID]],
            [
                "type": "response.output_item.done",
                "item": [
                    "type": "message", "id": "msg_\(responseID)", "role": "assistant",
                    "content": [["type": "output_text", "text": text]],
                ],
            ],
            ["type": "response.completed", "response": ["id": responseID, "usage": usage()]],
        ]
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

    // MARK: 注入（FR-7）

    func testInitialInputInjectsDeveloperAgentsAndEnvironmentInOrder() throws {
        let root = try makeTempRoot()
        let globalAgents = root.appendingPathComponent("global-AGENTS.md")
        try "全局规则：回答用简体中文。".write(to: globalAgents, atomically: true, encoding: .utf8)
        try "项目规则：勿修改原始数据。".write(
            to: root.appendingPathComponent("AGENTS.md"),
            atomically: true,
            encoding: .utf8
        )
        let now = Date(timeIntervalSince1970: 1_766_000_000) // 固定时间
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))

        let items = CodexPromptAssembler.initialInput(
            developerInstruction: "基础指令X：不编造引用。",
            projectRoot: root,
            sandboxMode: .workspaceWrite,
            globalAgentsMDPath: globalAgents,
            now: now,
            timeZone: shanghai
        )

        XCTAssertEqual(items.count, 3, "developer 指令 → AGENTS.md → 环境说明")
        func developerText(_ item: CodexResponseInputItem) -> String? {
            guard case .message(let message) = item, message.role == "developer" else { return nil }
            return message.content.first?.text
        }
        let texts = items.compactMap(developerText)
        XCTAssertEqual(texts.count, 3)
        XCTAssertTrue(texts[0].contains("基础指令X"))
        XCTAssertTrue(texts[1].contains("全局规则：回答用简体中文。"))
        XCTAssertTrue(texts[1].contains("项目规则：勿修改原始数据。"))
        XCTAssertLessThan(
            texts[1].range(of: "全局规则")!.lowerBound,
            texts[1].range(of: "项目规则")!.lowerBound,
            "AGENTS.md 全局在前、项目在后"
        )
        // 环境说明断言：cwd / 日期时区 / 沙箱档
        XCTAssertTrue(texts[2].contains("Environment:"), texts[2])
        XCTAssertTrue(texts[2].contains(root.standardizedFileURL.path), texts[2])
        XCTAssertTrue(texts[2].contains("Asia/Shanghai"), texts[2])
        XCTAssertTrue(texts[2].contains("workspace-write"), texts[2])
        XCTAssertTrue(texts[2].contains("禁止网络"), texts[2])
    }

    func testInitialInputOmitsAgentsSectionWhenFilesMissing() throws {
        let root = try makeTempRoot()
        let items = CodexPromptAssembler.initialInput(
            projectRoot: root,
            sandboxMode: .readOnly,
            globalAgentsMDPath: root.appendingPathComponent("missing-global.md"),
            timeZone: TimeZone(identifier: "UTC")!
        )
        XCTAssertEqual(items.count, 2, "无 AGENTS.md 时仅指令 + 环境说明")
        guard case .message(let env) = items.last, env.role == "developer" else {
            return XCTFail("末项应为环境说明")
        }
        XCTAssertTrue(env.content.first?.text?.contains("read-only") == true)
    }

    // MARK: 压缩器单元

    func testTokenLimitDerivesNinetyPercentAndClampsConfigured() {
        let derived = CodexContextCompactor(configuration: .init(contextWindowTokens: 10_000))
        XCTAssertEqual(derived.tokenLimit, 9_000, "缺省 = context_window 的 90%")

        let clamped = CodexContextCompactor(configuration: .init(
            contextWindowTokens: 10_000,
            autoCompactTokenLimit: 99_999
        ))
        XCTAssertEqual(clamped.tokenLimit, 9_000, "配置值 clamp 到 90%")

        let smaller = CodexContextCompactor(configuration: .init(
            contextWindowTokens: 10_000,
            autoCompactTokenLimit: 5_000
        ))
        XCTAssertEqual(smaller.tokenLimit, 5_000)
        XCTAssertFalse(smaller.shouldCompact(estimatedTokens: 4_999))
        XCTAssertTrue(smaller.shouldCompact(estimatedTokens: 5_000))
    }

    func testCompactKeepsDeveloperHeadProtectsCallPairsAndSummarizesMiddle() {
        let compactor = CodexContextCompactor(configuration: .init(
            contextWindowTokens: 1_000,
            recentTailTokenBudget: 10
        ))
        let developer = CodexResponseInputItem.message(CodexInputMessage(
            role: "developer", content: [CodexInputContent(type: "input_text", text: "指令")]
        ))
        let early = CodexResponseInputItem.message(CodexInputMessage(
            role: "user", content: [CodexInputContent(type: "input_text", text: "很早的问题")]
        ))
        let call = CodexResponseInputItem.functionCall(CodexFunctionCallInput(
            id: "fc_1", name: "read_file", arguments: "{}", callID: "call_1"
        ))
        let fill = CodexResponseInputItem.functionCallOutput(CodexFunctionCallOutput(
            id: "fco_1", callID: "call_1",
            output: [CodexInputContent(type: "input_text", text: String(repeating: "x", count: 400))]
        ))
        let compacted = compactor.compact(input: [developer, early, call, fill], summary: "已读取 a.txt")

        XCTAssertEqual(compacted.count, 4, "developer 头 + 摘要 + 配对保留的 call/output")
        guard case .message(let head) = compacted[0] else { return XCTFail("头部应保留") }
        XCTAssertEqual(head.role, "developer")
        guard case .message(let summary) = compacted[1] else { return XCTFail("摘要项") }
        XCTAssertEqual(summary.role, "user")
        XCTAssertTrue(summary.content.first?.text?.contains("[上下文自动压缩]") == true)
        XCTAssertTrue(summary.content.first?.text?.contains("已读取 a.txt") == true)
        // 被压缩的中间用户消息消失；function_call 与其回填配对保留（不被压缩边界拆开）
        XCTAssertFalse(summary.content.first?.text?.contains("很早的问题") == true)
        XCTAssertEqual(compacted[2].type, "function_call")
        XCTAssertEqual(compacted[3].type, "function_call_output")
    }

    func testCompactWithoutMiddleReturnsInputUnchanged() {
        let compactor = CodexContextCompactor(configuration: .init(contextWindowTokens: 1_000))
        let developer = CodexResponseInputItem.message(CodexInputMessage(
            role: "developer", content: [CodexInputContent(type: "input_text", text: "指令")]
        ))
        let input = [developer, developer]
        XCTAssertEqual(compactor.compact(input: input, summary: "s"), input, "无可压缩中间项时返回原样")
    }

    // MARK: runner 集成：触发 / 降级 / 二次

    /// 小窗口 + 极小尾部预算：工具回填大输出后必然超阈值。
    private var testCompactor: CodexContextCompactor {
        CodexContextCompactor(configuration: .init(
            contextWindowTokens: 1_000,
            recentTailTokenBudget: 20
        ))
    }

    private func smallInitialInput() -> [CodexResponseInputItem] {
        [
            .message(CodexInputMessage(
                role: "developer", content: [CodexInputContent(type: "input_text", text: "指令")]
            )),
            .message(CodexInputMessage(
                role: "user",
                content: [CodexInputContent(
                    type: "input_text",
                    // 初始约 500 tokens（< 阈值 900 不触发）；工具大回填后才超限
                    text: "早期背景：" + String(repeating: "背景资料", count: 100) + "。请读取 a.txt"
                )]
            )),
        ]
    }

    func testAutoCompactTriggersAfterThresholdAndInjectsSummary() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(toolRound(responseID: "resp_1", callID: "call_1"))),
            .init(status: 200, body: sse(finalRound(responseID: "resp_2", text: "完成。"))),
        ]

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let counter = Counter()

        let runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 5,
            compactor: testCompactor,
            summarize: { _ in
                counter.increment()
                return "用户早期要求读取 a.txt，工具已返回结果。"
            },
            executeTool: { _ in String(repeating: "x", count: 4_000) }
        )

        var events: [CodexTurnEvent] = []
        let result = try await runner.run(initialInput: smallInitialInput()) { events.append($0) }

        XCTAssertEqual(result.text, "完成。")
        XCTAssertGreaterThanOrEqual(counter.count, 1, "超阈值必须触发摘要生成")

        let applied = events.filter {
            if case .compactionApplied = $0 { return true }
            return false
        }
        XCTAssertGreaterThanOrEqual(applied.count, 1, "超阈值必须触发压缩")
        if case .compactionApplied(let before, let after)? = applied.first {
            XCTAssertGreaterThan(before, after, "压缩后估算必须下降")
        }

        // 第二次请求：注入摘要、原早期消息被压掉、developer 头保留
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        let allText = secondRequest.input.compactMap { item -> String? in
            guard case .message(let message) = item else { return nil }
            return message.content.map { $0.text ?? "" }.joined()
        }.joined(separator: "\n")
        XCTAssertTrue(allText.contains("[上下文自动压缩]"), "第二次请求应含压缩摘要")
        XCTAssertTrue(allText.contains("用户早期要求读取 a.txt"))
        XCTAssertFalse(allText.contains("早期背景："), "被压缩的原始消息不应再出现")
        XCTAssertTrue(allText.contains("指令"), "developer 头部保留")
    }

    func testCompactionFailureDegradesToOriginalContext() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(toolRound(responseID: "resp_1", callID: "call_1"))),
            .init(status: 200, body: sse(finalRound(responseID: "resp_2", text: "完成。"))),
        ]

        let runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 5,
            compactor: testCompactor,
            summarize: { _ in throw AgentCompactionError.emptySummary },
            executeTool: { _ in String(repeating: "x", count: 4_000) }
        )

        var events: [CodexTurnEvent] = []
        let result = try await runner.run(initialInput: smallInitialInput()) { events.append($0) }

        XCTAssertEqual(result.text, "完成。")
        XCTAssertTrue(events.contains {
            if case .compactionFailed = $0 { return true }
            return false
        }, "压缩失败必须发降级审计事件")
        XCTAssertFalse(events.contains {
            if case .compactionApplied = $0 { return true }
            return false
        })

        // 降级：第二次请求保留原始上下文
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        let allText = secondRequest.input.compactMap { item -> String? in
            guard case .message(let message) = item else { return nil }
            return message.content.map { $0.text ?? "" }.joined()
        }.joined(separator: "\n")
        XCTAssertTrue(allText.contains("早期背景："), "失败降级必须保留原上下文")
        XCTAssertFalse(allText.contains("[上下文自动压缩]"))
    }

    func testSecondCompactionCanTriggerAgainInSameTurn() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(toolRound(responseID: "resp_1", callID: "call_1"))),
            .init(status: 200, body: sse(toolRound(responseID: "resp_2", callID: "call_2"))),
            .init(status: 200, body: sse(finalRound(responseID: "resp_3", text: "三轮完成。"))),
        ]

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let counter = Counter()

        let runner = CodexTurnRunner(
            client: makeClient(),
            model: "m",
            tools: [CodexToolDefinition(name: "read_file")],
            maxModelRequests: 5,
            compactor: testCompactor,
            summarize: { _ in
                counter.increment()
                return "摘要内容 \(counter.count)：已完成的工具结果概述。"
            },
            executeTool: { _ in String(repeating: "y", count: 4_000) }
        )

        var events: [CodexTurnEvent] = []
        let result = try await runner.run(initialInput: smallInitialInput()) { events.append($0) }

        XCTAssertEqual(result.text, "三轮完成。")
        XCTAssertGreaterThanOrEqual(counter.count, 2, "同一 turn 内可再次触发压缩（二次压缩）")
        let appliedCount = events.filter {
            if case .compactionApplied = $0 { return true }
            return false
        }.count
        XCTAssertGreaterThanOrEqual(appliedCount, 2, "二次压缩必须有审计事件")
    }
}
