import XCTest
@testable import ResearchOS

@MainActor
final class TeamOrchestrationTests: XCTestCase {
    func makeStack() throws -> (directory: URL, store: WorkspaceStore, agentStore: AgentStore, history: AgentRunHistoryStore, runtime: AgentRuntime, projectID: UUID) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("team-orch-\(UUID().uuidString)", isDirectory: true)
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        return (directory, store, agentStore, history, runtime, projectID)
    }

    func testMentionOnlyInvokesMentionedMember() async throws {
        let stack = try makeStack()
        defer { removeTestDirectory(stack.directory) }
        let team = AgentTeamPresets.makeDefault()
        let researcher = try XCTUnwrap(team.member(named: "文献调研员"))
        let conversation = try XCTUnwrap(stack.agentStore.createConversation(projectID: stack.projectID))
        let client = RecordingTeamClient(turns: [
            ModelTurn(text: "调研结果如下", toolCalls: [])
        ])

        stack.runtime.sendTeam(
            prompt: "@文献调研员 查一下阿司匹林",
            conversation: conversation,
            team: team,
            context: AgentContext(projectID: stack.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "test-model"),
            client: client
        )
        try await waitForCondition { !stack.runtime.isRunning }

        XCTAssertEqual(client.requestCount, 1)
        XCTAssertTrue(client.requests[0].systemPrompt.contains(researcher.rolePrompt))
        let saved = try XCTUnwrap(stack.agentStore.snapshot.conversations.first { $0.id == conversation.id })
        let assistant = try XCTUnwrap(saved.messages.last { $0.role == .assistant })
        XCTAssertEqual(assistant.authorName, "文献调研员")
        let record = try XCTUnwrap(stack.history.runs(for: conversation.id).first)
        XCTAssertTrue(record.sortedEvents.contains { $0.title.hasPrefix("[文献调研员] ") })
        XCTAssertEqual(record.status, .succeeded)
    }

    func testAutomaticPlanRunsMembersThenConvenorSummary() async throws {
        let stack = try makeStack()
        defer { removeTestDirectory(stack.directory) }
        let team = AgentTeamPresets.makeDefault()
        let conversation = try XCTUnwrap(stack.agentStore.createConversation(projectID: stack.projectID))
        let plan = #"{"steps":[{"memberName":"文献调研员","task":"检索题录"},{"memberName":"撰稿人","task":"整理结论"}]}"#
        let client = RecordingTeamClient(turns: [
            ModelTurn(text: plan, toolCalls: []),
            ModelTurn(text: "成员调研结果", toolCalls: []),
            ModelTurn(text: "撰稿结果", toolCalls: []),
            ModelTurn(text: "召集人汇总", toolCalls: [])
        ])

        stack.runtime.sendTeam(
            prompt: "调研阿司匹林并给出结论",
            conversation: conversation,
            team: team,
            context: AgentContext(projectID: stack.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "test-model"),
            client: client
        )
        try await waitForCondition { !stack.runtime.isRunning }

        XCTAssertEqual(client.requestCount, 4)
        XCTAssertTrue(client.requests[0].systemPrompt.contains("只负责制定分派计划"))
        XCTAssertTrue(client.requests[1].systemPrompt.contains("文献调研员"))
        XCTAssertTrue(client.requests[2].systemPrompt.contains("撰稿人"))
        XCTAssertTrue(client.requests[3].systemPrompt.contains("召集人身份汇总"))

        // 第三名成员能看到前序成员的发言，且 wire 内容带作者标记。
        let thirdMessages = client.requests[2].messages
        XCTAssertTrue(thirdMessages.contains { $0.content?.contains("【文献调研员】成员调研结果") == true })
        XCTAssertTrue(thirdMessages.contains { $0.role == "user" && $0.content?.contains("调研阿司匹林") == true })

        let saved = try XCTUnwrap(stack.agentStore.snapshot.conversations.first { $0.id == conversation.id })
        let authors = saved.messages.compactMap(\.authorName)
        XCTAssertEqual(authors, ["召集人", "文献调研员", "撰稿人", "召集人"])
    }

    func testInvalidPlanFallsBackToConvenorDirectAnswer() async throws {
        let stack = try makeStack()
        defer { removeTestDirectory(stack.directory) }
        let team = AgentTeamPresets.makeDefault()
        let conversation = try XCTUnwrap(stack.agentStore.createConversation(projectID: stack.projectID))
        let client = RecordingTeamClient(turns: [
            ModelTurn(text: "我直接回答，不做分派。", toolCalls: [])
        ])

        stack.runtime.sendTeam(
            prompt: "简单解释一下",
            conversation: conversation,
            team: team,
            context: AgentContext(projectID: stack.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "test-model"),
            client: client
        )
        try await waitForCondition { !stack.runtime.isRunning }

        XCTAssertEqual(client.requestCount, 1)
        let record = try XCTUnwrap(stack.history.runs(for: conversation.id).first)
        XCTAssertEqual(record.status, .succeeded)
        let saved = try XCTUnwrap(stack.agentStore.snapshot.conversations.first { $0.id == conversation.id })
        XCTAssertEqual(saved.messages.last?.content, "我直接回答，不做分派。")
    }

    func testFiveStepPlanIsTruncatedToFour() throws {
        let team = AgentTeamPresets.makeDefault()
        let text = """
        {"steps":[
          {"memberName":"文献调研员","task":"1"},
          {"memberName":"数据分析员","task":"2"},
          {"memberName":"撰稿人","task":"3"},
          {"memberName":"文献调研员","task":"4"},
          {"memberName":"数据分析员","task":"5"},
          {"memberName":"撰稿人","task":"6"}
        ]}
        """
        XCTAssertEqual(TeamPlanParser.parse(text, team: team)?.count, 4)
    }

    func testTeamRegenerateKeepsTeamOrchestration() async throws {
        let stack = try makeStack()
        defer { removeTestDirectory(stack.directory) }
        let team = AgentTeamPresets.makeDefault()
        var conversation = try XCTUnwrap(stack.agentStore.createConversation(projectID: stack.projectID))
        conversation.messages = [AgentMessage(role: .user, content: "重试这个团体任务")]
        stack.agentStore.update(conversation)
        let client = RecordingTeamClient(turns: [
            ModelTurn(text: "召集人直接回答", toolCalls: [])
        ])

        stack.runtime.regenerate(
            conversation: conversation,
            context: AgentContext(projectID: stack.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "m"),
            client: client,
            team: team
        )
        try await waitForCondition { !stack.runtime.isRunning }

        XCTAssertEqual(client.requestCount, 1)
        XCTAssertTrue(client.requests[0].systemPrompt.contains("只负责制定分派计划"))
    }

    func testCancellationReleasesApprovalAndStopsFurtherSteps() async throws {
        let stack = try makeStack()
        defer { removeTestDirectory(stack.directory) }
        let team = AgentTeamPresets.makeDefault()
        let conversation = try XCTUnwrap(stack.agentStore.createConversation(projectID: stack.projectID))
        let plan = #"{"steps":[{"memberName":"文献调研员","task":"检索"},{"memberName":"撰稿人","task":"写作"}]}"#
        let noteJSON = #"{"title":"草稿","content":"内容","projectID":"\#(stack.projectID.uuidString)"}"#
        let client = RecordingTeamClient(turns: [
            ModelTurn(text: plan, toolCalls: []),
            ModelTurn(text: "", toolCalls: [
                ModelWireToolCall(id: "note-1", name: "propose_research_note", argumentsJSON: noteJSON)
            ])
        ])

        stack.runtime.sendTeam(
            prompt: "调研并保存",
            conversation: conversation,
            team: team,
            context: AgentContext(projectID: stack.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "test-model"),
            client: client
        )
        try await waitForCondition { stack.runtime.pendingApproval != nil || !stack.runtime.isRunning }
        XCTAssertNotNil(stack.runtime.pendingApproval)
        stack.runtime.cancel(conversationID: conversation.id)
        try await waitForCondition { !stack.runtime.isRunning }

        XCTAssertEqual(client.requestCount, 2, "取消后不得进入撰稿人步骤")
        let record = try XCTUnwrap(stack.history.runs(for: conversation.id).first)
        XCTAssertEqual(record.status, .cancelled)
        XCTAssertNil(stack.runtime.pendingApproval)
    }
}

// MARK: - 记录型 client

private final class RecordingTeamClient: AgentModelClient {
    struct Request {
        let systemPrompt: String
        let messages: [ModelWireMessage]
    }

    let turns: [ModelTurn]
    private(set) var requests: [Request] = []
    var requestCount: Int { requests.count }

    init(turns: [ModelTurn]) { self.turns = turns }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        let index = requests.count
        requests.append(Request(systemPrompt: systemPrompt, messages: messages))
        XCTAssertLessThan(index, turns.count)
        let turn = turns[index]
        if !turn.text.isEmpty { onText(turn.text) }
        return turn
    }
}

func removeTestDirectory(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
}
