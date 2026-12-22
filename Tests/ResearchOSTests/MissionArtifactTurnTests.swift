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
        XCTAssertNil(artifact.missionRunID)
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

    func testRunAndResultMessageOwnershipPreventsRetryReusingOldArtifacts() throws {
        let conversation = UUID()
        let turn = UUID()
        let firstRun = UUID(), secondRun = UUID()
        let firstResult = UUID(), secondResult = UUID()
        let first = MissionArtifact(
            name: "first.pdf", relativePath: "report.pdf", kind: "pdf",
            missionRunID: firstRun, conversationID: conversation,
            sourceTurnID: turn, sourceMessageID: firstResult
        )
        let second = MissionArtifact(
            name: "second.pdf", relativePath: "report.pdf", kind: "pdf",
            missionRunID: secondRun, conversationID: conversation,
            sourceTurnID: turn, sourceMessageID: secondResult
        )
        var mission = ResearchMission(question: "q")
        mission.artifacts = [first, second]
        mission.lastRunID = secondRun
        mission.lastResultMessageID = secondResult

        XCTAssertEqual(MissionArtifactLibrary.artifacts(
            for: turn, conversationID: conversation, resultMessageID: firstResult, in: mission
        ).map(\.name), ["first.pdf"])
        XCTAssertEqual(MissionArtifactLibrary.artifacts(
            for: turn, conversationID: conversation, resultMessageID: secondResult, in: mission
        ).map(\.name), ["second.pdf"])
        XCTAssertEqual(MissionArtifactLibrary.artifacts(
            for: turn, conversationID: conversation, runID: secondRun, in: mission
        ).map(\.name), ["second.pdf"])
        XCTAssertEqual(MissionArtifactLibrary.artifacts(
            for: turn, conversationID: conversation, in: mission
        ).count, 1, "same relative path is deduped in legacy turn fallback")
    }

    func testMissionFeedbackAndRunPointersDecodeFromLegacyMission() throws {
        let mission = ResearchMission(question: "q")
        let data = try JSONEncoder().encode(mission)
        let decoded = try JSONDecoder().decode(ResearchMission.self, from: data)
        XCTAssertTrue(decoded.feedback.isEmpty)
        XCTAssertNil(decoded.lastRunID)
        XCTAssertNil(decoded.lastResultMessageID)
        var updated = decoded
        updated.feedback.append(MissionFeedback(rating: "down", reason: "缺少图表"))
        let saved = try JSONEncoder().encode(updated)
        let reloaded = try JSONDecoder().decode(ResearchMission.self, from: saved)
        XCTAssertEqual(reloaded.feedback.first?.reason, "缺少图表")
    }

    func testFeedbackUpsertPersistsAndSummarizesByRun() throws {
        let firstRun = UUID(), secondRun = UUID(), artifact = UUID()
        var mission = ResearchMission(question: "q")
        MissionFeedbackLibrary.upsert(rating: "down", reason: "缺少图表", runID: firstRun, into: &mission)
        MissionFeedbackLibrary.upsert(rating: "down", reason: "缺少图表和原始数据", runID: firstRun, into: &mission)
        MissionFeedbackLibrary.upsert(rating: "up", reason: "", runID: secondRun, artifactID: artifact, into: &mission)
        XCTAssertEqual(mission.feedback.count, 2, "same run-level feedback is updated, not duplicated")
        XCTAssertEqual(MissionFeedbackLibrary.summary(mission.feedback, runID: firstRun).down, 1)
        XCTAssertEqual(MissionFeedbackLibrary.summary(mission.feedback, runID: firstRun).reasons, 1)
        XCTAssertEqual(MissionFeedbackLibrary.summary(mission.feedback, artifactID: artifact).up, 1)

        let reloaded = try JSONDecoder().decode(ResearchMission.self, from: JSONEncoder().encode(mission))
        XCTAssertEqual(reloaded.feedback.count, 2)
        XCTAssertEqual(reloaded.feedback.first?.reason, "缺少图表和原始数据")
    }

    func testVersionRestoreCreatesNewFileAndPreservesHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("report"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let v1URL = root.appendingPathComponent("report/report-v1.md")
        let v2URL = root.appendingPathComponent("report/report-v2.md")
        try "first".write(to: v1URL, atomically: true, encoding: .utf8)
        try "second".write(to: v2URL, atomically: true, encoding: .utf8)
        let first = MissionArtifact(
            name: "report.md", relativePath: "report/report-v1.md", kind: "md",
            sha256: "old", category: .reportDocument, logicalPath: "report/report.md"
        )
        let second = MissionArtifact(
            name: "report.md", relativePath: "report/report-v2.md", kind: "md",
            category: .reportDocument, logicalPath: "report/report.md"
        )
        var mission = ResearchMission(question: "q")
        mission.artifacts = [first, second]
        XCTAssertEqual(MissionArtifactLibrary.versions(of: first, in: mission).count, 2)

        let result = try MissionArtifactVersioning.restore(first, in: &mission, directory: root, reason: "恢复图表更完整的一版")
        XCTAssertNotEqual(result.relativePath, first.relativePath)
        XCTAssertNotEqual(result.relativePath, second.relativePath)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root.path + "/" + result.relativePath), encoding: .utf8), "first")
        XCTAssertEqual(try String(contentsOf: v2URL, encoding: .utf8), "second")
        XCTAssertEqual(result.artifact.restoredFromVersionID, first.id)
        XCTAssertEqual(result.artifact.logicalPath, "report/report.md")
        XCTAssertNotNil(result.artifact.sha256)
        XCTAssertEqual(mission.events.last?.kind, "artifact_version_restored")
        XCTAssertEqual(mission.artifacts.count, 3)

        let comparison = try MissionArtifactVersioning.compare(previous: second, current: first, directory: root)
        XCTAssertEqual(comparison.previousText, "second")
        XCTAssertEqual(comparison.currentText, "first")
        XCTAssertGreaterThan(comparison.addedLines + comparison.removedLines, 0)

        let reloaded = try JSONDecoder().decode(ResearchMission.self, from: JSONEncoder().encode(mission))
        XCTAssertEqual(reloaded.artifacts.last?.restoredFromVersionID, first.id)
        XCTAssertEqual(reloaded.artifacts.last?.logicalPath, "report/report.md")
    }

    func testVersionRestoreRejectsMissingProtectedAndShortReason() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = MissionArtifact(name: "gone", relativePath: "report/gone.md", kind: "md")
        var mission = ResearchMission(question: "q")
        XCTAssertThrowsError(try MissionArtifactVersioning.restore(missing, in: &mission, directory: root, reason: "恢复旧版")) {
            XCTAssertEqual($0 as? MissionArtifactVersionError, .sourceMissing)
        }
        let evidence = MissionArtifact(name: "raw", relativePath: "evidence/raw.json", kind: "json", category: .evidenceData)
        XCTAssertThrowsError(try MissionArtifactVersioning.restore(evidence, in: &mission, directory: root, reason: "覆盖证据")) {
            XCTAssertEqual($0 as? MissionArtifactVersionError, .frozenOrProtected)
        }
        let reportURL = root.appendingPathComponent("report.md")
        try "report".write(to: reportURL, atomically: true, encoding: .utf8)
        let report = MissionArtifact(name: "report", relativePath: "report.md", kind: "md")
        XCTAssertThrowsError(try MissionArtifactVersioning.restore(report, in: &mission, directory: root, reason: "x")) {
            XCTAssertEqual($0 as? MissionArtifactVersionError, .readFailed)
        }
    }

    func testRunSnapshotArchivesOldBytesBeforeOverwriteAndRestoresLinkWhenUnchanged() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("report"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("report/report.md")
        try "old bytes".write(to: url, atomically: true, encoding: .utf8)
        let run = UUID()
        let original = MissionArtifact(name: "report", relativePath: "report/report.md", kind: "md")
        var mission = ResearchMission(question: "q")
        mission.artifacts = [original]

        let snapshots = MissionArtifactVersioning.beginRunSnapshots(mission: &mission, directory: root, runID: run)
        let archived = try XCTUnwrap(mission.artifacts.first?.relativePath)
        XCTAssertNotEqual(archived, "report/report.md")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root.path + "/" + archived), encoding: .utf8), "old bytes")
        MissionArtifactVersioning.finishRunSnapshots(mission: &mission, directory: root, snapshots: snapshots)
        XCTAssertEqual(mission.artifacts.first?.relativePath, "report/report.md")

        let changedRun = UUID()
        let changedOriginal = MissionArtifact(name: "report", relativePath: "report/report.md", kind: "md")
        mission.artifacts = [changedOriginal]
        let changedSnapshots = MissionArtifactVersioning.beginRunSnapshots(mission: &mission, directory: root, runID: changedRun)
        try "new bytes".write(to: url, atomically: true, encoding: .utf8)
        MissionArtifactVersioning.finishRunSnapshots(mission: &mission, directory: root, snapshots: changedSnapshots)
        XCTAssertTrue(mission.artifacts.first?.relativePath.contains("versions/") == true)
        let preservedPath = try XCTUnwrap(mission.artifacts.first?.relativePath)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: root.path + "/" + preservedPath), encoding: .utf8), "old bytes")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "new bytes")
    }

    func testOversizedDeliverableSkipsSnapshotButRecordsAuditEvent() throws {
        // Review P1-1: files above the 20 MB snapshot cap must not be skipped
        // silently — the run may overwrite them, so the mission records why the
        // version history will be missing.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("report"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("report/big.csv")
        try Data(count: 20_000_001).write(to: url)
        let run = UUID()
        var mission = ResearchMission(question: "q")
        mission.artifacts = [MissionArtifact(name: "big", relativePath: "report/big.csv", kind: "csv")]

        let snapshots = MissionArtifactVersioning.beginRunSnapshots(mission: &mission, directory: root, runID: run)
        XCTAssertTrue(snapshots.isEmpty, "超限文件不归档")
        XCTAssertEqual(mission.artifacts.first?.relativePath, "report/big.csv", "链接保持原样")
        let event = try XCTUnwrap(mission.events.last)
        XCTAssertEqual(event.kind, "snapshot_skipped_too_large")
        XCTAssertTrue(event.detail.contains("report/big.csv"))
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
