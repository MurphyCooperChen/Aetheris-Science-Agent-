import XCTest
@testable import ResearchOS

@MainActor
final class WorkflowModelTests: XCTestCase {
    func testWorkflowCodableRoundTripPreservesLayoutPortsAndValues() throws {
        let nodeID = UUID()
        let sourceID = UUID()
        let targetID = UUID()
        let value = WorkflowValue(
            payload: .citations([Citation(paperID: UUID(), title: "Paper", locator: "第 2 页", excerpt: "Evidence")]),
            source: WorkflowValueSource(runID: UUID(), nodeID: sourceID, portID: "citations", date: Date(timeIntervalSince1970: 100))
        )
        var workflow = ResearchWorkflow(
            name: "文献综述",
            projectID: UUID(),
            nodes: [
                WorkflowNode(
                    id: nodeID,
                    kind: "agent",
                    title: "证据综合",
                    x: 120,
                    y: 240,
                    isCollapsed: true,
                    parameters: ["instruction": .string("比较方法"), "temperature": .double(0.2)],
                    inputs: [.input("evidence", "证据", .citations)],
                    outputs: [.output("report", "报告", .markdown)]
                )
            ],
            edges: [WorkflowEdge(sourceNodeID: sourceID, sourcePortID: "citations", targetNodeID: targetID, targetPortID: "evidence")],
            groups: [WorkflowGroup(title: "分析组", nodeIDs: [nodeID], tint: "green")],
            annotations: [WorkflowAnnotation(text: "注意单位", x: 20, y: 30, width: 180)],
            viewport: WorkflowViewport(scale: 0.72, offsetX: 44, offsetY: 88)
        )
        workflow.createdAt = Date(timeIntervalSince1970: 100)
        workflow.updatedAt = Date(timeIntervalSince1970: 200)

        let encoder = WorkflowJSON.makeEncoder()
        let data = try encoder.encode(workflow)
        let decoder = WorkflowJSON.makeDecoder()
        let decoded = try decoder.decode(ResearchWorkflow.self, from: data)

        XCTAssertEqual(decoded, workflow)
        XCTAssertEqual(decoded.nodes.first?.parameters["instruction"], WorkflowParameterValue.string("比较方法"))
        XCTAssertEqual(decoded.viewport.scale, 0.72)

        let run = WorkflowRun(
            workflow: workflow,
            nodeStates: [WorkflowNodeRunState(nodeID: nodeID, status: .succeeded, outputs: ["report": value])]
        )
        let runData = try encoder.encode(run)
        let decodedRun = try decoder.decode(WorkflowRun.self, from: runData)
        XCTAssertEqual(decodedRun.state(for: nodeID)?.outputs["report"]?.payload.kind, .citations)
        XCTAssertEqual(decodedRun.workflowSnapshot, workflow)
    }

    func testPortCompatibilityAllowsTextMarkdownAndRejectsMismatch() {
        XCTAssertTrue(WorkflowValueKind.markdown.accepts(.text))
        XCTAssertTrue(WorkflowValueKind.text.accepts(.markdown))
        XCTAssertTrue(WorkflowValueKind.table.accepts(.table))
        XCTAssertFalse(WorkflowValueKind.citations.accepts(.paperRefs))
        XCTAssertFalse(WorkflowValueKind.boolean.accepts(.number))
    }

    func testStorePersistsWorkflowAndRunAndDuplicateRemapsIDs() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkflowStore(storageDirectory: directory)
        let projectID = UUID()
        var original = try XCTUnwrap(store.createWorkflow(name: "数据检查", projectID: projectID))
        let first = WorkflowNode(kind: "dataset", title: "数据", x: 10, y: 20, outputs: [.output("table", "表格", .table)])
        let second = WorkflowNode(kind: "condition", title: "判断", x: 300, y: 20, inputs: [.input("table", "表格", .table)])
        original.nodes = [first, second]
        original.edges = [WorkflowEdge(sourceNodeID: first.id, sourcePortID: "table", targetNodeID: second.id, targetPortID: "table")]
        original.groups = [WorkflowGroup(title: "组", nodeIDs: [first.id, second.id], tint: "blue")]
        store.upsert(original)

        let run = WorkflowRun(workflow: original, status: .succeeded, nodeStates: [
            WorkflowNodeRunState(nodeID: first.id, status: .succeeded, outputs: ["table": WorkflowValue(payload: .table(WorkflowTable(headers: ["a"], rows: [["1"]])))])
        ])
        store.recordRun(run)

        let reloaded = WorkflowStore(storageDirectory: directory)
        XCTAssertEqual(reloaded.selectedWorkflow?.name, "数据检查")
        XCTAssertEqual(reloaded.selectedWorkflow?.edges.count, 1)
        XCTAssertEqual(reloaded.snapshot.runSummaries.first?.status, .succeeded)
        XCTAssertEqual(try reloaded.loadRun(id: run.id).state(for: first.id)?.outputs["table"]?.kind, .table)

        let copy = try XCTUnwrap(reloaded.snapshot.workflows.first { $0.name == "数据检查 副本" } ?? reloaded.duplicate(XCTUnwrap(reloaded.selectedWorkflow)))
        XCTAssertEqual(copy.nodes.count, 2)
        XCTAssertFalse(copy.nodes.contains { $0.id == first.id || $0.id == second.id })
        XCTAssertEqual(copy.edges.first?.sourceNodeID, copy.nodes[0].id)
        XCTAssertEqual(copy.edges.first?.targetNodeID, copy.nodes[1].id)
        XCTAssertEqual(Set(copy.groups.first?.nodeIDs ?? []), Set(copy.nodes.map(\.id)))
    }

    func testWorkflowRenameDeleteAndNodePolicyPersist() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        var workflow = try XCTUnwrap(store.createWorkflow(name: "初版", projectID: UUID()))
        var node = WorkflowNodeRegistry().definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        node.parameters[WorkflowNodePolicy.timeoutSeconds] = .int(45)
        node.parameters[WorkflowNodePolicy.retryCount] = .int(2)
        node.parameters[WorkflowNodePolicy.failurePolicy] = .string(WorkflowNodePolicy.failureStop)
        node.isCollapsed = true
        workflow.nodes = [node]
        workflow.name = "修订版"
        store.upsert(workflow)

        XCTAssertEqual(store.snapshot.workflows.count, 1)
        XCTAssertEqual(store.selectedWorkflow?.name, "修订版")
        let reloaded = WorkflowStore(storageDirectory: directory)
        let persistedNode = try XCTUnwrap(reloaded.selectedWorkflow?.nodes.first)
        XCTAssertEqual(WorkflowNodePolicy.timeout(persistedNode), 45)
        XCTAssertEqual(WorkflowNodePolicy.retries(persistedNode), 2)
        XCTAssertTrue(WorkflowNodePolicy.stopsSchedulingAfterFailure(persistedNode))
        XCTAssertTrue(persistedNode.isCollapsed)

        let copy = reloaded.duplicate(try XCTUnwrap(reloaded.selectedWorkflow))
        XCTAssertEqual(reloaded.snapshot.workflows.count, 2)
        XCTAssertEqual(reloaded.snapshot.selectedWorkflowID, copy.id)
        reloaded.delete(id: copy.id)
        XCTAssertEqual(reloaded.snapshot.workflows.count, 1)
        XCTAssertEqual(reloaded.snapshot.selectedWorkflowID, workflow.id)
        reloaded.delete(id: workflow.id)
        XCTAssertTrue(reloaded.snapshot.workflows.isEmpty)
        XCTAssertNil(reloaded.snapshot.selectedWorkflowID)
    }

    func testLegacySourcesAndConditionEdgesMigrateToSemanticPorts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let papers = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 300, y: 0)
        let condition = registry.definition(for: "condition")!.makeNode(x: 300, y: 300)
        let report = registry.definition(for: "report_output")!.makeNode(x: 600, y: 300)
        var legacyAgent = agent
        legacyAgent.inputs = [.input("sources", "分析资料", .any, required: false, multiple: true)]
        var legacyCondition = condition
        legacyCondition.outputs = [.output("true", "满足", .any), .output("false", "不满足", .any)]
        let workflow = ResearchWorkflow(projectID: UUID(), nodes: [papers, legacyAgent, legacyCondition, report], edges: [
            WorkflowEdge(sourceNodeID: papers.id, sourcePortID: "citations", targetNodeID: agent.id, targetPortID: "sources"),
            WorkflowEdge(sourceNodeID: papers.id, sourcePortID: "text", targetNodeID: agent.id, targetPortID: "sources"),
            WorkflowEdge(sourceNodeID: condition.id, sourcePortID: "true", targetNodeID: report.id, targetPortID: "report")
        ])
        store.upsert(workflow)

        let reloaded = WorkflowStore(storageDirectory: directory)
        let migrated = try XCTUnwrap(reloaded.selectedWorkflow)
        let agentEdges = migrated.edges.filter { $0.targetNodeID == agent.id }
        XCTAssertEqual(Set(agentEdges.map(\.targetPortID)), ["citations", "documents"])
        XCTAssertTrue(try XCTUnwrap(migrated.node(agent.id)).inputs.contains { $0.id == "paper_refs" })
        XCTAssertEqual(migrated.edges.last?.targetPortID, "when")
        XCTAssertEqual(migrated.node(condition.id)?.outputs.first?.kind, .control)
        XCTAssertTrue(try XCTUnwrap(migrated.node(report.id)).inputs.contains { $0.id == "when" })
    }

    func testCorruptWorkflowIsQuarantinedWithoutBlockingInit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("{not-json".utf8).write(to: directory.appendingPathComponent("workflows.json"))

        let store = WorkflowStore(storageDirectory: directory)
        XCTAssertTrue(store.snapshot.workflows.isEmpty)
        XCTAssertNotNil(store.lastError)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("workflows-corrupt-") })
    }
}
