import XCTest
@testable import ResearchOS

final class MissionStartAndInterruptTests: XCTestCase {
    func testStartConfirmationDefaultsCodeOffAndNetworkDisabled() {
        let request = MissionStartConfirmation.make(
            question: "调研",
            profileID: nil,
            conversationID: nil,
            approvalMode: "automatic",
            deliverables: .init()
        )
        XCTAssertFalse(request.authorization.executeCode)
        XCTAssertFalse(request.authorization.networkForCode)
        XCTAssertTrue(request.authorization.literatureSearch)
        XCTAssertTrue(request.authorization.writeNotes)

        let manual = MissionStartConfirmation.make(
            question: "调研", profileID: nil, conversationID: nil,
            approvalMode: "manual", deliverables: .init()
        )
        XCTAssertFalse(manual.authorization.writeNotes)
        XCTAssertFalse(manual.authorization.existingDataAnalysis)
    }

    func testInterruptImpactUsesRealMissionState() {
        var mission = ResearchMission(question: "q")
        var done = MissionTask(title: "完成", kind: .literatureSearch, instruction: "检索")
        done.status = .succeeded
        var running = MissionTask(title: "运行中", kind: .dataAnalysis, instruction: "分析")
        running.status = .running
        mission.tasks = [done, running]
        mission.artifacts = [MissionArtifact(name: "report", relativePath: "report/report.md", kind: "md")]
        let impact = InterruptImpact.from(mission: mission)
        XCTAssertEqual(impact.completedSteps, 1)
        XCTAssertEqual(impact.totalSteps, 2)
        XCTAssertEqual(impact.runningSteps, ["运行中"])
        XCTAssertEqual(impact.retainedArtifacts, ["report/report.md"])
        XCTAssertFalse(impact.canResume)
    }

    func testWorkflowImpactUsesRealNodeAndFileState() throws {
        let first = UUID(), second = UUID()
        let workflow = ResearchWorkflow(name: "筛选", nodes: [
            WorkflowNode(id: first, kind: "literature_search", title: "检索", x: 0, y: 0),
            WorkflowNode(id: second, kind: "data_analysis", title: "分析", x: 260, y: 0)
        ])
        var run = WorkflowRun(workflow: workflow)
        var done = WorkflowNodeRunState(nodeID: first, status: .succeeded)
        done.outputs["files"] = WorkflowValue(payload: .fileRefs([
            WorkflowFileRef(relativePath: "Artifacts/run/report.md", fileName: "report.md", byteCount: 12)
        ]))
        let running = WorkflowNodeRunState(nodeID: second, status: .running)
        run.nodeStates = [done, running]
        let impact = InterruptImpact.from(run: run, workflow: workflow, canResume: true)
        XCTAssertEqual(impact.completedSteps, 1)
        XCTAssertEqual(impact.totalSteps, 2)
        XCTAssertEqual(impact.runningSteps, ["分析"])
        XCTAssertEqual(impact.retainedArtifacts, ["Artifacts/run/report.md"])
        XCTAssertTrue(impact.canResume)
        XCTAssertNotNil(impact.resumeDetail)
    }

    func testCleanupOnlyAllowsExplicitTemporaryPaths() {
        let protected: Set<String> = ["report/report.md", "data/raw.csv", "evidence/evidence.json"]
        let candidates = [
            "tmp/cache.tmp", ".tmp/render.lock",
            "report/report.md", "data/raw.csv", "evidence/evidence.json",
            "report/draft.tmp", "../outside.tmp", "/tmp/absolute.tmp", "temp.bin"
        ]
        XCTAssertEqual(InterruptCleanupPolicy.removablePaths(from: candidates, protectedPaths: protected), ["tmp/cache.tmp", ".tmp/render.lock"])
    }
}
