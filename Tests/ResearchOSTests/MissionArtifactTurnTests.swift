import XCTest
@testable import ResearchOS

final class MissionArtifactTurnTests: XCTestCase {
    func testLegacyArtifactDecodesWithoutTurnAndGetsCategory() throws {
        let json = """
        {"id":"\(UUID().uuidString)","name":"report.pdf","relativePath":"report/report.pdf","kind":"pdf","size":12}
        """
        let artifact = try JSONDecoder().decode(MissionArtifact.self, from: Data(json.utf8))
        XCTAssertNil(artifact.sourceTurnID)
        XCTAssertNil(artifact.conversationID)
        XCTAssertFalse(artifact.isPrimary)
        XCTAssertEqual(artifact.category, .reportDocument)
    }

    func testTwoTurnsDoNotShareArtifacts() {
        let conversation = UUID()
        let first = UUID()
        let second = UUID()
        let artifacts = [
            MissionArtifact(name: "one", relativePath: "report/one.md", kind: "md", conversationID: conversation, sourceTurnID: first),
            MissionArtifact(name: "two", relativePath: "report/two.md", kind: "md", conversationID: conversation, sourceTurnID: second),
            MissionArtifact(name: "old", relativePath: "old.md", kind: "md")
        ]
        let mission = ResearchMission(question: "q")
        var mutable = mission
        mutable.artifacts = artifacts
        XCTAssertEqual(MissionArtifactLibrary.artifacts(for: first, conversationID: conversation, in: mutable).map(\.name), ["one"])
        XCTAssertEqual(MissionArtifactLibrary.artifacts(for: second, conversationID: conversation, in: mutable).map(\.name), ["two"])
        XCTAssertEqual(MissionArtifactLibrary.artifacts(for: nil, conversationID: conversation, in: mutable, includeUnattached: true).map(\.name), ["old"])
    }

    func testEveryArtifactBeyondTwelveRemainsInFullCollection() {
        let turn = UUID()
        let artifacts = (0..<40).map { index in
            MissionArtifact(
                name: "file-\(index).txt",
                relativePath: "logs/file-\(index).txt",
                kind: "txt",
                sourceTurnID: turn,
                category: index.isMultiple(of: 2) ? .audit : .codeArchive
            )
        }
        let sorted = MissionArtifactLibrary.sort(artifacts)
        XCTAssertEqual(sorted.count, 40)
        XCTAssertEqual(Set(sorted.map(\.relativePath)).count, 40)
        let grouped = MissionArtifactLibrary.grouped(sorted)
        XCTAssertEqual(grouped.reduce(0) { $0 + $1.items.count }, 40)
    }

    func testSecureURLRejectsEscapeAndAbsolutePaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(MissionArtifactLibrary.secureURL(relativePath: "../outside.txt", directory: root))
        XCTAssertNil(MissionArtifactLibrary.secureURL(relativePath: "/tmp/outside.txt", directory: root))
        XCTAssertNil(MissionArtifactLibrary.secureURL(relativePath: "https://example.com/x", directory: root))
        let inside = try XCTUnwrap(MissionArtifactLibrary.secureURL(relativePath: "report/report.pdf", directory: root))
        XCTAssertTrue(inside.path.hasPrefix(root.path + "/"))
    }

    func testReconcileAddsOnlyNewOrChangedTrackedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("code"), withIntermediateDirectories: true)
        let oldURL = root.appendingPathComponent("old.txt")
        try "old".write(to: oldURL, atomically: true, encoding: .utf8)
        let lockURL = root.appendingPathComponent("temporary.lock")
        try "lock".write(to: lockURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let baseline = MissionArtifactLibrary.snapshot(directory: root)
        let newURL = root.appendingPathComponent("code/new-script.py")
        try "print('new')".write(to: newURL, atomically: true, encoding: .utf8)
        try "old changed".write(to: oldURL, atomically: true, encoding: .utf8)
        try "lock changed".write(to: lockURL, atomically: true, encoding: .utf8)
        let existing = [MissionArtifact(name: "old", relativePath: "old.txt", kind: "txt")]

        let added = MissionArtifactLibrary.reconcile(
            directory: root,
            baseline: baseline,
            existing: existing,
            conversationID: UUID(),
            sourceTurnID: UUID()
        )
        XCTAssertEqual(added.map(\.relativePath), ["code/new-script.py"])
        XCTAssertEqual(added.first?.category, .codeArchive)
        XCTAssertNotNil(added.first?.sourceTurnID)
    }

    func testWorkspaceArtifactsCollectAllAssistantStepsInTurn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let execution = root.appendingPathComponent("Artifacts/Executions/run", isDirectory: true)
        try FileManager.default.createDirectory(at: execution, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "one".write(to: execution.appendingPathComponent("literature-search.md"), atomically: true, encoding: .utf8)
        try "two".write(to: execution.appendingPathComponent("dataset-analysis.md"), atomically: true, encoding: .utf8)
        var first = AgentMessage(role: .assistant, content: "")
        first.toolCalls = [AgentToolCall(
            id: "1", name: "search_literature", argumentsJSON: "{}",
            artifactPaths: ["Artifacts/Executions/run/literature-search.md"]
        )]
        var last = AgentMessage(role: .assistant, content: "done")
        last.toolCalls = [AgentToolCall(
            id: "2", name: "analyze_dataset", argumentsJSON: "{}",
            artifactPaths: ["Artifacts/Executions/run/dataset-analysis.md"]
        )]
        let artifacts = MissionArtifactLibrary.workspaceArtifacts(for: [first, last], workspaceRoot: root)
        XCTAssertEqual(Set(artifacts.map(\.name)), ["literature-search.md", "dataset-analysis.md"])
    }

    func testTurnIDUsesLastUserMessageBeforeAssistant() {
        let user = AgentMessage(role: .user, content: "question")
        var assistant = AgentMessage(role: .assistant, content: "")
        assistant.toolCalls = [AgentToolCall(id: "1", name: "read_paper", argumentsJSON: "{}")]
        let final = AgentMessage(role: .assistant, content: "done")
        let messages = [user, assistant, final]
        XCTAssertEqual(MissionArtifactLibrary.turnID(forAssistantMessageID: final.id, in: messages), user.id)
    }
}
