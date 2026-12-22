import XCTest
@testable import ResearchOS

/// Build 11 archives predate missionRunID / feedback / lastRunID /
/// lastResultMessageID on ResearchMission and missionRunID / logicalPath /
/// restoredFromVersionID on MissionArtifact. The fixture mirrors the exact
/// key set observed in a real local build-11 workspace, so a missing default
/// here means a real archive would fail to open after upgrade.
@MainActor
final class Build11ArchiveCompatibilityTests: XCTestCase {
    /// 与 MissionStore 持久化时使用的编解码策略一致（ISO8601 字符串）。
    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func legacyMissionJSON(artifactCount: Int = 36) throws -> Data {
        let artifacts = (0..<artifactCount).map { index -> [String: Any] in
            [
                "createdAt": "2026-12-13T08:51:10Z",
                "id": UUID().uuidString,
                "kind": "json",
                "name": "literature-search-\(index).json",
                "relativePath": "Artifacts/Executions/E5798AC9-3E0F-4310-88B0-5B7CB7446DED/literature-search-\(index).json",
                "size": 25084 + index,
                "sha256": String(repeating: "a", count: 64),
                "taskID": "754CBABF-3719-4B6F-BDA7-B4DA60C3D5A7",
            ]
        }
        let task: [String: Any] = [
            "attempt": 0,
            "clientTaskID": "t1",
            "dependsOn": [],
            "finishedAt": "2026-12-13T09:06:37Z",
            "id": "F70E83E2-2001-46F3-9823-C3A250BBCA4D",
            "instruction": "输入：研究问题“LLM如何利用Transformer辅助分子逆向合成”。",
            "kind": "literature_search",
            "outputFiles": ["Artifacts/Executions/6B14F7FC/literature-search.json"],
            "outputSummary": "完成",
            "requiredCapability": "research",
            "startedAt": "2026-12-13T09:06:23Z",
            "status": "succeeded",
            "title": "检索Transformer逆合成方法文献",
            "usage": [
                "estimatedCost": 0, "inputCharacters": 0, "modelCalls": 0,
                "outputCharacters": 0, "unknownCostCalls": 0,
            ],
        ]
        let event: [String: Any] = [
            "date": "2026-12-13T09:06:37Z",
            "detail": "任务完成",
            "id": UUID().uuidString,
            "kind": "task_finished",
            "taskID": "F70E83E2-2001-46F3-9823-C3A250BBCA4D",
            "title": "检索完成",
        ]
        let mission: [String: Any] = [
            "artifacts": artifacts,
            "authorization": [
                "executeCode": false, "existingDataAnalysis": true,
                "installPackages": false, "literatureSearch": true,
                "networkForCode": false, "writeNotes": true,
            ],
            "budget": ["maxCost": 5, "maxModelCalls": 200, "maxWallClockMinutes": 60],
            "createdAt": "2026-12-13T08:50:00Z",
            "datasetIDs": [],
            "events": [event],
            "id": UUID().uuidString,
            "paperIDs": [],
            "pauseMessage": NSNull(),
            "pauseReason": "repeatedFailure",
            "projectID": UUID().uuidString,
            "question": "LLM如何利用Transformer辅助分子逆向合成",
            "selectionForkIDs": [],
            "status": "running",
            "tasks": [task],
            "updatedAt": "2026-12-13T09:06:37Z",
            "usage": [
                "estimatedCost": 0, "inputCharacters": 0, "modelCalls": 3,
                "outputCharacters": 0, "unknownCostCalls": 0,
            ],
            "workflowID": NSNull(),
            "workspaceDirectory": "Missions/0F3E6B5C",
        ]
        return try JSONSerialization.data(withJSONObject: [mission], options: [.prettyPrinted])
    }

    func testBuild11MissionDecodesWithAllNewFieldsDefaulted() throws {
        let mission = try makeDecoder().decode([ResearchMission].self, from: legacyMissionJSON()).first
        let decoded = try XCTUnwrap(mission)
        XCTAssertEqual(decoded.artifacts.count, 36, "旧档产物不能丢失")
        XCTAssertEqual(decoded.status, .running)
        XCTAssertEqual(decoded.pauseReason, .repeatedFailure)
        XCTAssertEqual(decoded.tasks.count, 1)
        XCTAssertEqual(decoded.tasks.first?.title, "检索Transformer逆合成方法文献")
        XCTAssertEqual(decoded.events.count, 1)

        // New fields must default, not throw.
        XCTAssertNil(decoded.lastRunID)
        XCTAssertNil(decoded.lastResultMessageID)
        XCTAssertTrue(decoded.feedback.isEmpty)
        for artifact in decoded.artifacts {
            XCTAssertNil(artifact.missionRunID)
            XCTAssertNil(artifact.restoredFromVersionID)
            XCTAssertEqual(
                artifact.logicalPath, artifact.relativePath,
                "旧档 logicalPath 必须回退到 relativePath，版本组才可工作"
            )
            XCTAssertFalse(artifact.category == .other && artifact.relativePath.isEmpty)
        }
    }

    func testBuild11MissionRoundTripAfterUpgradePreservesData() throws {
        let original = try XCTUnwrap(
            makeDecoder().decode([ResearchMission].self, from: legacyMissionJSON()).first
        )
        let reloaded = try makeDecoder().decode(
            ResearchMission.self,
            from: makeEncoder().encode(original)
        )
        XCTAssertEqual(reloaded.artifacts.count, original.artifacts.count)
        XCTAssertEqual(reloaded.tasks.first?.outputFiles, original.tasks.first?.outputFiles)
        XCTAssertEqual(reloaded.question, original.question)
        XCTAssertEqual(reloaded.events.first?.detail, original.events.first?.detail)
        XCTAssertEqual(reloaded.artifacts.first?.logicalPath, original.artifacts.first?.relativePath)

        // Upgrade + a feedback write must not disturb the legacy artifact list.
        var upgraded = reloaded
        MissionFeedbackLibrary.upsert(rating: "up", reason: "可用", runID: nil, into: &upgraded)
        let afterFeedback = try makeDecoder().decode(
            ResearchMission.self,
            from: makeEncoder().encode(upgraded)
        )
        XCTAssertEqual(afterFeedback.artifacts.count, 36)
        XCTAssertEqual(afterFeedback.feedback.count, 1)
        XCTAssertEqual(afterFeedback.artifacts.first?.logicalPath, original.artifacts.first?.relativePath)
    }

    /// Runs only when the developer machine still has a real build-11 archive;
    /// skipped elsewhere so CI does not depend on local user data.
    func testRealLocalBuild11ArchiveOpensWithoutDataLossOrQuarantine() throws {
        let source = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Aetheris/Workspace/missions.json")
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw XCTSkip("本机没有 build 11 真档，跳过真实存档验证")
        }
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("build11-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let copied = sandbox.appendingPathComponent("missions.json")
        try FileManager.default.copyItem(at: source, to: copied)

        let before = try JSONSerialization.jsonObject(
            with: Data(contentsOf: copied)
        ) as? [[String: Any]] ?? []
        let store = MissionStore(storageDirectory: sandbox)
        XCTAssertEqual(store.missions.count, before.count, "真档任务数不能减少")
        XCTAssertNil(store.lastError, "真档不能被判为损坏而隔离")
        XCTAssertFalse(
            (try FileManager.default.contentsOfDirectory(atPath: sandbox.path))
                .contains { $0.hasPrefix("missions-corrupt-") },
            "真档不能被移动到隔离文件"
        )
        for (index, mission) in store.missions.enumerated() {
            let legacyArtifacts = before[index]["artifacts"] as? [Any] ?? []
            XCTAssertEqual(mission.artifacts.count, legacyArtifacts.count)
            XCTAssertEqual(mission.feedback.count, 0)
            XCTAssertNil(mission.lastRunID)
        }

        // Re-saving the upgraded archive must keep every legacy artifact.
        store.upsert(store.missions[0])
        let reopened = MissionStore(storageDirectory: sandbox)
        let legacyFirst = before.first?["artifacts"] as? [Any] ?? []
        XCTAssertEqual(reopened.missions.first?.artifacts.count, legacyFirst.count)
        XCTAssertNil(reopened.lastError)
    }
}
