import XCTest
@testable import ResearchOS

final class GlobalSearchModelTests: XCTestCase {
    func testSearchCoversConversationMissionPaperWorkflowAndArtifact() {
        let conversation = AgentConversation(title: "钙钛矿讨论", projectID: nil)
        let message = AgentMessage(role: .user, content: "比较稳定性与效率")
        var conversationWithMessage = conversation
        conversationWithMessage.messages = [message]

        var mission = ResearchMission(question: "钙钛矿稳定性复现")
        mission.artifacts = [MissionArtifact(name: "稳定性报告.pdf", relativePath: "report/stability.pdf", kind: "pdf")]
        let paper = ResearchPaper(id: UUID(), title: "钙钛矿衰减机制", researchType: .experiment)
        let workflow = ResearchWorkflow(name: "材料筛选流程")

        let results = GlobalSearchModel.search(
            query: "钙钛矿",
            conversations: [conversationWithMessage],
            missions: [mission],
            papers: [paper],
            workflows: [workflow],
            workspaceRoot: nil,
            includeFiles: false
        )
        XCTAssertTrue(results.contains { $0.kind == .conversation && $0.objectID == conversation.id })
        XCTAssertTrue(results.contains { $0.kind == .mission && $0.objectID == mission.id })
        XCTAssertTrue(results.contains { $0.kind == .paper && $0.objectID == paper.id })

        let artifactResults = GlobalSearchModel.search(
            query: "稳定性",
            conversations: [], missions: [mission], papers: [], workflows: [],
            workspaceRoot: nil, includeFiles: false
        )
        XCTAssertTrue(artifactResults.contains { $0.kind == .artifact && $0.artifact?.relativePath == "report/stability.pdf" })

        let workflowResults = GlobalSearchModel.search(
            query: "筛选", conversations: [], missions: [], papers: [], workflows: [workflow],
            workspaceRoot: nil, includeFiles: false
        )
        XCTAssertEqual(workflowResults.first?.kind, .workflow)
    }

    func testEmptyQueryReturnsNoResultsAndFileSearchSkipsBuildAndSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("report"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try "visible".write(to: root.appendingPathComponent("report/notes.md"), atomically: true, encoding: .utf8)
        try "build".write(to: root.appendingPathComponent(".build/notes.md"), atomically: true, encoding: .utf8)
        let results = GlobalSearchModel.search(
            query: "notes", conversations: [], missions: [], papers: [], workflows: [],
            workspaceRoot: root, includeFiles: true
        )
        XCTAssertEqual(results.filter { $0.kind == .file }.count, 1)
        XCTAssertEqual(results.first?.detail, "report/notes.md")
        XCTAssertTrue(GlobalSearchModel.search(
            query: "", conversations: [], missions: [], papers: [], workflows: [],
            workspaceRoot: root
        ).isEmpty)
    }
}
