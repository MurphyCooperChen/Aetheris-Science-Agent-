import XCTest
@testable import ResearchOS

@MainActor
final class AgentPlanCanvasBridgeTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    func testBatchGenerationPersistsMappingsAndIsIdempotentAcrossReload() async throws {
        let fixture = try makeFixture(stepCount: 3)
        let runtime = AgentRuntime(
            store: fixture.workspace,
            agentStore: fixture.agentStore,
            workflowStore: fixture.workflow
        )
        runtime.activeWorkflowID = fixture.graph.id
        let conversation = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first { $0.id == fixture.conversation.id })

        let first = try await runtime.generatePlanOnCanvas(conversation: conversation)
        XCTAssertTrue(first.didWrite)
        XCTAssertEqual(first.nodeIDs.count, 3)
        XCTAssertEqual(Set(first.nodeIDs).count, 3)

        let savedWorkflow = try XCTUnwrap(fixture.workflow.workflowForTesting(id: fixture.graph.id))
        XCTAssertEqual(savedWorkflow.nodes.count, 3)
        XCTAssertEqual(savedWorkflow.edges.count, 2)
        XCTAssertEqual(savedWorkflow.groups.first?.title, "保留分组")
        XCTAssertEqual(savedWorkflow.annotations.first?.text, "保留注释")
        XCTAssertEqual(savedWorkflow.viewport, WorkflowViewport(scale: 0.73, offsetX: 11, offsetY: 22))
        for step in fixture.plan.steps {
            let nodeID = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first?.plan?.steps.first { $0.id == step.id }?.canvasNodeID)
            XCTAssertEqual(nodeID, savedWorkflow.nodes.first { $0.parameters[AgentPlanCanvasBridge.sourceStepParameter]?.stringValue == step.id.uuidString }?.id)
            let canvas = AgentCanvasTools(store: fixture.workflow, workflowID: savedWorkflow.id)
            let readback = try canvas.readNode(idOrName: nodeID.uuidString)
            let data = try XCTUnwrap(readback.data(using: .utf8))
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let node = try XCTUnwrap(object["node"] as? [String: Any])
            XCTAssertEqual(node["source_plan_step_id"] as? String, step.id.uuidString)
        }

        let reloadedAgents = AgentStore(storageDirectory: fixture.root)
        let reloadedConversation = try XCTUnwrap(reloadedAgents.snapshot.conversations.first)
        XCTAssertEqual(reloadedConversation.plan?.steps.compactMap(\.canvasNodeID).count, 3)

        let secondRuntime = AgentRuntime(
            store: fixture.workspace,
            agentStore: reloadedAgents,
            workflowStore: WorkflowStore(storageDirectory: fixture.root)
        )
        secondRuntime.activeWorkflowID = fixture.graph.id
        let second = try await secondRuntime.generatePlanOnCanvas(conversation: reloadedConversation)
        XCTAssertFalse(second.didWrite)
        XCTAssertEqual(second.nodeIDs.count, 3)
        let unchanged = try XCTUnwrap(WorkflowStore(storageDirectory: fixture.root).workflowForTesting(id: fixture.graph.id))
        XCTAssertEqual(unchanged.nodes.count, 3)
        XCTAssertEqual(unchanged.edges.count, 2)
        _ = secondRuntime
    }

    func testMissingConversationMappingsRecoverFromNodeSourceParameter() async throws {
        let fixture = try makeFixture(stepCount: 2)
        let runtime = AgentRuntime(
            store: fixture.workspace,
            agentStore: fixture.agentStore,
            workflowStore: fixture.workflow
        )
        runtime.activeWorkflowID = fixture.graph.id
        let conversation = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first)
        _ = try await runtime.generatePlanOnCanvas(conversation: conversation)

        var damaged = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first)
        for index in damaged.plan!.steps.indices {
            damaged.plan?.steps[index].canvasNodeID = nil
        }
        try fixture.agentStore.updateOrThrow(damaged)
        let recoveredInput = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first)

        let result = try await runtime.generatePlanOnCanvas(conversation: recoveredInput)
        XCTAssertFalse(result.didWrite)
        let recoveredPlan = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first?.plan)
        for step in recoveredPlan.steps {
            XCTAssertNotNil(step.canvasNodeID)
        }
        let workflow = try XCTUnwrap(fixture.workflow.workflowForTesting(id: fixture.graph.id))
        XCTAssertEqual(workflow.nodes.count, 2, "恢复映射不得重复建节点")
    }

    func testMappingPersistenceFailureRollsBackCanvasAndAllowsRetry() async throws {
        let fixture = try makeFixture(stepCount: 2)
        let runtime = AgentRuntime(
            store: fixture.workspace,
            agentStore: fixture.agentStore,
            workflowStore: fixture.workflow
        )
        runtime.activeWorkflowID = fixture.graph.id
        let conversation = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first)
        fixture.agentStore.writeGate = WorkspaceWriteGate()
        fixture.agentStore.writeGate?.suspend()

        do {
            _ = try await runtime.generatePlanOnCanvas(conversation: conversation)
            XCTFail("会话存储暂停时不得报告成功")
        } catch let error as AgentStoreError {
            guard case .persistence = error else { return XCTFail("应为持久化错误：\(error)") }
        }

        let rolledBack = try XCTUnwrap(fixture.workflow.workflowForTesting(id: fixture.graph.id))
        XCTAssertEqual(rolledBack.nodes.count, 0)
        XCTAssertEqual(rolledBack.edges.count, 0)
        let diskWorkflow = try XCTUnwrap(WorkflowStore(storageDirectory: fixture.root).workflowForTesting(id: fixture.graph.id))
        XCTAssertEqual(diskWorkflow.nodes.count, 0)

        fixture.agentStore.writeGate = nil
        let retry = try await runtime.generatePlanOnCanvas(conversation: conversation)
        XCTAssertTrue(retry.didWrite)
        let saved = try XCTUnwrap(fixture.workflow.workflowForTesting(id: fixture.graph.id))
        XCTAssertEqual(saved.nodes.count, 2)
        XCTAssertEqual(fixture.agentStore.snapshot.conversations.first?.plan?.steps.compactMap(\.canvasNodeID).count, 2)
    }

    func testDependencyUsesExistingNodeCompatiblePorts() async throws {
        let fixture = try makeFixture(stepCount: 2)
        var conversation = fixture.conversation
        let firstStepID = try XCTUnwrap(conversation.plan?.steps[0].id)
        let secondStepID = try XCTUnwrap(conversation.plan?.steps[1].id)
        let readPapers = try XCTUnwrap(WorkflowNodeRegistry().definition(for: "read_papers")).makeNode(x: 40, y: 100)
        var graph = fixture.graph
        graph.nodes = [readPapers]
        fixture.workflow.upsert(graph)
        conversation.plan?.steps[0].canvasNodeID = readPapers.id
        try fixture.agentStore.updateOrThrow(conversation)

        let runtime = AgentRuntime(
            store: fixture.workspace,
            agentStore: fixture.agentStore,
            workflowStore: fixture.workflow
        )
        runtime.activeWorkflowID = graph.id
        let result = try await runtime.generatePlanOnCanvas(conversation: conversation)

        XCTAssertTrue(result.didWrite)
        XCTAssertTrue(result.text.contains("已提交"))
        let saved = try XCTUnwrap(fixture.workflow.workflowForTesting(id: graph.id))
        let edge = try XCTUnwrap(saved.edges.first)
        XCTAssertEqual(edge.sourceNodeID, readPapers.id)
        XCTAssertEqual(edge.sourcePortID, "text")
        XCTAssertEqual(edge.targetPortID, "documents")
        let secondNodeID = try XCTUnwrap(fixture.agentStore.snapshot.conversations.first?.plan?.steps.first { $0.id == secondStepID }?.canvasNodeID)
        XCTAssertEqual(edge.targetNodeID, secondNodeID)
        XCTAssertEqual(firstStepID, conversation.plan?.steps[0].id)
    }

    func testLegacyIndexTokenMapsToStableStepID() throws {
        var steps = [AgentPlanStep(title: "A"), AgentPlanStep(title: "B")]
        let plan = AgentPlan(goal: "g", steps: steps)
        XCTAssertEqual(AgentPlanCanvasBridge.stepID(from: "plan-step-1", plan: plan), steps[1].id)
        XCTAssertEqual(AgentPlanCanvasBridge.stepID(from: "plan-step-\(steps[0].id.uuidString)", plan: plan), steps[0].id)
        XCTAssertNil(AgentPlanCanvasBridge.stepID(from: "plan-step-99", plan: plan))
        XCTAssertEqual(plan.steps.count, 2)
    }

    private func makeFixture(stepCount: Int) throws -> (
        root: URL,
        workspace: WorkspaceStore,
        agentStore: AgentStore,
        workflow: WorkflowStore,
        graph: ResearchWorkflow,
        conversation: AgentConversation,
        plan: AgentPlan
    ) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-plan-canvas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let workspace = WorkspaceStore(storageDirectory: root)
        workspace.writeGate = WorkspaceWriteGate()
        let agentStore = AgentStore(storageDirectory: root)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        var steps: [AgentPlanStep] = []
        for index in 0..<stepCount {
            var step = AgentPlanStep(title: "步骤 \(index + 1)", instruction: "执行第 \(index + 1) 步分析")
            if index > 0 { step.dependsOn = [steps[index - 1].id] }
            steps.append(step)
        }
        let plan = AgentPlan(goal: "验证计划映射", steps: steps)
        var plannedConversation = conversation
        plannedConversation.plan = plan
        try agentStore.updateOrThrow(plannedConversation)

        let workflow = WorkflowStore(storageDirectory: root)
        workflow.writeGate = WorkspaceWriteGate()
        var graph = try XCTUnwrap(workflow.createWorkflow(name: "计划测试", projectID: projectID))
        graph.groups = [WorkflowGroup(title: "保留分组", nodeIDs: [], tint: "blue")]
        graph.annotations = [WorkflowAnnotation(text: "保留注释", x: 12, y: 34, width: 200)]
        graph.viewport = WorkflowViewport(scale: 0.73, offsetX: 11, offsetY: 22)
        workflow.upsert(graph)
        return (root, workspace, agentStore, workflow, graph, plannedConversation, plan)
    }
}

private extension WorkflowStore {
    func workflowForTesting(id: UUID) -> ResearchWorkflow? {
        snapshot.workflows.first { $0.id == id }
    }
}
