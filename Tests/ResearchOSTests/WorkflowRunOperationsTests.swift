import XCTest
@testable import ResearchOS

@MainActor
final class WorkflowRunOperationsTests: XCTestCase {
    func testLegacyAnnotationsGroupsRunsAndSummariesDecodeDefaults() throws {
        let annotationID = UUID()
        let groupID = UUID()
        let runID = UUID()
        let workflowID = UUID()
        let nodeID = UUID()
        let json = """
        {
          "id": \(workflowID.uuidString.jsonQuoted),
          "name": "旧画布",
          "nodes": [{"id": \(nodeID.uuidString.jsonQuoted), "kind": "text_input", "title": "输入", "x": 0, "y": 0}],
          "edges": [],
          "groups": [{"id": \(groupID.uuidString.jsonQuoted), "title": "旧组", "nodeIDs": [\(nodeID.uuidString.jsonQuoted)], "tint": "gray"}],
          "annotations": [{"id": \(annotationID.uuidString.jsonQuoted), "text": "普通备注", "x": 1, "y": 2, "width": 180}],
          "viewport": {"scale": 1, "offsetX": 0, "offsetY": 0},
          "createdAt": "2026-12-15T00:00:00Z",
          "updatedAt": "2026-12-15T00:00:00Z",
          "version": 7
        }
        """
        let workflow = try WorkflowJSON.makeDecoder().decode(ResearchWorkflow.self, from: Data(json.utf8))
        XCTAssertEqual(workflow.groups.first?.executionBoundary, .parallel)
        XCTAssertEqual(workflow.annotations.first?.isExecutionConstraint, false)
        XCTAssertTrue(workflow.annotations.first?.targetNodeIDs.isEmpty == true)

        let runJSON = """
        {
          "id": \(runID.uuidString.jsonQuoted),
          "workflowID": \(workflowID.uuidString.jsonQuoted),
          "status": "failed",
          "startedAt": "2026-12-15T00:00:00Z",
          "workflowSnapshot": \(String(data: try WorkflowJSON.makeEncoder().encode(workflow), encoding: .utf8)!)
        }
        """
        let run = try WorkflowJSON.makeDecoder().decode(WorkflowRun.self, from: Data(runJSON.utf8))
        XCTAssertNil(run.parentRunID)
        XCTAssertNil(run.rootRunID)
        XCTAssertTrue(run.events.isEmpty)
        XCTAssertTrue(run.affectedNodeIDs.isEmpty)

        let summaryJSON = """
        {"id": \(runID.uuidString.jsonQuoted), "workflowID": \(workflowID.uuidString.jsonQuoted), "workflowName": "旧画布", "status": "failed", "startedAt": "2026-12-15T00:00:00Z"}
        """
        let summary = try WorkflowJSON.makeDecoder().decode(WorkflowRunSummary.self, from: Data(summaryJSON.utf8))
        XCTAssertEqual(summary.completedNodeCount, 0)
        XCTAssertEqual(summary.totalNodeCount, 0)
        XCTAssertNil(summary.parentRunID)
    }

    func testExecutionPlanKeepsVisualNotesAndParallelGroupsSemanticallyInert() throws {
        let a = node("a")
        let b = node("b")
        let group = WorkflowGroup(title: "视觉组", nodeIDs: [a.id, b.id], tint: "gray")
        let visual = WorkflowAnnotation(text: "只是备注", x: 0, y: 0, width: 100)
        let workflow = ResearchWorkflow(nodes: [a, b], groups: [group], annotations: [visual])
        let plan = try XCTUnwrap(try? WorkflowExecutionPlan.compile(workflow: workflow))
        XCTAssertTrue(plan.predecessors(of: b.id).isEmpty)
        XCTAssertTrue(plan.constraints(for: a.id).isEmpty)
        XCTAssertEqual(plan.levels.count, 1)
    }

    func testSerialGroupAddsOrderingWithoutDataEdgesAndConstraintsResolveGroupsAndDanglingIDs() throws {
        let a = node("a")
        let b = node("b")
        let c = node("c")
        let groupID = UUID()
        let group = WorkflowGroup(id: groupID, title: "串行", nodeIDs: [a.id, b.id, UUID()], tint: "blue", executionBoundary: .serial)
        let enabled = WorkflowAnnotation(
            text: "不得编造数据",
            x: 0, y: 0, width: 100,
            isExecutionConstraint: true,
            targetNodeIDs: [a.id, UUID()],
            targetGroupIDs: [groupID, UUID()]
        )
        let disabled = WorkflowAnnotation(text: "未启用", x: 0, y: 0, width: 100, isExecutionConstraint: false, targetNodeIDs: [c.id])
        let workflow = ResearchWorkflow(nodes: [a, b, c], groups: [group], annotations: [enabled, disabled])
        let plan = try WorkflowExecutionPlan.compile(workflow: workflow)
        XCTAssertEqual(plan.predecessors(of: b.id), [a.id])
        XCTAssertTrue(plan.predecessors(of: a.id).isEmpty)
        XCTAssertTrue(plan.predecessors(of: c.id).isEmpty)
        XCTAssertEqual(plan.constraints(for: a.id), ["不得编造数据"])
        XCTAssertEqual(plan.constraints(for: b.id), ["不得编造数据"])
        XCTAssertTrue(plan.constraints(for: c.id).isEmpty)
        XCTAssertEqual(workflow.edges.count, 0, "语义边界不能伪造数据端口连线")
    }

    func testSerialBoundaryCycleFailsCompilation() {
        let a = node("a")
        let b = node("b")
        let edge = WorkflowEdge(sourceNodeID: b.id, sourcePortID: "out", targetNodeID: a.id, targetPortID: "in")
        let group = WorkflowGroup(title: "串行", nodeIDs: [a.id, b.id], tint: "gray", executionBoundary: .serial)
        let workflow = ResearchWorkflow(nodes: [a, b], edges: [edge], groups: [group])
        XCTAssertThrowsError(try WorkflowExecutionPlan.compile(workflow: workflow)) { error in
            XCTAssertEqual(error as? WorkflowExecutionPlanError, .cycle)
        }
    }

    func testRerunImpactSetsAreExactAndIgnoreDanglingEdges() throws {
        let a = node("a")
        let b = node("b")
        let c = node("c")
        let d = node("d")
        let workflow = ResearchWorkflow(nodes: [a, b, c, d], edges: [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "out", targetNodeID: b.id, targetPortID: "in"),
            WorkflowEdge(sourceNodeID: b.id, sourcePortID: "out", targetNodeID: c.id, targetPortID: "in"),
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "out", targetNodeID: d.id, targetPortID: "in")
        ])
        let single = try XCTUnwrap(WorkflowRerunPlan(workflow: workflow, targetNodeID: b.id, scope: .nodeOnly))
        XCTAssertEqual(single.affectedNodeIDs, [b.id])
        let downstream = try XCTUnwrap(WorkflowRerunPlan(workflow: workflow, targetNodeID: b.id, scope: .downstream))
        XCTAssertEqual(Set(downstream.affectedNodeIDs), [b.id, c.id])
        XCTAssertEqual(downstream.downstreamNodeIDs, [c.id])
        XCTAssertEqual(Set(downstream.unrelatedNodeIDs), [a.id, d.id])
        XCTAssertNil(WorkflowRerunPlan(workflow: workflow, targetNodeID: UUID(), scope: .nodeOnly))
    }

    func testResumeEligibilityRejectsLiveSuccessfulAndUnverifiableRuns() {
        let a = node("a")
        let workflow = ResearchWorkflow(nodes: [a])
        var running = WorkflowRun(workflow: workflow, status: .running)
        XCTAssertFalse(WorkflowResumeAssessment.assess(run: running).canResume)
        var succeeded = WorkflowRun(workflow: workflow, status: .succeeded)
        succeeded.nodeStates = [WorkflowNodeRunState(nodeID: a.id, status: .succeeded, outputs: ["out": WorkflowValue(payload: .text("ok"))])]
        XCTAssertFalse(WorkflowResumeAssessment.assess(run: succeeded).canResume)

        var legacyFailed = WorkflowRun(workflow: workflow, status: .failed)
        XCTAssertFalse(WorkflowResumeAssessment.assess(run: legacyFailed).canResume)
        var recoverable = WorkflowRun(workflow: workflow, status: .interrupted)
        var state = WorkflowNodeRunState(nodeID: a.id, status: .succeeded, outputs: ["out": WorkflowValue(payload: .text("ok"))], cacheKey: "key")
        recoverable.nodeStates = [state, WorkflowNodeRunState(nodeID: UUID(), status: .failed)]
        let assessment = WorkflowResumeAssessment.assess(run: recoverable)
        XCTAssertTrue(assessment.canResume)
        XCTAssertEqual(assessment.completedNodeIDs, [a.id])

        var awaiting = recoverable
        awaiting.nodeStates.append(WorkflowNodeRunState(nodeID: a.id, status: .awaitingApproval))
        XCTAssertFalse(WorkflowResumeAssessment.assess(run: awaiting).canResume)
    }

    func testHistoricalProjectionHandlesMissingFieldsAndUsesSnapshotTitles() throws {
        let a = node("a")
        let removedID = UUID()
        let start = Date(timeIntervalSince1970: 1_000)
        let end = start.addingTimeInterval(12)
        var run = WorkflowRun(
            workflow: ResearchWorkflow(nodes: [a]),
            status: .failed,
            startedAt: start,
            finishedAt: end,
            nodeStates: [
                WorkflowNodeRunState(
                    nodeID: a.id,
                    status: .failed,
                    detail: "失败",
                    startedAt: start,
                    finishedAt: end,
                    outputs: ["report": WorkflowValue(payload: .markdown("真实输出"))],
                    log: ["第一行", "最后的日志"],
                    error: "错误"
                ),
                WorkflowNodeRunState(nodeID: removedID, status: .succeeded)
            ],
            parentRunID: UUID()
        )
        run.startedAt = Date(timeIntervalSince1970: 0)
        let projection = WorkflowRunTimelineProjection.project(run: run)
        XCTAssertNil(projection.startedAt)
        XCTAssertNil(projection.duration)
        XCTAssertFalse(projection.timingIsComplete)
        XCTAssertEqual(projection.nodes.count, 2)
        XCTAssertEqual(projection.nodes.first?.outputSummary, "真实输出")
        XCTAssertEqual(projection.nodes.first?.logSummary, "最后的日志")
        XCTAssertEqual(projection.nodes.last?.title, "已删除节点")
        XCTAssertEqual(projection.ticks.count, 6)
        XCTAssertTrue(projection.ticks.allSatisfy { $0.date == nil })
        XCTAssertEqual(projection.progressText, "完成 1/1 · 缓存 0")
    }

    func testCanvasCleansAnnotationTargetsWhenNodesDeleted() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let a = node("a")
        let b = node("b")
        let annotation = WorkflowAnnotation(text: "约束", x: 0, y: 0, width: 100, isExecutionConstraint: true, targetNodeIDs: [a.id, b.id])
        let workflow = ResearchWorkflow(nodes: [a, b], annotations: [annotation])
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store)
        canvas.select(nodeID: a.id)
        canvas.deleteSelection()
        XCTAssertEqual(canvas.workflow.annotations.first?.targetNodeIDs, [b.id])
    }

    private func node(_ title: String) -> WorkflowNode {
        WorkflowNode(kind: "text_input", title: title, x: 0, y: 0, inputs: [.input("in", "输入", .any, required: false)], outputs: [.output("out", "输出", .any)])
    }
}

private extension String {
    var jsonQuoted: String {
        let data = try! JSONEncoder().encode(self)
        return String(data: data, encoding: .utf8)!
    }
}
