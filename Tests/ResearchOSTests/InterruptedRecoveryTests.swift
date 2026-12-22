import XCTest
@testable import ResearchOS

@MainActor
final class InterruptedRecoveryTests: XCTestCase {
    func testMarkInterruptedIsIdempotentAndPersists() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let conv = UUID()
        // 已完成的运行在前；最近一次是中断，才应出现恢复横幅。
        let done = history.beginRun(conversationID: conv, projectID: nil, profileID: nil, modelID: "m")
        history.finish(done.id, status: .succeeded, errorSummary: nil)
        usleep(20_000)
        let running1 = history.beginRun(conversationID: conv, projectID: nil, profileID: nil, modelID: "m")
        usleep(20_000)
        let running2 = history.beginRun(conversationID: conv, projectID: nil, profileID: nil, modelID: "m")

        history.markInterruptedRuns()
        XCTAssertEqual(history.run(id: running1.id)?.status, .interrupted)
        XCTAssertEqual(history.run(id: running2.id)?.status, .interrupted)
        XCTAssertEqual(history.run(id: done.id)?.status, .succeeded)
        XCTAssertEqual(history.run(id: running1.id)?.errorSummary, "App 退出或重启导致运行中断")

        history.markInterruptedRuns()
        XCTAssertEqual(history.run(id: running1.id)?.errorSummary, "App 退出或重启导致运行中断")

        let reloaded = AgentRunHistoryStore(storageDirectory: directory)
        XCTAssertEqual(reloaded.run(id: running1.id)?.status, .interrupted)
        XCTAssertEqual(reloaded.run(id: done.id)?.status, .succeeded)
        XCTAssertNotNil(reloaded.latestInterruptedRun(for: conv))
        reloaded.dismissInterruptedRun(running2.id)
        // 最近一次中断是 running2（后开始），关闭后不再提示。
        XCTAssertNil(reloaded.latestInterruptedRun(for: conv))
    }

    func testTrimRemovesIncompleteToolTurn() throws {
        var conversation = AgentConversation(title: "t")
        conversation.messages = [
            AgentMessage(role: .user, content: "第一个问题"),
            AgentMessage(role: .assistant, content: "完整回答"),
            AgentMessage(role: .user, content: "第二个问题"),
            {
                var m = AgentMessage(role: .assistant, content: "")
                m.toolCalls = [AgentToolCall(id: "call-1", name: "search_literature", argumentsJSON: "{}")]
                return m
            }(),
            AgentMessage(role: .tool, content: "部分结果", toolCallID: "call-1", toolName: "search_literature")
        ]
        // 该序列的工具 ID 仍配对，只是回合没走完；孤立 tool 消息才是非法序列。
        XCTAssertTrue(InterruptedTurnCleaner.hasValidToolSequence(conversation.messages))
        var orphan = conversation
        orphan.messages.append(AgentMessage(role: .tool, content: "孤儿结果", toolCallID: "missing", toolName: "x"))
        XCTAssertFalse(InterruptedTurnCleaner.hasValidToolSequence(orphan.messages))
        let removed = InterruptedTurnCleaner.trimIncompleteTail(&conversation)
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(conversation.messages.count, 3)
        XCTAssertEqual(conversation.messages.last?.role, .user)
        XCTAssertEqual(conversation.messages.last?.content, "第二个问题")
        XCTAssertTrue(InterruptedTurnCleaner.hasValidToolSequence(conversation.messages))

        XCTAssertEqual(InterruptedTurnCleaner.trimIncompleteTail(&conversation), 0)
    }

    func testTrimKeepsConversationWithoutUserMessage() throws {
        var conversation = AgentConversation(title: "t")
        conversation.messages = [AgentMessage(role: .assistant, content: "无主消息")]
        XCTAssertEqual(InterruptedTurnCleaner.trimIncompleteTail(&conversation), 0)
        XCTAssertEqual(conversation.messages.count, 1)
    }

    func testCrashMarkedRunCanBeRetriedOnceWithTrimmedPersistedHistory() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-retry-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        var conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        conversation.messages = [
            AgentMessage(role: .user, content: "崩溃前的问题"),
            AgentMessage(role: .assistant, content: "只输出了一半")
        ]
        agentStore.update(conversation)
        let crashed = history.beginRun(
            conversationID: conversation.id, projectID: projectID,
            profileID: nil, modelID: "test-model"
        )
        history.markInterruptedRuns()
        XCTAssertNotNil(history.latestInterruptedRun(for: conversation.id))

        let client = RecoveryClient()
        let result = runtime.retryInterruptedTurn(
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "m"),
            client: client
        )
        guard case .success = result else {
            return XCTFail("重试应成功启动：\(String(describing: result))")
        }
        XCTAssertNil(history.latestInterruptedRun(for: conversation.id),
                      "成功启动后应自动关闭该运行的恢复横幅")
        let persistedAtStart = try XCTUnwrap(AgentStore(storageDirectory: directory)
            .snapshot.conversations.first { $0.id == conversation.id })
        XCTAssertEqual(persistedAtStart.messages.map(\.role), [.user],
                       "重试启动前必须把裁剪后的历史持久化")

        try await waitForCondition { !runtime.isRunning }
        XCTAssertEqual(client.requestCount, 1)
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == conversation.id })
        XCTAssertEqual(saved.messages.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(saved.messages.first?.content, "崩溃前的问题")
        XCTAssertEqual(saved.messages.last?.content, "已恢复并完成")
        XCTAssertEqual(history.run(id: crashed.id)?.status, .interrupted)
        XCTAssertEqual(history.runs(for: conversation.id).first?.status, .succeeded)
    }

    func testInterruptedRetryRejectsMissingConversationAndEmptyTail() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-invalid-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let missing = AgentConversation(title: "missing")
        let missingResult = runtime.retryInterruptedTurn(
            conversation: missing,
            context: AgentContext(),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "m")
        )
        guard case .failure(.conversationNotFound) = missingResult else {
            return XCTFail("未知对话必须返回 conversationNotFound")
        }

        let projectID = try XCTUnwrap(store.projects.first?.id)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let emptyResult = runtime.retryInterruptedTurn(
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "m")
        )
        guard case .failure(.noUserTurn) = emptyResult else {
            return XCTFail("没有 user 回合必须返回 noUserTurn")
        }
    }

    func testRegenerateAfterTrimAddsNoDuplicateUserTurn() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("interrupt-run-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        var conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        conversation.messages = [
            AgentMessage(role: .user, content: "继续这个任务"),
            AgentMessage(role: .assistant, content: "")
        ]
        agentStore.update(conversation)
        XCTAssertEqual(InterruptedTurnCleaner.trimIncompleteTail(&conversation), 1)

        let client = RecoveryClient()
        runtime.regenerate(
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "m"),
            client: client
        )
        try await waitForCondition { !runtime.isRunning }

        XCTAssertEqual(client.requestCount, 1)
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == conversation.id })
        XCTAssertEqual(saved.messages.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(saved.messages.last?.content, "已恢复并完成")
        XCTAssertEqual(history.runs(for: conversation.id).first?.status, .succeeded)
    }
}

private final class RecoveryClient: AgentModelClient {
    private(set) var requestCount = 0
    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        requestCount += 1
        onText("已恢复并完成")
        return ModelTurn(text: "已恢复并完成", toolCalls: [])
    }
}
