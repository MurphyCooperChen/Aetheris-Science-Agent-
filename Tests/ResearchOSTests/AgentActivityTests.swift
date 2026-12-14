import XCTest
@testable import ResearchOS

@MainActor
final class AgentActivityTests: XCTestCase {
    func testPairsToolResultsAndKeepsReasoningSeparate() throws {
        let user = AgentMessage(role: .user, content: "调研")
        var assistant = AgentMessage(role: .assistant, content: "")
        assistant.reasoningContent = "实际推理摘要"
        assistant.toolCalls = [
            AgentToolCall(id: "call-1", name: "search_literature", argumentsJSON: #"{"query":"aspirin"}"#),
            AgentToolCall(id: "call-2", name: "analyze_dataset", argumentsJSON: #"{"dataset_id":"abc"}"#, status: .failed)
        ]
        let firstResult = AgentMessage(
            role: .tool, content: "找到 2 条题录", toolCallID: "call-1", toolName: "search_literature"
        )
        let secondResult = AgentMessage(
            role: .tool, content: "执行失败：缺列", toolCallID: "call-2", toolName: "analyze_dataset"
        )
        let final = AgentMessage(role: .assistant, content: "结论")
        let conversation = AgentConversation(
            title: "测试", messages: [user, assistant, firstResult, secondResult, final]
        )

        let activity = AgentActivityBuilder.activity(for: assistant, in: conversation.messages)
        XCTAssertEqual(activity.reasoning.map(\.detail), ["实际推理摘要"])
        XCTAssertEqual(activity.tools.count, 2)
        XCTAssertEqual(activity.tools[0].result, "找到 2 条题录")
        XCTAssertEqual(activity.tools[0].status, .completed)
        XCTAssertEqual(activity.tools[1].status, .failed)
        XCTAssertTrue(activity.needsAttention)
        XCTAssertEqual(AgentActivityBuilder.orphanToolMessages(in: conversation.messages), [])

        let withoutReasoning = AgentActivityBuilder.activity(
            for: assistant, in: conversation.messages, reasoningVisible: false
        )
        XCTAssertTrue(withoutReasoning.reasoning.isEmpty)
        XCTAssertEqual(withoutReasoning.tools.count, 2)
    }

    func testNoReasoningMeansNoFabricatedThinking() {
        let assistant = AgentMessage(role: .assistant, content: "回答")
        let activity = AgentActivityBuilder.activity(for: assistant, in: [assistant])
        XCTAssertTrue(activity.reasoning.isEmpty)
        XCTAssertTrue(activity.isEmpty)
    }

    func testLegacyOrphanToolMessageRemainsVisible() {
        let assistant = AgentMessage(role: .assistant, content: "旧回答")
        let orphan = AgentMessage(role: .tool, content: "旧结果", toolCallID: "missing", toolName: "read_paper")
        let messages = [assistant, orphan]
        XCTAssertEqual(AgentActivityBuilder.orphanToolMessages(in: messages).map(\.id), [orphan.id])
        let item = AgentActivityBuilder.standalone(message: orphan)
        XCTAssertEqual(item.title, "阅读论文文本")
        XCTAssertEqual(item.result, "旧结果")
    }

    func testSavedNoteLocatorReadsRealArtifactIDOnly() {
        let id = UUID()
        let results = ["用户已批准一次。已追加笔记，产物 ID：\(id.uuidString)。没有覆盖原有内容。", "其他结果"]
        XCTAssertEqual(SavedNoteLocator.artifactIDs(in: results), [id])
        XCTAssertTrue(SavedNoteLocator.artifactIDs(in: ["没有 ID"]).isEmpty)
    }

    func testLivePhaseUsesApprovalAndToolState() {
        let state = AgentRunState(conversationID: UUID())
        state.isRunning = true
        XCTAssertEqual(AgentActivityBuilder.phaseTitle(state: state), "等待模型响应…")
        state.steps.append(AgentTaskStep(id: "1", title: "检索 Crossref 文献", detail: "aspirin", status: .running))
        XCTAssertEqual(AgentActivityBuilder.phaseTitle(state: state), "检索 Crossref 文献…")
        state.steps[0].status = .failed
        XCTAssertEqual(AgentActivityBuilder.phaseTitle(state: state), "检索 Crossref 文献失败")
        state.streamingText = "正在输出"
        XCTAssertEqual(AgentActivityBuilder.phaseTitle(state: state), "检索 Crossref 文献失败")
    }
}
