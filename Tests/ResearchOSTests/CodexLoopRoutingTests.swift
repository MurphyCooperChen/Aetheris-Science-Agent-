import XCTest
@testable import ResearchOS

/// TR-11.1：路由断言——通用对话默认只走新循环（旧 runLoop 不活跃）、
/// 后备开关关闭时回落旧循环、旧会话打开只读回放不触发任何循环。
@MainActor
final class CodexLoopRoutingTests: XCTestCase {
    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        super.tearDown()
    }

    /// 新循环 Responses 客户端（stub session 注入 runtime 的测试工厂）。
    private func makeStubResponsesClient(baseURL: URL, apiKey: String) -> CodexResponsesClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        return CodexResponsesClient(
            baseURL: baseURL,
            apiKey: apiKey,
            session: URLSession(configuration: configuration),
            maxRetryCount: 0,
            delay: { _ in }
        )
    }

    // MARK: 夹具

    /// 旧循环探针：记录 streamTurn 调用次数。
    private final class CountingModelClient: AgentModelClient, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var calls: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func streamTurn(
            systemPrompt: String,
            messages: [ModelWireMessage],
            tools: [ModelToolDefinition],
            onText: @escaping @MainActor (String) -> Void
        ) async throws -> ModelTurn {
            lock.lock()
            count += 1
            lock.unlock()
            onText("旧循环回复")
            return ModelTurn(text: "旧循环回复", toolCalls: [])
        }
    }

    private struct Fixture {
        var root: URL
        var store: WorkspaceStore
        var agentStore: AgentStore
        var runtime: AgentRuntime
        var conversation: AgentConversation
        var profile: ModelProfile
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-routing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = WorkspaceStore(storageDirectory: root)
        store.writeGate = WorkspaceWriteGate()
        let agentStore = AgentStore(storageDirectory: root)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: store.projects.first?.id))
        var profile = ModelProfile(name: "RoutingTest", provider: .openAICompatible)
        profile.baseURL = "http://127.0.0.1:9/v1"
        profile.modelID = "gpt-test"
        // Production key retrieval now requires a persisted profile and a
        // matching credential origin. Use a keyless test profile; the stub
        // client factory still receives the empty token.
        try agentStore.addProfile(profile, apiKey: "")
        return Fixture(
            root: root, store: store, agentStore: agentStore,
            runtime: runtime, conversation: conversation, profile: profile
        )
    }

    private func waitForCondition(
        timeout: TimeInterval = 8,
        _ condition: @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    private func jsonLine(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func scriptCompletedTurn(text: String) {
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_text.delta", "delta": text],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": text]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": [
                    "input_tokens": 10, "output_tokens": 5, "total_tokens": 15,
                ]]],
            ])),
        ]
    }

    // MARK: 默认路由新循环

    func testSendRoutesToNewLoopWhenEnabledAndWritesBack() async throws {
        ResponsesStubURLProtocol.reset()
        scriptCompletedTurn(text: "新循环回复")
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        XCTAssertTrue(fixture.store.settings.useCodexLoop, "默认开关应开启")
        let legacyProbe = CountingModelClient()
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key)
                ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }

        // 生产形态：不注入 client → 走新循环
        fixture.runtime.send(
            prompt: "你好",
            conversation: fixture.conversation,
            context: AgentContext(),
            profile: fixture.profile
        )
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished, "运行应结束")

        // 旧循环不活跃（无注入通道），新循环发出 Responses 请求
        XCTAssertEqual(legacyProbe.calls, 0, "通用对话不得进入旧 runLoop")
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 1, "新循环应发起一次 Responses 请求")

        // 完成写回：历史可见（assistant 回复落盘）
        let updated = try XCTUnwrap(
            fixture.agentStore.snapshot.conversations.first { $0.id == fixture.conversation.id }
        )
        XCTAssertEqual(updated.messages.last?.role, .assistant)
        XCTAssertEqual(updated.messages.last?.content, "新循环回复")
        XCTAssertEqual(updated.messages.first?.content, "你好", "用户提问应入历史")

        // TR-10.2 走查缺陷：turn 结束后 usage 必须保留，主界面才能显示本轮用量；
        // 不得在 finishApproval/defer 中清空。
        let finishedState = try XCTUnwrap(fixture.runtime.state(for: fixture.conversation.id))
        XCTAssertEqual(finishedState.tokenUsage?.inputTokens, 10)
        XCTAssertEqual(finishedState.tokenUsage?.outputTokens, 5)
        XCTAssertEqual(finishedState.tokenUsage?.totalTokens, 15)

        // Review P1-3：同一条提问不得重复进入模型（startRun 已写入历史）。
        let body = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.first)
        let request = try JSONDecoder().decode(CodexResponsesRequest.self, from: body)
        let userTexts = request.input.compactMap { item -> String? in
            guard case .message(let message) = item, message.role == "user" else { return nil }
            return message.content.first?.text
        }
        XCTAssertEqual(userTexts.filter { $0 == "你好" }.count, 1, "同一 prompt 只能出现一次：\(userTexts)")
    }

    // MARK: TR-10.2 审批等待态与拒绝回填

    func testCodexApprovalWaitAndDenyUpdateStepAndReturnOutputToModel() async throws {
        ResponsesStubURLProtocol.reset()
        let firstRound = sse([
            ["type": "response.created", "response": ["id": "resp_ap_1"]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_ap_1",
                "name": "exec_command",
                "arguments": #"{"cmd":"echo approval-wait"}"#,
                "call_id": "call_ap_1",
            ]],
            ["type": "response.completed", "response": ["id": "resp_ap_1", "usage": usageJSON(100, 10)]],
        ])
        let secondRound = sse([
            ["type": "response.created", "response": ["id": "resp_ap_2"]],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_ap_2", "role": "assistant",
                "content": [["type": "output_text", "text": "已按拒绝收尾"]],
            ]],
            ["type": "response.completed", "response": ["id": "resp_ap_2", "usage": usageJSON(120, 8)]],
        ])
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: firstRound),
            .init(status: 200, body: secondRound),
        ]
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key) ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }

        fixture.runtime.send(
            prompt: "执行 echo",
            conversation: fixture.conversation,
            context: AgentContext(),
            profile: fixture.profile
        )
        let approvalShown = try await waitForCondition {
            fixture.runtime.state(for: fixture.conversation.id)?.activeApproval != nil
        }
        XCTAssertTrue(approvalShown, "应出现审批卡")
        let state = try XCTUnwrap(fixture.runtime.state(for: fixture.conversation.id))
        let approval = try XCTUnwrap(state.activeApproval)
        XCTAssertEqual(state.steps.first?.status, .awaitingApproval)
        XCTAssertEqual(state.steps.first?.detail, "等待用户批准")
        XCTAssertEqual(approval.title, "允许执行命令？")
        XCTAssertTrue(approval.reviewText?.contains("echo approval-wait") == true)

        XCTAssertTrue(fixture.runtime.resolveApproval(
            conversationID: fixture.conversation.id,
            toolCallID: "call_ap_1",
            approvalID: approval.id,
            approved: false
        ))
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)
        XCTAssertEqual(state.steps.first?.status, .rejected)

        // 拒绝作为 function_call_output 回填，模型据此收尾而非声称执行成功。
        let bodies = ResponsesStubURLProtocol.requestBodies
        XCTAssertEqual(bodies.count, 2, "拒绝后应发起第二次模型请求")
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: XCTUnwrap(bodies.last))
        let outputs = secondRequest.input.compactMap { item -> String? in
            guard case .functionCallOutput(let output) = item else { return nil }
            return output.output.compactMap(\.text).joined()
        }
        XCTAssertTrue(outputs.contains { $0.contains("用户拒绝执行该命令") }, "\(outputs)")
        let updated = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first { $0.id == fixture.conversation.id })
        XCTAssertEqual(updated.messages.last?.content, "已按拒绝收尾")
    }

    private func usageJSON(_ input: Int, _ output: Int) -> [String: Any] {
        ["input_tokens": input, "output_tokens": output, "total_tokens": input + output]
    }

    // MARK: TR-10.2 打断保留已流出的 partial 文本

    func testInterruptAfterStreamingDeltaPersistsPartialTextOnce() async throws {
        ResponsesStubURLProtocol.reset()
        // 流出一个 delta 后连接以 cancelled 终止，没有 completed/output_item.done。
        let partial = "这是取消前已经生成的半段回复。"
        ResponsesStubURLProtocol.scripted = [.init(
            status: 200,
            body: sse([["type": "response.output_text.delta", "delta": partial]]),
            cancelAfterBody: true
        )]
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key) ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }
        fixture.runtime.send(
            prompt: "写长文",
            conversation: fixture.conversation,
            context: AgentContext(),
            profile: fixture.profile
        )
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)
        let updated = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first { $0.id == fixture.conversation.id })
        let partialMessages = updated.messages.filter { $0.content.contains(partial) }
        XCTAssertEqual(partialMessages.count, 1, "partial 必须保留且只写回一次：\(updated.messages.map(\.content))")
        XCTAssertTrue(updated.messages.contains { $0.content.contains("任务已取消") },
                      "取消应有可读中断注记：\(updated.messages.map(\.content))")
        XCTAssertFalse(updated.messages.contains { $0.content.contains("CodexTurnInterrupted") },
                       "不得展示 CodexTurnInterrupted 原始类型名")
    }

    // MARK: 后备开关回落旧循环

    func testInjectedClientKeepsLegacyLoopAsBackupChannel() async throws {
        // 显式注入 client = 旧循环专用通道（测试/特殊场景），即使开关开启也不进新循环。
        ResponsesStubURLProtocol.reset()
        scriptCompletedTurn(text: "不应出现")
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let legacyProbe = CountingModelClient()
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key)
                ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }

        fixture.runtime.send(
            prompt: "你好",
            conversation: fixture.conversation,
            context: AgentContext(),
            profile: fixture.profile,
            client: legacyProbe
        )
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)

        XCTAssertGreaterThanOrEqual(legacyProbe.calls, 1, "注入 client 应走旧循环")
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 0, "注入通道不得触碰 Responses 端点")
    }

    func testSendFallsBackToLegacyLoopWhenSwitchDisabled() async throws {
        ResponsesStubURLProtocol.reset()
        scriptCompletedTurn(text: "不应出现")
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        fixture.store.settings.useCodexLoop = false
        let legacyProbe = CountingModelClient()
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key)
                ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }

        fixture.runtime.send(
            prompt: "你好",
            conversation: fixture.conversation,
            context: AgentContext(),
            profile: fixture.profile,
            client: legacyProbe
        )
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished, "运行应结束")

        XCTAssertGreaterThanOrEqual(legacyProbe.calls, 1, "关闭开关后应走旧循环")
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 0, "旧循环不得触碰 Responses 端点")
    }

    // MARK: Review P1-4：工具调用/结果持久化后可跨轮配对

    func testToolTurnJournalKeepsCallOutputAdjacentForNextTurn() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let journal = CodexTurnJournal(conversation: fixture.conversation)
        let call = CodexToolCall(
            itemID: "fc1", callID: "call_persist", name: "read_file",
            namespace: nil, arguments: #"{"path":"a.txt"}"#
        )
        // 模拟 runtime 事件顺序：started → completed
        journal.conversation.messages.append(AgentMessage(
            role: .assistant, content: "",
            toolCalls: [AgentToolCall(id: call.callID, name: call.name, argumentsJSON: call.arguments)]
        ))
        journal.markRecorded(call.callID)
        journal.recordOutput(callID: call.callID, name: call.name, output: "alpha")

        let items = CodexHistoryAdapter.inputItems(for: journal.conversation.messages)
        guard let callIndex = items.firstIndex(where: { $0.type == "function_call" }),
              case .functionCall(let functionCall) = items[callIndex] else {
            return XCTFail("应有 function_call：\(items.map(\.type))")
        }
        XCTAssertEqual(functionCall.callID, "call_persist")
        guard case .functionCallOutput(let fill) = items[callIndex + 1] else {
            return XCTFail("call 后必须紧邻 output：\(items.map(\.type))")
        }
        XCTAssertEqual(fill.callID, "call_persist")
        XCTAssertEqual(fill.output.first?.text, "alpha")
    }

    // MARK: Review 第二轮 P1-1/P1-2：生产矩阵与异常退出不丢 journal

    func testProductionHostReceivesPermissionDenyEvenWithNeverPolicy() async throws {
        ResponsesStubURLProtocol.reset()
        let firstRound = sse([
            ["type": "response.created", "response": ["id": "resp_deny_1"]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_deny_1",
                "name": "exec_command", "arguments": #"{"cmd":"echo should-not-run > deny-prod-marker.txt"}"#,
                "call_id": "call_deny_1",
            ]],
            ["type": "response.completed", "response": ["id": "resp_deny_1", "usage": usageJSON(50, 5)]],
        ])
        let secondRound = sse([
            ["type": "response.created", "response": ["id": "resp_deny_2"]],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_deny_2", "role": "assistant",
                "content": [["type": "output_text", "text": "命令被权限矩阵阻止"]],
            ]],
            ["type": "response.completed", "response": ["id": "resp_deny_2", "usage": usageJSON(60, 6)]],
        ])
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: firstRound),
            .init(status: 200, body: secondRound),
        ]
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key) ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .executeCommand, scope: .workspace, decision: .deny),
        ]
        fixture.store.settings.agentPermissions = settings

        fixture.runtime.send(prompt: "执行", conversation: fixture.conversation, context: AgentContext(), profile: fixture.profile)
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fixture.store.supportDirectory.appendingPathComponent("deny-prod-marker.txt").path
        ), "生产路由必须把真实权限设置注入 host；deny 不得因默认矩阵/never 失效")
        let secondRequest = try JSONDecoder().decode(
            CodexResponsesRequest.self,
            from: XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        )
        let outputs = secondRequest.input.compactMap { item -> String? in
            guard case .functionCallOutput(let output) = item else { return nil }
            return output.output.compactMap(\.text).joined()
        }
        XCTAssertTrue(outputs.contains { $0.contains("权限矩阵禁止") }, "\(outputs)")
    }

    func testModelFailureAfterToolCallKeepsJournalAndDoesNotRollback() async throws {
        ResponsesStubURLProtocol.reset()
        let toolRound = sse([
            ["type": "response.created", "response": ["id": "resp_fail_1"]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_fail_1",
                "name": "list_dir", "arguments": #"{"path":"."}"#, "call_id": "call_fail_1",
            ]],
            ["type": "response.completed", "response": ["id": "resp_fail_1", "usage": usageJSON(40, 4)]],
        ])
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: toolRound),
            .init(status: 400, body: #"{"error":{"message":"synthetic later failure"}}"#),
        ]
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key) ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }
        fixture.runtime.send(prompt: "列目录", conversation: fixture.conversation, context: AgentContext(), profile: fixture.profile)
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)
        let updated = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first { $0.id == fixture.conversation.id })
        XCTAssertTrue(updated.messages.contains { $0.role == .assistant && $0.toolCalls.contains { $0.id == "call_fail_1" } },
                      "失败后不得用旧副本抹掉 assistant function_call")
        XCTAssertTrue(updated.messages.contains { $0.role == .tool && $0.toolCallID == "call_fail_1" },
                      "失败后不得抹掉已落盘 tool output")
        XCTAssertTrue(updated.messages.contains { $0.content.contains("请求中断") })
    }

    func testSteerTextIsPersistedWhenTurnIsCancelledBeforeCompletion() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [.init(status: 200, body: "", delay: 30)]
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key) ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }
        fixture.runtime.send(prompt: "开始", conversation: fixture.conversation, context: AgentContext(), profile: fixture.profile)
        let registered = try await waitForCondition {
            fixture.runtime.canSteer(conversationID: fixture.conversation.id)
        }
        XCTAssertTrue(registered)
        XCTAssertTrue(fixture.runtime.steer(conversationID: fixture.conversation.id, text: "取消前追加的指令"))
        XCTAssertEqual(fixture.runtime.state(for: fixture.conversation.id)?.steerTexts,
                       ["取消前追加的指令"],
                       "steer 成功后应立即进入运行态队列，供 UI 显示临时回执")
        fixture.runtime.cancel(conversationID: fixture.conversation.id)
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)
        XCTAssertTrue(fixture.runtime.state(for: fixture.conversation.id)?.steerTexts.isEmpty == true,
                      "turn 收尾后临时回执队列应清空，正式历史只保留一条")
        let updated = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first { $0.id == fixture.conversation.id })
        XCTAssertEqual(updated.messages.filter { $0.role == .user && $0.content == "取消前追加的指令" }.count, 1,
                       "取消路径也必须落盘 steer，且不能重复：\(updated.messages.map(\.content))")
    }

    func testOrphanFunctionCallGetsAbortedOutputAndOrphanOutputIsDropped() throws {
        let call = CodexFunctionCallInput(id: "fc_open", name: "exec_command", arguments: "{}", callID: "call_open")
        let orphanOutput = CodexFunctionCallOutput(
            id: "fco_orphan", callID: "call_unknown",
            output: [CodexInputContent(type: "input_text", text: "old")]
        )
        let normalized = CodexHistoryAdapter.normalizeMissingOutputs([
            .functionCall(call),
            .functionCallOutput(orphanOutput),
        ])
        XCTAssertEqual(normalized.map(\.type), ["function_call", "function_call_output"])
        guard case .functionCallOutput(let aborted) = normalized[1] else {
            return XCTFail("call 后必须紧邻 aborted 回填")
        }
        XCTAssertEqual(aborted.callID, "call_open")
        XCTAssertEqual(aborted.output.first?.text, "aborted")
    }

    func testConsecutiveCodexApprovalsShowOnlyCurrentPendingCard() async throws {
        let state = AgentRunState(conversationID: UUID())
        let first = PendingApproval(
            conversationID: state.conversationID, toolCallID: "call_a",
            title: "第一个审批", summary: "a"
        )
        state.beginCodexApproval(first)
        let second = PendingApproval(
            conversationID: state.conversationID, toolCallID: "call_b",
            title: "第二个审批", summary: "b"
        )
        state.beginCodexApproval(second)
        XCTAssertEqual(state.activeApproval?.toolCallID, "call_b",
                       "新 pending 必须优先于旧 resolving，否则按钮 ID 不匹配")
        XCTAssertFalse(state.isResolvingApproval)
        XCTAssertEqual(state.activeApproval?.id, second.id)
    }

    func testTwoConsecutiveApprovalsResolveSeparateCardsWithoutStaleResolvingBlock() async throws {
        ResponsesStubURLProtocol.reset()
        let firstRound = sse([
            ["type": "response.created", "response": ["id": "resp_seq_1"]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_seq_a",
                "name": "exec_command", "arguments": #"{"cmd":"echo seq-a"}"#, "call_id": "call_seq_a",
            ]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_seq_b",
                "name": "exec_command", "arguments": #"{"cmd":"echo seq-b"}"#, "call_id": "call_seq_b",
            ]],
            ["type": "response.completed", "response": ["id": "resp_seq_1", "usage": usageJSON(80, 10)]],
        ])
        let secondRound = sse([
            ["type": "response.created", "response": ["id": "resp_seq_2"]],
            ["type": "response.output_item.done", "item": [
                "type": "message", "id": "msg_seq_2", "role": "assistant",
                "content": [["type": "output_text", "text": "两条命令均已处理"]],
            ]],
            ["type": "response.completed", "response": ["id": "resp_seq_2", "usage": usageJSON(100, 8)]],
        ])
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: firstRound),
            .init(status: 200, body: secondRound),
        ]
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.runtime.codexResponsesSessionFactory = { [weak self] url, key in
            self?.makeStubResponsesClient(baseURL: url, apiKey: key) ?? CodexResponsesClient(baseURL: url, apiKey: key)
        }
        fixture.runtime.send(prompt: "执行两条命令", conversation: fixture.conversation, context: AgentContext(), profile: fixture.profile)

        let firstShown = try await waitForCondition {
            fixture.runtime.state(for: fixture.conversation.id)?.activeApproval?.toolCallID == "call_seq_a"
        }
        XCTAssertTrue(firstShown)
        let firstApproval = try XCTUnwrap(fixture.runtime.state(for: fixture.conversation.id)?.activeApproval)
        XCTAssertTrue(fixture.runtime.resolveApproval(
            conversationID: fixture.conversation.id, toolCallID: "call_seq_a",
            approvalID: firstApproval.id, approved: true, dangerousConfirmed: true
        ))

        let secondShown = try await waitForCondition {
            fixture.runtime.state(for: fixture.conversation.id)?.activeApproval?.toolCallID == "call_seq_b"
        }
        XCTAssertTrue(secondShown, "第二个审批必须出现且不能被旧 resolving 卡遮住")
        let state = try XCTUnwrap(fixture.runtime.state(for: fixture.conversation.id))
        XCTAssertFalse(state.isResolvingApproval)
        let secondApproval = try XCTUnwrap(state.activeApproval)
        XCTAssertTrue(fixture.runtime.resolveApproval(
            conversationID: fixture.conversation.id, toolCallID: "call_seq_b",
            approvalID: secondApproval.id, approved: true, dangerousConfirmed: true
        ))
        let finished = try await waitForCondition { !fixture.runtime.isRunning }
        XCTAssertTrue(finished)
        let outputs = ResponsesStubURLProtocol.requestBodies.last.flatMap {
            try? JSONDecoder().decode(CodexResponsesRequest.self, from: $0)
        }?.input.compactMap { item -> String? in
            guard case .functionCallOutput(let output) = item else { return nil }
            return output.output.compactMap(\.text).joined()
        } ?? []
        XCTAssertTrue(outputs.contains { $0.contains("seq-a") }, "\(outputs)")
        XCTAssertTrue(outputs.contains { $0.contains("seq-b") }, "\(outputs)")
    }

    func testComposerRoutePrioritizesSteerBeforeMissionAndPreservesDraftWhenUnavailable() {
        XCTAssertEqual(
            CodexComposerSendRoute.resolve(isRunning: true, canSteer: false, startsMission: true),
            .steerUnavailable,
            "旧循环/注册窗口中不得误启 Mission 或清空草稿"
        )
        XCTAssertEqual(
            CodexComposerSendRoute.resolve(isRunning: true, canSteer: true, startsMission: true),
            .steer
        )
        XCTAssertEqual(
            CodexComposerSendRoute.resolve(isRunning: false, canSteer: false, startsMission: true),
            .mission
        )
        XCTAssertEqual(
            CodexComposerSendRoute.resolve(isRunning: false, canSteer: false, startsMission: false),
            .regular
        )
    }

    // MARK: 旧会话打开只读回放

    func testOpeningOldConversationTriggersNoLoopAndHistoryAdapts() async throws {
        ResponsesStubURLProtocol.reset()
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let legacyProbe = CountingModelClient()

        // 构造带工具历史的旧会话（assistant toolCalls + tool 回填配对）
        let base = try XCTUnwrap(fixture.agentStore.createConversation(projectID: fixture.store.projects.first?.id))
        var old = base
        old.title = "旧会话"
        old.messages = [
            AgentMessage(role: .user, content: "读取文件"),
            AgentMessage(role: .assistant, content: "先读取。", toolCalls: [
                AgentToolCall(id: "call_old", name: "read_file", argumentsJSON: #"{"path":"a.txt"}"#, status: .completed),
            ]),
            AgentMessage(role: .tool, content: "文件内容 alpha", toolCallID: "call_old", toolName: "read_file"),
            AgentMessage(role: .assistant, content: "文件是 alpha。"),
        ]
        fixture.agentStore.update(old)

        // 模拟重开（新实例载入磁盘数据）
        let reloaded = AgentStore(storageDirectory: fixture.root)
        let opened = try XCTUnwrap(reloaded.snapshot.conversations.first { $0.id == old.id })
        XCTAssertEqual(opened.messages.count, 4, "旧会话数据应完好可读")
        XCTAssertEqual(opened.messages.last?.content, "文件是 alpha。")

        // 无任何循环被触发（不自动 resume/runLoop）
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(legacyProbe.calls, 0)
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 0)

        // 历史可适配回放为新循环 input（配对完整）
        let items = CodexHistoryAdapter.inputItems(for: opened.messages)
        XCTAssertEqual(items.map(\.type), ["message", "message", "function_call", "function_call_output", "message"])
        guard case .functionCallOutput(let fill) = items[3] else {
            return XCTFail("tool 消息应回填为 function_call_output：\(items)")
        }
        XCTAssertEqual(fill.callID, "call_old")
        XCTAssertEqual(fill.output.first?.text, "文件内容 alpha")
        _ = legacyProbe
    }
}
