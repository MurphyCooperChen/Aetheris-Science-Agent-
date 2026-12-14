import XCTest
@testable import ResearchOS

// MARK: - 纯引擎测试

final class AgentCompactionEngineTests: XCTestCase {
    func testThresholdsEscalateAtSeventyEightyThreeNinetyFive() {
        XCTAssertNil(AgentCompactionThresholds.kind(forRatio: 0.69))
        XCTAssertEqual(AgentCompactionThresholds.kind(forRatio: 0.70), .micro)
        XCTAssertEqual(AgentCompactionThresholds.kind(forRatio: 0.75), .micro)
        XCTAssertEqual(AgentCompactionThresholds.kind(forRatio: 0.83), .full)
        XCTAssertEqual(AgentCompactionThresholds.kind(forRatio: 0.90), .full)
        XCTAssertEqual(AgentCompactionThresholds.kind(forRatio: 0.95), .forced)
    }

    func testPlannerUsesContextWindowTokens() throws {
        let profile = ModelProfile(name: "Test", provider: .openAICompatible, modelID: "unknown-model")
        XCTAssertEqual(AgentCompactionPlanner.tokenBudget(for: profile), 64_000)
        XCTAssertNil(AgentCompactionPlanner.decision(characters: 1_000, profile: profile))
        let decision = try XCTUnwrap(
            AgentCompactionPlanner.decision(characters: 64_000 * 3, profile: profile)
        )
        XCTAssertEqual(decision.kind, .forced)
        XCTAssertEqual(decision.tokens, 64_000)
    }

    func testMicrocompactFoldsOnlyOldToolResults() {
        let messages = (0..<7).map { index in
            AgentMessage(
                role: .tool,
                content: String(repeating: "x", count: 500),
                toolCallID: "call-\(index)",
                toolName: "read_file"
            )
        }
        let result = AgentCompactionEngine.microcompact(messages, keepRecentToolResults: 4)
        XCTAssertEqual(result.folded, 3)
        XCTAssertTrue(result.messages[0].content.hasPrefix(AgentCompactionEngine.placeholderPrefix))
        XCTAssertTrue(result.messages[2].content.hasPrefix(AgentCompactionEngine.placeholderPrefix))
        XCTAssertEqual(result.messages[3].content.count, 500)
        XCTAssertEqual(result.messages[6].content.count, 500)
        XCTAssertLessThan(result.charactersAfter, result.charactersBefore)
    }

    func testMicrocompactReplacesImages() {
        let messages = [
            AgentMessage(role: .tool, content: "data:image/png;base64,AAAA", toolCallID: "a", toolName: "browser_snapshot"),
            AgentMessage(role: .tool, content: "short", toolCallID: "b", toolName: "read_file"),
            AgentMessage(role: .tool, content: "short", toolCallID: "c", toolName: "read_file"),
        ]
        let result = AgentCompactionEngine.microcompact(messages, keepRecentToolResults: 1)
        XCTAssertEqual(result.messages[0].content, "[image]")
        XCTAssertEqual(result.folded, 1)
    }

    func testSummaryParserStripsAnalysisAndKeepsVerbatimMessages() throws {
        let text = """
        <analysis>这是不应该进入摘要的草稿。</analysis>
        <summary>{"intent":"整理方法","constraints":["不要修改原始数据"],"user_messages_verbatim":["帮我整理方法","再比较两篇论文"],"pending_tasks":["写对比表"]}</summary>
        """
        let summary = try XCTUnwrap(AgentCompactionSummaryParser.parse(text))
        XCTAssertEqual(summary.intent, "整理方法")
        XCTAssertEqual(summary.constraints, ["不要修改原始数据"])
        XCTAssertEqual(summary.userMessagesVerbatim, ["帮我整理方法", "再比较两篇论文"])
        let markdown = summary.markdown()
        XCTAssertFalse(markdown.contains("这是不应该进入摘要的草稿"))
        XCTAssertTrue(markdown.contains("不要修改原始数据"))
        XCTAssertTrue(markdown.contains("帮我整理方法"))
    }

    func testSummaryParserRejectsUnstructuredText() {
        XCTAssertNil(AgentCompactionSummaryParser.parse("这不是 JSON"))
        XCTAssertNil(AgentCompactionSummaryParser.parse(#"{"intent":""}"#))
    }

    func testNearTailCutDoesNotSplitToolResultFromItsCall() throws {
        let messages: [AgentMessage] = [
            AgentMessage(role: .user, content: String(repeating: "u", count: 4_000)),
            AgentMessage(role: .assistant, content: "", toolCalls: [
                AgentToolCall(id: "call-1", name: "read_file", argumentsJSON: "{}")
            ]),
            AgentMessage(role: .tool, content: String(repeating: "t", count: 4_000), toolCallID: "call-1", toolName: "read_file"),
            AgentMessage(role: .user, content: "短问题"),
            AgentMessage(role: .assistant, content: "短回答"),
        ]
        let cut = AgentCompactionEngine.nearTailCut(messages, tokenBudget: 10, minimumKeep: 1)
        XCTAssertGreaterThanOrEqual(cut, 1)
        XCTAssertNotEqual(messages[cut].role, .tool)
        let trimmed = Array(messages.dropFirst(cut))
        XCTAssertFalse(trimmed.isEmpty)
    }

    func testTrimOldestKeepsMinimumMessages() {
        let messages = (0..<10).map { index in
            AgentMessage(role: index % 2 == 0 ? .user : .assistant, content: String(repeating: "x", count: 1_000))
        }
        let result = AgentCompactionEngine.trimOldest(messages, targetTokens: 1, minimumKeep: 3)
        XCTAssertEqual(result.messages.count, 3)
        XCTAssertEqual(result.dropped, 7)
    }

    func testVerbatimUserMessagesOverridesModelOutput() {
        let messages = [
            AgentMessage(role: .user, content: "第一句原话"),
            AgentMessage(role: .assistant, content: "回答"),
            AgentMessage(role: .user, content: "第二句原话"),
        ]
        let verbatim = AgentCompactionEngine.verbatimUserMessages(in: messages)
        XCTAssertEqual(verbatim, ["第一句原话", "第二句原话"])
    }

    func testTaskLossDetectionOnlyForShortReplies() {
        XCTAssertTrue(AgentCompactionObservation.looksLikeTaskLoss("好的，接下来做什么？"))
        XCTAssertFalse(AgentCompactionObservation.looksLikeTaskLoss(String(repeating: "已完成分析。", count: 200) + "接下来做什么"))
    }
}

// MARK: - 运行时集成测试

@MainActor
final class AgentCompactionRuntimeTests: XCTestCase {
    func testForcedCompactionWritesSummaryAndTimeline() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        var conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        // 约 240k 字符 ≈ 80k token，超过 64k 窗口的 95%。
        conversation.messages = (0..<60).map { index in
            AgentMessage(
                role: index % 2 == 0 ? .user : .assistant,
                content: String(repeating: "科研记录\(index)，", count: 800)
            )
        }
        agentStore.update(conversation)

        let summaryText = """
        <analysis>草稿</analysis>
        <summary>{"intent":"整理方法","constraints":["不要修改原始数据"],"user_messages_verbatim":["模型改写过的用户话"],"pending_tasks":["写对比表"]}</summary>
        """
        let client = CompactionScriptedClient(summaryResponse: summaryText, answer: "已完成整理。")

        runtime.send(
            prompt: "继续整理方法",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "unknown-model"),
            client: client
        )
        try await waitUntil { !runtime.isRunning }

        XCTAssertNil(runtime.errorMessage)
        XCTAssertEqual(client.compactionCalls, 1)

        let reloaded = AgentStore(storageDirectory: directory)
        let saved = try XCTUnwrap(reloaded.snapshot.conversations.first)
        let compaction = try XCTUnwrap(saved.compaction)
        XCTAssertFalse(compaction.failed)
        XCTAssertGreaterThan(compaction.coveredMessageCount, 0)
        XCTAssertEqual(compaction.kind, AgentCompactionKind.forced.rawValue)
        XCTAssertLessThan(compaction.tokensAfter, compaction.tokensBefore)
        // 用户原话由运行时覆盖，不能采用模型改写版本。
        XCTAssertEqual(compaction.summary?.userMessagesVerbatim.last, "继续整理方法")
        XCTAssertFalse(compaction.summary?.userMessagesVerbatim.contains("模型改写过的用户话") == true)

        let summaryURL = directory
            .appendingPathComponent("Conversations", isDirectory: true)
            .appendingPathComponent(conversation.id.uuidString, isDirectory: true)
            .appendingPathComponent("conversation-summary.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: summaryURL.path))

        // 后续模型调用应携带摘要与重载信息。
        XCTAssertTrue(
            client.lastSystemPrompt.contains("上下文压缩摘要"),
            "压缩后 system prompt 缺少摘要"
        )
        XCTAssertTrue(client.lastSystemPrompt.contains("全部用户原话"))
        XCTAssertTrue(client.lastSystemPrompt.contains("继续整理方法"))
        XCTAssertTrue(client.lastUserContent?.contains("继续整理方法") ?? false)

        let runID = try XCTUnwrap(history.runs(for: conversation.id).first?.id)
        let lines = try readTimeline(history.timelineURL(for: runID))
        let compactionLine = try XCTUnwrap(lines.first { $0["kind"] as? String == AgentRunEvent.Kind.compaction })
        let payload = try XCTUnwrap(compactionLine["compaction"] as? [String: Any])
        XCTAssertEqual(payload["kind"] as? String, AgentCompactionKind.forced.rawValue)
        XCTAssertFalse(payload["failed"] as? Bool == true)
        let before = try XCTUnwrap(payload["tokens_before"] as? Int)
        let after = try XCTUnwrap(payload["tokens_after"] as? Int)
        XCTAssertLessThan(after, before)
        XCTAssertGreaterThan(try XCTUnwrap(payload["threshold"] as? Double), 0.9)
    }

    func testCompactionFailureDisablesAutoCompactionAndKeepsRun() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        var conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        conversation.messages = (0..<60).map { index in
            AgentMessage(
                role: index % 2 == 0 ? .user : .assistant,
                content: String(repeating: "记录\(index)，", count: 800)
            )
        }
        agentStore.update(conversation)

        let client = CompactionScriptedClient(summaryResponse: "模型没有按 schema 输出。", answer: "收到。")
        runtime.send(
            prompt: "继续整理",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "unknown-model"),
            client: client
        )
        try await waitUntil { !runtime.isRunning }

        XCTAssertNil(runtime.errorMessage, "压缩失败不应中断用户任务")
        XCTAssertEqual(client.compactionCalls, 1)

        let reloaded = AgentStore(storageDirectory: directory)
        let saved = try XCTUnwrap(reloaded.snapshot.conversations.first)
        let compaction = try XCTUnwrap(saved.compaction)
        XCTAssertTrue(compaction.failed)
        XCTAssertTrue(saved.messages.contains { $0.content.contains("自动压缩失败") })

        let runID = try XCTUnwrap(history.runs(for: conversation.id).first?.id)
        let lines = try readTimeline(history.timelineURL(for: runID))
        let failureLine = try XCTUnwrap(lines.first { $0["kind"] as? String == AgentRunEvent.Kind.compaction })
        XCTAssertEqual(failureLine["error_kind"] as? String, AgentRunErrorKind.compactionFailed)
        let payload = try XCTUnwrap(failureLine["compaction"] as? [String: Any])
        XCTAssertTrue(payload["failed"] as? Bool == true)

        // 同一会话再次运行不应重复触发自动压缩。
        let secondClient = CompactionScriptedClient(summaryResponse: "仍不应被调用", answer: "再次完成。")
        runtime.send(
            prompt: "继续",
            conversation: try XCTUnwrap(reloaded.snapshot.conversations.first),
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "unknown-model"),
            client: secondClient
        )
        try await waitUntil { !runtime.isRunning }
        XCTAssertEqual(secondClient.compactionCalls, 0)
    }

    func testTimelineExposesPlanThoughtToolDurationAndTokens() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        var conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        conversation.plan = AgentPlan(goal: "盘点资料", steps: [AgentPlanStep(title: "盘点项目资源")])
        agentStore.update(conversation)

        let client = CompactionScriptedClient(
            summaryResponse: "",
            answer: "完成",
            scriptedTurns: [
                ModelTurn(text: "先盘点资料。", toolCalls: [
                    ModelWireToolCall(id: "list-call", name: "list_project_resources", argumentsJSON: "{}")
                ]),
                ModelTurn(text: "完成", toolCalls: []),
            ]
        )
        runtime.send(
            prompt: "盘点一下",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "unknown-model"),
            client: client
        )
        try await waitUntil { !runtime.isRunning }

        let runID = try XCTUnwrap(history.runs(for: conversation.id).first?.id)
        let lines = try readTimeline(history.timelineURL(for: runID))
        let completed = try XCTUnwrap(lines.first { $0["kind"] as? String == AgentRunEvent.Kind.toolCompleted })
        XCTAssertEqual(completed["tool"] as? String, "list_project_resources")
        XCTAssertEqual(completed["plan_index"] as? Int, 0)
        XCTAssertNotNil(completed["duration_ms"] as? Int)
        XCTAssertEqual(completed["thought"] as? String, "先盘点资料。")

        let modelLine = try XCTUnwrap(lines.first { $0["kind"] as? String == AgentRunEvent.Kind.modelCompleted })
        let tokens = try XCTUnwrap(modelLine["tokens"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(tokens["in"] as? Int), 0)
        XCTAssertTrue(tokens["estimated"] as? Bool == true)
        XCTAssertNotNil(modelLine["duration_ms"] as? Int)
    }

    // MARK: 工具

    private func readTimeline(_ url: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return try text
            .split(separator: "\n")
            .compactMap { line in
                guard let data = String(line).data(using: .utf8) else { return nil }
                return try JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "Condition not met before timeout")
    }
}

@MainActor
private final class CompactionScriptedClient: AgentModelClient {
    private let summaryResponse: String
    private let answer: String
    private var scriptedTurns: [ModelTurn]
    private(set) var compactionCalls = 0
    private(set) var lastSystemPrompt = ""
    private(set) var lastUserContent: String?

    init(summaryResponse: String, answer: String, scriptedTurns: [ModelTurn] = []) {
        self.summaryResponse = summaryResponse
        self.answer = answer
        self.scriptedTurns = scriptedTurns
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        if systemPrompt.contains("会话压缩器") {
            compactionCalls += 1
            return ModelTurn(text: summaryResponse, toolCalls: [])
        }
        lastSystemPrompt = systemPrompt
        lastUserContent = messages.last(where: { $0.role == "user" })?.content
        let turn: ModelTurn
        if scriptedTurns.isEmpty {
            turn = ModelTurn(text: answer, toolCalls: [])
        } else {
            turn = scriptedTurns.removeFirst()
        }
        if !turn.text.isEmpty { onText(turn.text) }
        return turn
    }
}
