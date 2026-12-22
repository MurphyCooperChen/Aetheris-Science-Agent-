import XCTest
@testable import ResearchOS

@MainActor
final class AgentMemoryLayerTests: XCTestCase {
    private var temporaryRoots: [URL] = []

    override func tearDown() {
        temporaryRoots.forEach { try? FileManager.default.removeItem(at: $0) }
        temporaryRoots = []
        super.tearDown()
    }

    private func makeEnvironment(
        missionID: UUID? = nil,
        createWorkspace: Bool = true,
        budget: Int = 12_000
    ) throws -> (base: URL, workspace: URL, global: URL, gate: WorkspaceWriteGate, layer: AgentMemoryLayer) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-memory-\(UUID().uuidString)", isDirectory: true)
        temporaryRoots.append(base)
        let workspace = base.appendingPathComponent("Workspace", isDirectory: true)
        let global = base.appendingPathComponent("Global", isDirectory: true)
        if createWorkspace {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: global, withIntermediateDirectories: true)
        let gate = WorkspaceWriteGate()
        let layer = AgentMemoryLayer(
            workspaceRoot: workspace,
            missionID: missionID,
            globalRoot: global,
            writeGate: gate,
            characterBudget: budget
        )
        return (base, workspace, global, gate, layer)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testMissingLegacyMemoryReturnsEmptyWithoutCreatingWorkspaceOrThrowing() throws {
        let env = try makeEnvironment(createWorkspace: false)
        let context = env.layer.loadContext()
        XCTAssertEqual(context.text, "")
        XCTAssertTrue(context.blocks.isEmpty)
        XCTAssertFalse(context.truncated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.workspace.path))
        XCTAssertThrowsError(try env.layer.readTopic(relativePath: "notes/a.md"))
    }

    func testThreeLayersAreConcatenatedWideToNarrowAndNotesAreNotPreloaded() throws {
        let missionID = UUID()
        let env = try makeEnvironment(missionID: missionID)
        try write("GLOBAL_INDEX", to: env.global.appendingPathComponent("AGENTS.md"))
        try write("PROJECT_INDEX", to: env.workspace.appendingPathComponent("PROJECT_MEMORY.md"))
        try write("MISSION_INDEX", to: env.workspace
            .appendingPathComponent("Missions/\(missionID.uuidString)/MEMORY.md"))
        try write("PRIVATE_NOTE_BODY", to: env.workspace.appendingPathComponent("notes/topic.md"))

        let context = env.layer.loadContext()
        let globalRange = try XCTUnwrap(context.text.range(of: "GLOBAL_INDEX"))
        let projectRange = try XCTUnwrap(context.text.range(of: "PROJECT_INDEX"))
        let missionRange = try XCTUnwrap(context.text.range(of: "MISSION_INDEX"))
        XCTAssertLessThan(globalRange.lowerBound, projectRange.lowerBound)
        XCTAssertLessThan(projectRange.lowerBound, missionRange.lowerBound)
        XCTAssertEqual(context.blocks.map(\.scope), [.global, .project, .mission])
        XCTAssertFalse(context.text.contains("PRIVATE_NOTE_BODY"))

        let topic = try env.layer.readTopic(relativePath: "notes/topic.md")
        XCTAssertEqual(topic, "PRIVATE_NOTE_BODY")
    }

    func testCharacterBudgetTruncatesAndNeverExceedsLimit() throws {
        let env = try makeEnvironment(budget: 100)
        try write(String(repeating: "全", count: 500), to: env.global.appendingPathComponent("AGENTS.md"))
        try write("PROJECT_SHOULD_NOT_FIT", to: env.workspace.appendingPathComponent("PROJECT_MEMORY.md"))

        let context = env.layer.loadContext()
        XCTAssertTrue(context.truncated)
        XCTAssertLessThanOrEqual(context.characterCount, 100)
        XCTAssertFalse(context.text.contains("PROJECT_SHOULD_NOT_FIT"))
    }

    func testTopicRejectsTraversalAbsolutePathsAndSymlinkEscape() throws {
        let env = try makeEnvironment()
        let outside = env.base.appendingPathComponent("outside-secret.md")
        try write("OUTSIDE", to: outside)
        try write("INSIDE", to: env.workspace.appendingPathComponent("notes/inside.md"))

        XCTAssertThrowsError(try env.layer.readTopic(relativePath: "../outside-secret.md"))
        XCTAssertThrowsError(try env.layer.readTopic(relativePath: "/etc/passwd"))
        XCTAssertThrowsError(try env.layer.readTopic(relativePath: "notes/../../outside-secret.md"))

        try FileManager.default.createSymbolicLink(
            at: env.workspace.appendingPathComponent("escape-link"),
            withDestinationURL: outside
        )
        XCTAssertThrowsError(try env.layer.readTopic(relativePath: "escape-link"))

        try FileManager.default.createSymbolicLink(
            at: env.workspace.appendingPathComponent("notes/escape-dir"),
            withDestinationURL: env.base
        )
        XCTAssertThrowsError(try env.layer.readTopic(relativePath: "notes/escape-dir/outside-secret.md"))
    }

    func testApproveWritesIndexAnd0600DetailPreservingManualSection() throws {
        let env = try makeEnvironment()
        let previous = """
        # 项目记忆

        ## 手工补充

        人工约束：不要覆盖这一段。
        """
        try write(previous, to: env.workspace.appendingPathComponent("PROJECT_MEMORY.md"))
        let conversationID = UUID()
        let proposal = try env.layer.propose(AgentMemoryProposal(
            type: .feedback,
            summary: "优先使用统计图表",
            detail: "图中同时展示置信区间。",
            target: .project,
            sourceConversationID: conversationID
        ))

        let pendingURL = env.workspace
            .appendingPathComponent(".aetheris-memory/proposals.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path))
        XCTAssertTrue(try String(contentsOf: pendingURL, encoding: .utf8).contains(proposal.id.uuidString))
        XCTAssertEqual(try String(contentsOf: env.workspace.appendingPathComponent("PROJECT_MEMORY.md"), encoding: .utf8), previous)

        let approved = try env.layer.approve(proposal)
        XCTAssertEqual(approved.status, .approved)
        let index = try String(contentsOf: env.workspace.appendingPathComponent("PROJECT_MEMORY.md"), encoding: .utf8)
        XCTAssertTrue(index.contains("优先使用统计图表"))
        XCTAssertTrue(index.contains("## 手工补充"))
        XCTAssertTrue(index.contains("人工约束：不要覆盖这一段。"))
        XCTAssertLessThan(try XCTUnwrap(index.range(of: "优先使用统计图表")).lowerBound,
                          try XCTUnwrap(index.range(of: "## 手工补充")).lowerBound)

        let detailURL = env.workspace
            .appendingPathComponent("notes/memory-\(proposal.id.uuidString).md")
        let detail = try String(contentsOf: detailURL, encoding: .utf8)
        XCTAssertTrue(detail.contains("图中同时展示置信区间。"))
        XCTAssertTrue(detail.contains(conversationID.uuidString))
        let attributes = try FileManager.default.attributesOfItem(atPath: detailURL.path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
        XCTAssertThrowsError(try env.layer.approve(proposal))
    }

    func testRejectKeepsProposalPendingStoreButNeverWritesFormalMemory() throws {
        let env = try makeEnvironment()
        let proposal = try env.layer.propose(AgentMemoryProposal(
            type: .user, summary: "不采纳的偏好", detail: "secret-free", target: .project
        ))
        let rejected = try env.layer.reject(proposal.id)
        XCTAssertEqual(rejected.status, .rejected)
        XCTAssertTrue(env.layer.pendingProposals.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: env.workspace.appendingPathComponent("PROJECT_MEMORY.md").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: env.workspace.appendingPathComponent("notes").path
        ))
        XCTAssertThrowsError(try env.layer.reject(proposal.id))
    }

    func testSuspendedWriteGateBlocksApproval() throws {
        let env = try makeEnvironment()
        let proposal = try env.layer.propose(AgentMemoryProposal(summary: "待批准", target: .project))
        env.gate.suspend()
        XCTAssertThrowsError(try env.layer.approve(proposal.id)) { error in
            XCTAssertEqual(error as? AgentMemoryError, .writeGateInactive)
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: env.workspace.appendingPathComponent("PROJECT_MEMORY.md").path
        ))
    }

    func testMissionProposalUsesOwnUUIDEvenWhenLayerHasNoCurrentMission() throws {
        let env = try makeEnvironment()
        let missionID = UUID()
        let proposal = try env.layer.propose(AgentMemoryProposal(
            type: .project, summary: "任务决定", target: .mission(missionID)
        ))
        let approved = try env.layer.approve(proposal.id)
        XCTAssertEqual(approved.target.missionID, missionID)
        let missionDirectory = env.workspace.appendingPathComponent("Missions/\(missionID.uuidString)")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: missionDirectory.appendingPathComponent("MEMORY.md").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: env.workspace.appendingPathComponent("PROJECT_MEMORY.md").path
        ))
    }

    func testGlobalCannotBeProposalTargetAndMissionRequiresUUID() throws {
        let env = try makeEnvironment()
        XCTAssertThrowsError(try env.layer.propose(AgentMemoryProposal(
            summary: "禁止全局写入", target: AgentMemoryTarget(scope: .global)
        )))
        XCTAssertThrowsError(try env.layer.propose(AgentMemoryProposal(
            summary: "缺少任务", target: AgentMemoryTarget(scope: .mission)
        )))
    }

    func testPendingProposalsAndDecisionsSurviveReload() throws {
        let env = try makeEnvironment()
        let approved = try env.layer.propose(AgentMemoryProposal(summary: "批准我", target: .project))
        let pending = try env.layer.propose(AgentMemoryProposal(summary: "保留待审", target: .project))
        _ = try env.layer.approve(approved.id)

        let reloaded = AgentMemoryLayer(
            workspaceRoot: env.workspace,
            globalRoot: env.global,
            writeGate: env.gate
        )
        XCTAssertEqual(Set(reloaded.allProposals.map(\.id)), [approved.id, pending.id])
        XCTAssertEqual(reloaded.pendingProposals.map(\.id), [pending.id])
        XCTAssertNoThrow(try reloaded.reject(pending.id))
    }

    func testLegacyProposalJSONUsesDefaultsAndStringTargetDecodes() throws {
        let json = """
        {"id":"\(UUID().uuidString)","summary":"旧记录","target":{"scope":"project"}}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let proposal = try decoder.decode(AgentMemoryProposal.self, from: Data(json.utf8))
        XCTAssertEqual(proposal.type, .project)
        XCTAssertEqual(proposal.status, .pending)
        XCTAssertEqual(proposal.target, .project)
        XCTAssertEqual(proposal.detail, "")
        XCTAssertNil(proposal.sourceConversationID)

        let stringTarget = #"{"summary":"旧目标","target":"project"}"#
        let legacy = try decoder.decode(AgentMemoryProposal.self, from: Data(stringTarget.utf8))
        XCTAssertEqual(legacy.target, .project)
    }

    func testRegistryFacingExecuteReadsTopicAndOnlyStagesProposal() throws {
        let env = try makeEnvironment()
        try write("TOPIC_BODY", to: env.global.appendingPathComponent("notes/rule.md"))
        let read = try env.layer.executeTool(
            name: "memory_read_topic",
            argumentsJSON: #"{"path":"notes/rule.md","scope":"global"}"#
        )
        XCTAssertEqual(read.content, "TOPIC_BODY")

        let write = try env.layer.executeTool(
            name: "propose_memory",
            argumentsJSON: #"{"type":"reference","summary":"参考文献","detail":"DOI 已核验","target":"project"}"#,
            context: AgentContext(projectID: UUID())
        )
        XCTAssertNotNil(write.proposal)
        XCTAssertEqual(env.layer.pendingProposals.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: env.workspace.appendingPathComponent("PROJECT_MEMORY.md").path
        ))
    }
}
