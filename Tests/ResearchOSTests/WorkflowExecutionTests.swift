import XCTest
@testable import ResearchOS

@MainActor
final class WorkflowExecutionTests: XCTestCase {
    func testValidatorRejectsMissingInputTypeMismatchCycleAndUpcomingNodes() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let validator = WorkflowValidator(registry: registry, store: store)

        let source = registry.definition(for: "project_input")!.makeNode(x: 0, y: 0)
        let reader = registry.definition(for: "read_papers")!.makeNode(x: 300, y: 0)
        var workflow = ResearchWorkflow(projectID: projectID, nodes: [source, reader])
        var issues = validator.validate(workflow)
        XCTAssertTrue(issues.contains { $0.nodeID == reader.id && $0.message.contains("缺少必需输入") })

        workflow.edges = [WorkflowEdge(sourceNodeID: source.id, sourcePortID: "datasets", targetNodeID: reader.id, targetPortID: "papers")]
        issues = validator.validate(workflow)
        XCTAssertTrue(issues.contains { $0.message.contains("类型不匹配") })

        let a = WorkflowNode(kind: "condition", title: "A", x: 0, y: 0, inputs: [.input("value", "值", .any)], outputs: [.output("true", "真", .any), .output("false", "假", .any), .output("branch", "分支", .text)])
        let b = WorkflowNode(kind: "condition", title: "B", x: 0, y: 0, inputs: [.input("value", "值", .any)], outputs: [.output("true", "真", .any), .output("false", "假", .any), .output("branch", "分支", .text)])
        workflow = ResearchWorkflow(projectID: projectID, nodes: [a, b], edges: [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "true", targetNodeID: b.id, targetPortID: "value"),
            WorkflowEdge(sourceNodeID: b.id, sourcePortID: "true", targetNodeID: a.id, targetPortID: "value")
        ])
        issues = validator.validate(workflow)
        XCTAssertTrue(issues.contains { $0.message.contains("环路") || $0.message.contains("多个上游") })

        let python = registry.definition(for: "python")!.makeNode(x: 0, y: 0)
        workflow = ResearchWorkflow(projectID: projectID, nodes: [python])
        issues = validator.validate(workflow)
        XCTAssertTrue(issues.contains { $0.message.contains("当前不可用") })

        workflow = ResearchWorkflow(projectID: projectID, nodes: [])
        issues = validator.validate(workflow)
        XCTAssertTrue(issues.contains { $0.message.contains("画布为空") })

        workflow = ResearchWorkflow(projectID: UUID(), nodes: [])
        issues = validator.validate(workflow)
        XCTAssertTrue(issues.contains { $0.message.contains("所选项目不存在") })
    }

    func testGraphRejectsDuplicateInputAndSelfCycle() {
        let a = UUID()
        let b = UUID()
        let edge = WorkflowEdge(sourceNodeID: a, sourcePortID: "out", targetNodeID: b, targetPortID: "in")
        XCTAssertTrue(WorkflowGraph.wouldCreateCycle(sourceID: b, targetID: a, edges: [edge]))
        XCTAssertTrue(WorkflowGraph.wouldCreateCycle(sourceID: a, targetID: a, edges: []))
    }

    func testConditionSkipsUnselectedBranchAndReportWritesRealFile() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()

        registry.register(WorkflowNodeDefinition(
            kind: "test_text", title: "测试文本", category: "测试", symbol: "text",
            outputs: [.output("text", "文本", .text)]
        ), executor: FixedOutputExecutor(outputs: ["text": WorkflowValue(payload: .markdown("条件执行报告"))]))
        let source = registry.definition(for: "test_text")!.makeNode(x: 0, y: 0)
        let condition = registry.definition(for: "condition")!.makeNode(x: 280, y: 0)
        var trueReport = registry.definition(for: "report_output")!.makeNode(x: 580, y: -80)
        var falseReport = registry.definition(for: "report_output")!.makeNode(x: 580, y: 160)
        falseReport.title = "不应执行的报告"
        trueReport.parameters["title"] = .string("true-branch")
        falseReport.parameters["title"] = .string("false-branch")

        let workflow = ResearchWorkflow(
            name: "条件测试", projectID: projectID,
            nodes: [source, condition, trueReport, falseReport],
            edges: [
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: condition.id, targetPortID: "value"),
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: trueReport.id, targetPortID: "report"),
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: falseReport.id, targetPortID: "report"),
                WorkflowEdge(sourceNodeID: condition.id, sourcePortID: "true", targetNodeID: trueReport.id, targetPortID: "when"),
                WorkflowEdge(sourceNodeID: condition.id, sourcePortID: "false", targetNodeID: falseReport.id, targetPortID: "when")
            ]
        )
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        let issues = execution.validate(workflow)
        XCTAssertTrue(issues.isEmpty, "Unexpected issues: \(issues.map(\.message))")
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }

        let run = try XCTUnwrap(execution.run)
        XCTAssertEqual(run.status, .succeeded)
        XCTAssertEqual(run.state(for: condition.id)?.status, .succeeded)
        XCTAssertEqual(run.state(for: trueReport.id)?.status, .succeeded)
        XCTAssertEqual(run.state(for: falseReport.id)?.status, .skipped)
        let files = run.state(for: trueReport.id)?.outputs["file"]
        guard case .fileRefs(let refs)? = files?.payload else {
            return XCTFail("Expected file output")
        }
        // report_output now emits markdown plus PDF/HTML companions.
        XCTAssertTrue(refs.contains { $0.fileName.hasSuffix(".md") })
        XCTAssertTrue(refs.contains { $0.fileName.hasSuffix(".pdf") })
        XCTAssertTrue(refs.contains { $0.fileName.hasSuffix(".html") })
        let runDirectory = try workflowStore.runDirectory(for: run.id)
        let markdownRef = try XCTUnwrap(refs.first { $0.fileName.hasSuffix(".md") })
        let text = try String(contentsOf: runDirectory.appendingPathComponent(markdownRef.relativePath), encoding: .utf8)
        XCTAssertTrue(text.contains("多模态") || !text.isEmpty)
    }

    func testApprovalWritesOnceAndRejectionDoesNotWrite() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()

        let fake = ApprovalStubExecutor(outputs: ["artifact": WorkflowValue(payload: .json("""
        {"approved":true,"title":"工作流结论","content":"只写一次","projectID":"\(projectID.uuidString)"}
        """))])
        registry.register(WorkflowNodeDefinition(kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield", inputs: [], outputs: [.output("artifact", "产物", .json)]), executor: fake)
        let note = registry.definition(for: "note_approval")!.makeNode(x: 560, y: 0)
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        let directWorkflow = ResearchWorkflow(projectID: projectID, nodes: [note])
        let directIssues = execution.validate(directWorkflow)
        XCTAssertTrue(directIssues.isEmpty, "Issues: \(directIssues.map(\.message))")
        execution.run(workflow: directWorkflow, runtime: nil)
        try await waitUntil { execution.pendingApproval != nil || !execution.isRunning }
        XCTAssertNotNil(execution.pendingApproval, "No approval: \(String(describing: execution.run))")
        execution.resolveApproval(approved: true)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        let notes = try XCTUnwrap(workspace.projects.first?.notes)
        XCTAssertEqual(notes.components(separatedBy: "工作流结论").count - 1, 1)

        let rejectedWorkflow = ResearchWorkflow(projectID: projectID, nodes: [note])
        execution.run(workflow: rejectedWorkflow, runtime: nil)
        try await waitUntil { execution.pendingApproval != nil }
        execution.resolveApproval(approved: false)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        XCTAssertEqual(workspace.projects.first?.notes, notes)
    }

    func testApprovalAfterTargetProjectDeletionFailsWithoutArtifact() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let otherProjectID = workspace.projects.count > 1
            ? try XCTUnwrap(workspace.projects.last?.id)
            : workspace.addProject(name: "其他项目", field: "测试", summary: "")
        let otherNotes = try XCTUnwrap(workspace.projects.first { $0.id == otherProjectID }?.notes)
        let registry = WorkflowNodeRegistry()
        registry.register(
            WorkflowNodeDefinition(kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield", inputs: [], outputs: [.output("artifact", "产物", .json)]),
            executor: ApprovalStubExecutor(outputs: ["artifact": WorkflowValue(payload: .json("""
            {"approved":true,"title":"目标已删除","content":"不得写入","projectID":"\(projectID.uuidString)"}
            """))])
        )
        let note = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [note])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingApproval != nil }

        try workspace.deleteProject(id: projectID)
        execution.resolveApproval(approved: true)
        try await waitUntil { !execution.isRunning }

        let state = try XCTUnwrap(execution.run?.state(for: note.id))
        XCTAssertEqual(state.status, .failed)
        XCTAssertEqual(execution.run?.status, .failed)
        XCTAssertTrue(state.error?.contains("目标项目已不存在") == true)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        XCTAssertEqual(workspace.projects.first { $0.id == otherProjectID }?.notes, otherNotes)
        XCTAssertTrue(agentStore.snapshot.audit.contains { $0.action == "workflow_note_write_failed" && $0.approved == true })
    }

    func testApprovalPersistenceFailureRollsBackNoteAndFailsNode() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let originalNotes = try XCTUnwrap(workspace.projects.first?.notes)
        let registry = WorkflowNodeRegistry()
        registry.register(
            WorkflowNodeDefinition(kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield", inputs: [], outputs: [.output("artifact", "产物", .json)]),
            executor: ApprovalStubExecutor(outputs: ["artifact": WorkflowValue(payload: .json("""
            {"approved":true,"title":"保存失败","content":"不能留下成功产物","projectID":"\(projectID.uuidString)"}
            """))])
        )
        let note = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [note])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingApproval != nil }

        workspace.saveFailure = WorkspaceStoreError.persistence("模拟磁盘写入失败")
        execution.resolveApproval(approved: true)
        try await waitUntil { !execution.isRunning }

        let state = try XCTUnwrap(execution.run?.state(for: note.id))
        XCTAssertEqual(state.status, .failed)
        XCTAssertEqual(execution.run?.status, .failed)
        XCTAssertEqual(workspace.projects.first?.notes, originalNotes)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        XCTAssertFalse(agentStore.snapshot.audit.contains { $0.action == "workflow_note_approved" })
        XCTAssertTrue(agentStore.snapshot.audit.contains { $0.action == "workflow_note_write_failed" })
    }

    func testWholeRootReplacementBlocksRunDirectoryAndRunJSON() throws {
        let directory = temporaryDirectory()
        let replacement = directory.deletingLastPathComponent().appendingPathComponent("replaced-root-\(UUID().uuidString)", isDirectory: true)
        defer { remove(directory); remove(replacement) }
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let runID = UUID()
        _ = try workflowStore.runDirectory(for: runID)

        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: replacement)

        XCTAssertThrowsError(try workflowStore.runDirectory(for: UUID()))
        let run = WorkflowRun(workflow: ResearchWorkflow(name: "根替换"), status: .succeeded)
        workflowStore.recordRun(run)
        let replacementContents = try FileManager.default.contentsOfDirectory(atPath: replacement.path)
        XCTAssertTrue(replacementContents.isEmpty, "外部新根不应收到运行数据：\(replacementContents)")
    }

    func testRunValueStoreWritesThroughOriginalDescriptorAfterPathReplacement() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let runID = UUID()
        let runDirectory = try workflowStore.runDirectory(for: runID)
        let values = WorkflowValueStore(directory: runDirectory)
        let external = directory.appendingPathComponent("ExternalRun", isDirectory: true)
        let movedOriginal = directory.appendingPathComponent("OriginalRun", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: runDirectory, to: movedOriginal)
        try FileManager.default.createSymbolicLink(at: runDirectory, withDestinationURL: external)

        let ref = try values.saveText("stored via fd", title: "report", ext: "md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: movedOriginal.appendingPathComponent(ref.fileName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: external.appendingPathComponent(ref.fileName).path))
    }

    func testRetryReusesSuccessfulUpstreamAndRerunsFailedNode() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let flaky = FlakyExecutor()
        registry.register(WorkflowNodeDefinition(kind: "test_source", title: "源", category: "测试", symbol: "text", outputs: [.output("text", "文本", .text)]), executor: FixedOutputExecutor(outputs: ["text": WorkflowValue(payload: .text("source"))]))
        registry.register(WorkflowNodeDefinition(kind: "test_flaky", title: "失败后恢复", category: "测试", symbol: "burst", inputs: [.input("text", "文本", .text)], outputs: [.output("text", "文本", .text)]), executor: flaky)
        registry.register(WorkflowNodeDefinition(kind: "test_sink", title: "接收", category: "测试", symbol: "arrow.down", inputs: [.input("text", "文本", .text)], outputs: [.output("done", "完成", .boolean)]), executor: FixedOutputExecutor(outputs: ["done": WorkflowValue(payload: .boolean(true))]))
        let source = registry.definition(for: "test_source")!.makeNode(x: 0, y: 0)
        let middle = registry.definition(for: "test_flaky")!.makeNode(x: 300, y: 0)
        let sink = registry.definition(for: "test_sink")!.makeNode(x: 600, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [source, middle, sink], edges: [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: middle.id, targetPortID: "text"),
            WorkflowEdge(sourceNodeID: middle.id, sourcePortID: "text", targetNodeID: sink.id, targetPortID: "text")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(execution.run?.status, .failed)
        XCTAssertEqual(flaky.callCount, 1)
        let firstRun = try XCTUnwrap(execution.run)
        let firstSourceValue = try XCTUnwrap(firstRun.state(for: source.id)?.outputs["text"])
        XCTAssertEqual(firstSourceValue.source?.runID, firstRun.id)
        XCTAssertEqual(firstSourceValue.source?.nodeID, source.id)
        XCTAssertEqual(firstSourceValue.source?.portID, "text")
        XCTAssertNotNil(firstRun.state(for: source.id)?.cacheKey)

        flaky.shouldFail = false
        execution.retryFailedNodes()
        try await waitUntil { !execution.isRunning }
        let secondRun = try XCTUnwrap(execution.run)
        XCTAssertEqual(secondRun.status, .succeeded)
        XCTAssertEqual(flaky.callCount, 2)
        let states = secondRun.nodeStates
        XCTAssertEqual(states.first { $0.nodeID == source.id }?.cacheHit, true)
        XCTAssertEqual(states.first { $0.nodeID == middle.id }?.cacheHit, false)
        XCTAssertEqual(states.first { $0.nodeID == sink.id }?.status, .succeeded)
        let cachedSource = try XCTUnwrap(secondRun.state(for: source.id)?.outputs["text"])
        XCTAssertEqual(cachedSource.source?.runID, secondRun.id)
        XCTAssertNotEqual(cachedSource.source?.runID, firstRun.id)
        XCTAssertEqual(cachedSource.source?.portID, "text")
        XCTAssertEqual(states.first { $0.nodeID == source.id }?.cacheKey, firstRun.state(for: source.id)?.cacheKey)
        XCTAssertFalse(states.first { $0.nodeID == middle.id }?.cacheKey?.isEmpty ?? true)
    }

    func testParallelApprovalsResolveIndependentlyWithoutHangOrDuplicateWrite() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let output = ["artifact": WorkflowValue(payload: .json("""
        {"approved":true,"title":"并行审批","content":"正文","projectID":"\(projectID.uuidString)"}
        """))]
        registry.register(WorkflowNodeDefinition(
            kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield",
            inputs: [], outputs: [.output("artifact", "产物", .json)]
        ), executor: ApprovalStubExecutor(outputs: output))
        let first = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        let second = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 220)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [first, second])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingApprovals.count == 2 }
        let pending = execution.pendingApprovals
        let firstID = try XCTUnwrap(UUID(uuidString: pending[0].toolCallID))
        let secondID = try XCTUnwrap(UUID(uuidString: pending[1].toolCallID))
        XCTAssertNotEqual(firstID, secondID)

        XCTAssertEqual(execution.run?.state(for: firstID)?.status, .awaitingApproval)
        execution.resolveApproval(nodeID: firstID, approved: true)
        try await waitUntil { agentStore.snapshot.artifacts.count == 1 }
        XCTAssertEqual(execution.pendingApprovals.count, 1)
        XCTAssertEqual(execution.run?.state(for: secondID)?.status, .awaitingApproval)
        execution.resolveApproval(nodeID: secondID, approved: false)
        try await waitUntil { !execution.isRunning }

        XCTAssertEqual(execution.run?.status, .failed)
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        let notes = try XCTUnwrap(workspace.projects.first?.notes)
        XCTAssertTrue(notes.contains("workflow-run:\(execution.run!.id.uuidString) node:\(firstID.uuidString)"))
        XCTAssertFalse(notes.contains("workflow-run:\(execution.run!.id.uuidString) node:\(secondID.uuidString)"))
        XCTAssertTrue(notes.contains("正文"))
    }

    func testRetryWithCurrentGraphUsesEditedParametersAndPreservesOldSnapshot() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let flaky = FlakyExecutor()
        registry.register(WorkflowNodeDefinition(kind: "test_source", title: "源", category: "测试", symbol: "text", outputs: [.output("text", "文本", .text)]), executor: FixedOutputExecutor(outputs: ["text": WorkflowValue(payload: .text("source"))]))
        registry.register(WorkflowNodeDefinition(kind: "test_flaky", title: "恢复", category: "测试", symbol: "burst", inputs: [.input("text", "文本", .text)], outputs: [.output("text", "文本", .text)]), executor: flaky)
        let source = registry.definition(for: "test_source")!.makeNode(x: 0, y: 0)
        var middle = registry.definition(for: "test_flaky")!.makeNode(x: 300, y: 0)
        middle.parameters["instruction"] = .string("old-instruction")
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [source, middle], edges: [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: middle.id, targetPortID: "text")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let firstRun = try XCTUnwrap(execution.run)
        let oldCacheKey = firstRun.state(for: middle.id)?.cacheKey
        XCTAssertEqual(flaky.receivedInstructions, ["old-instruction"])

        flaky.shouldFail = false
        middle.parameters["instruction"] = .string("new-instruction")
        var current = workflow
        current.nodes = [source, middle]
        execution.retryFailedNodes(workflow: current, runtime: nil)
        try await waitUntil { !execution.isRunning }

        XCTAssertEqual(flaky.receivedInstructions, ["old-instruction", "new-instruction"])
        XCTAssertEqual(execution.run?.workflowSnapshot.node(middle.id)?.parameters["instruction"], .string("new-instruction"))
        XCTAssertEqual(firstRun.workflowSnapshot.node(middle.id)?.parameters["instruction"], .string("old-instruction"))
        let newCacheKey = execution.run?.state(for: middle.id)?.cacheKey
        XCTAssertNotNil(newCacheKey)
        XCTAssertNotEqual(oldCacheKey, newCacheKey)
    }

    func testCancellingRunningNodeMarksCancelledAndSkipsDownstream() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        registry.register(WorkflowNodeDefinition(kind: "test_source", title: "源", category: "测试", symbol: "text", outputs: [.output("text", "文本", .text)]), executor: FixedOutputExecutor(outputs: ["text": WorkflowValue(payload: .text("keep"))]))
        registry.register(WorkflowNodeDefinition(kind: "test_block", title: "阻塞", category: "测试", symbol: "pause", inputs: [.input("text", "文本", .text)], outputs: [.output("text", "文本", .text)]), executor: BlockingExecutor())
        registry.register(WorkflowNodeDefinition(kind: "test_sink", title: "下游", category: "测试", symbol: "arrow.down", inputs: [.input("text", "文本", .text)]), executor: FixedOutputExecutor(outputs: [:]))
        let source = registry.definition(for: "test_source")!.makeNode(x: 0, y: 0)
        let block = registry.definition(for: "test_block")!.makeNode(x: 300, y: 0)
        let sink = registry.definition(for: "test_sink")!.makeNode(x: 600, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [source, block, sink], edges: [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: block.id, targetPortID: "text"),
            WorkflowEdge(sourceNodeID: block.id, sourcePortID: "text", targetNodeID: sink.id, targetPortID: "text")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.run?.state(for: block.id)?.status == .running || !execution.isRunning }
        XCTAssertEqual(execution.run?.state(for: block.id)?.status, .running, "Run: \(String(describing: execution.run))")
        execution.cancelNode(block.id)
        try await waitUntil { !execution.isRunning }

        XCTAssertEqual(execution.run?.status, .cancelled)
        XCTAssertEqual(execution.run?.state(for: source.id)?.status, .succeeded)
        XCTAssertEqual(execution.run?.state(for: source.id)?.outputs["text"]?.payload.textContent, "keep")
        XCTAssertEqual(execution.run?.state(for: block.id)?.status, .cancelled)
        XCTAssertEqual(execution.run?.state(for: sink.id)?.status, .skipped)
    }

    func testInvalidGraphsExecuteZeroNodes() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let counting = CountingExecutor()
        for kind in ["condition", "read_papers", "read_dataset"] {
            registry.register(registry.definition(for: kind)!, executor: counting)
        }
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        let source = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        var condition = registry.definition(for: "condition")!.makeNode(x: 300, y: 0)
        condition.parameters["operator"] = .string("equals")
        condition.parameters["expected"] = .string("")
        var workflow = ResearchWorkflow(projectID: projectID, nodes: [source, condition], edges: [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: condition.id, targetPortID: "value")
        ])
        execution.run(workflow: workflow, runtime: nil)
        XCTAssertTrue(execution.validationIssues.contains { $0.nodeID == condition.id && $0.message.contains("expected") })

        var papers = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        papers.parameters["max_pages"] = .int(0)
        let project = registry.definition(for: "project_input")!.makeNode(x: 0, y: 0)
        workflow = ResearchWorkflow(projectID: projectID, nodes: [project, papers], edges: [
            WorkflowEdge(sourceNodeID: project.id, sourcePortID: "papers", targetNodeID: papers.id, targetPortID: "papers")
        ])
        execution.run(workflow: workflow, runtime: nil)
        XCTAssertTrue(execution.validationIssues.contains { $0.nodeID == papers.id && $0.message.contains("1–20") })

        var datasets = registry.definition(for: "read_dataset")!.makeNode(x: 0, y: 0)
        datasets.parameters["dataset_id"] = .string("not-a-uuid")
        workflow = ResearchWorkflow(projectID: projectID, nodes: [project, datasets], edges: [
            WorkflowEdge(sourceNodeID: project.id, sourcePortID: "datasets", targetNodeID: datasets.id, targetPortID: "dataset")
        ])
        execution.run(workflow: workflow, runtime: nil)
        XCTAssertTrue(execution.validationIssues.contains { $0.nodeID == datasets.id && $0.message.contains("UUID") })

        let a = WorkflowNode(kind: "condition", title: "A", x: 0, y: 0)
        let b = WorkflowNode(kind: "condition", title: "B", x: 0, y: 0)
        workflow = ResearchWorkflow(projectID: projectID, nodes: [a, b], edges: [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "true", targetNodeID: b.id, targetPortID: "value"),
            WorkflowEdge(sourceNodeID: b.id, sourcePortID: "true", targetNodeID: a.id, targetPortID: "value")
        ])
        execution.run(workflow: workflow, runtime: nil)
        XCTAssertTrue(execution.validationIssues.contains { $0.message.contains("环路") })

        var agent = registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        workflow = ResearchWorkflow(projectID: projectID, nodes: [agent])
        execution.run(workflow: workflow, runtime: nil)
        XCTAssertTrue(execution.validationIssues.contains { $0.nodeID == agent.id && $0.message.contains("选择可用模型") })
        agent.parameters["model_profile_id"] = .string(UUID().uuidString)
        workflow = ResearchWorkflow(projectID: projectID, nodes: [agent])
        execution.run(workflow: workflow, runtime: nil)
        XCTAssertTrue(execution.validationIssues.contains { $0.nodeID == agent.id && $0.message.contains("模型配置不存在") })

        XCTAssertEqual(counting.callCount, 0)
        XCTAssertFalse(execution.isRunning)
    }

    func testTimeoutDoesNotWaitForExecutorThatIgnoresCancellation() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let stuck = StuckApprovalExecutor()
        registry.register(WorkflowNodeDefinition(
            kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield",
            inputs: [], outputs: [.output("artifact", "产物", .json)]
        ), executor: stuck)
        registry.register(WorkflowNodeDefinition(
            kind: "test_sink", title: "下游", category: "测试", symbol: "arrow.down",
            inputs: [.input("artifact", "产物", .json)]
        ), executor: FixedOutputExecutor(outputs: [:]))
        var note = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        note.parameters[WorkflowNodePolicy.timeoutSeconds] = .int(1)
        let sink = registry.definition(for: "test_sink")!.makeNode(x: 300, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [note, sink], edges: [
            WorkflowEdge(sourceNodeID: note.id, sourcePortID: "artifact", targetNodeID: sink.id, targetPortID: "artifact")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingApprovals.count == 1 }
        let started = Date()
        try await waitUntil { !execution.isRunning }
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertLessThan(elapsed, 4.0, "超时不应被永不返回的执行器阻塞")
        XCTAssertEqual(execution.run?.status, .failed)
        XCTAssertEqual(execution.run?.state(for: note.id)?.status, .failed)
        XCTAssertTrue(execution.run?.state(for: note.id)?.error?.contains("超时") == true)
        XCTAssertEqual(execution.run?.state(for: sink.id)?.status, .skipped)
        XCTAssertTrue(execution.pendingApprovals.isEmpty, "Residual approvals: \(execution.pendingApprovals.map { "\($0.toolCallID):\($0.noteTitle)" }), run: \(String(describing: execution.run))")
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 0)
        stuck.release()
    }

    func testCacheInvalidatesWhenOptionalEdgeDeletedOrRetargeted() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let agent = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(kind: "test_source", title: "源", category: "测试", symbol: "text", outputs: [.output("text", "文本", .text)]), executor: FixedOutputExecutor(outputs: ["text": WorkflowValue(payload: .text("same"))]))
        registry.register(WorkflowNodeDefinition(
            kind: "test_cache_agent", title: "分析", category: "测试", symbol: "sparkles",
            inputs: [.input("documents", "资料", .markdown, required: false, multiple: true), .input("instruction", "说明", .text, required: false)],
            outputs: [.output("report", "报告", .markdown)]
        ), executor: agent)
        let source = registry.definition(for: "test_source")!.makeNode(x: 0, y: 0)
        let analysis = registry.definition(for: "test_cache_agent")!.makeNode(x: 300, y: 0)
        let edge = WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: analysis.id, targetPortID: "documents")
        var workflow = ResearchWorkflow(projectID: projectID, nodes: [source, analysis], edges: [edge])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agent.callCount, 1)
        let firstKey = try XCTUnwrap(execution.run?.state(for: analysis.id)?.cacheKey)

        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agent.callCount, 1)
        XCTAssertEqual(execution.run?.state(for: analysis.id)?.cacheHit, true)

        workflow.edges = [WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: analysis.id, targetPortID: "instruction")]
        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agent.callCount, 2, "改接目标端口后必须重新执行")
        XCTAssertEqual(execution.run?.state(for: analysis.id)?.cacheHit, false)
        let retargetedKey = try XCTUnwrap(execution.run?.state(for: analysis.id)?.cacheKey)
        XCTAssertNotEqual(firstKey, retargetedKey)

        workflow.edges = []
        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agent.callCount, 3, "删除可选输入边后必须重新执行")
        let deletedKey = try XCTUnwrap(execution.run?.state(for: analysis.id)?.cacheKey)
        XCTAssertNotEqual(retargetedKey, deletedKey)
    }

    func testLateApprovalFromTimedOutAttemptCannotInterfereWithNewRun() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let executor = CrossRunApprovalExecutor()
        registry.register(WorkflowNodeDefinition(
            kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield",
            inputs: [], outputs: [.output("artifact", "产物", .json)]
        ), executor: executor)
        var node = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        node.parameters[WorkflowNodePolicy.timeoutSeconds] = .int(1)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { executor.attemptCount == 1 }
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(execution.run?.status, .failed)
        XCTAssertTrue(execution.pendingApprovals.isEmpty)

        node.parameters[WorkflowNodePolicy.timeoutSeconds] = .int(30)
        let edited = ResearchWorkflow(projectID: projectID, nodes: [node])
        execution.retryFailedNodes(workflow: edited, runtime: nil)
        try await waitUntil { executor.attemptCount == 2 && execution.pendingApprovals.count == 1 }
        let newApproval = try XCTUnwrap(execution.pendingApprovals.first)
        let newRunID = execution.run?.id

        executor.releaseGate(for: 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(execution.pendingApprovals.count, 1)
        XCTAssertEqual(execution.pendingApprovals.first?.id, newApproval.id)
        XCTAssertEqual(execution.run?.id, newRunID)

        execution.resolveApproval(approved: true)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(executor.approvalResults.count, 2)
        XCTAssertEqual(executor.approvalResults[0], false)
        XCTAssertEqual(executor.approvalResults[1], true)
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        XCTAssertTrue(workspace.projects.first?.notes.contains("跨运行隔离") == true)
    }

    func testSuspendedWorkspaceIgnoresLateSuccessfulApprovalAndDoesNotScheduleDownstream() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let gate = WorkspaceWriteGate()
        workspace.writeGate = gate
        agentStore.writeGate = gate
        workflowStore.writeGate = gate
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let originalNotes = try XCTUnwrap(workspace.projects.first?.notes)

        let registry = WorkflowNodeRegistry()
        let late = LateSuccessExecutor()
        let downstream = CountingExecutor()
        registry.register(WorkflowNodeDefinition(kind: "note_approval", title: "迟到审批", category: "输出", symbol: "checkmark.shield", outputs: [.output("artifact", "产物", .json)]), executor: late)
        registry.register(WorkflowNodeDefinition(kind: "test_sink", title: "下游", category: "测试", symbol: "arrow.down", inputs: [.input("artifact", "产物", .json)]), executor: downstream)
        let source = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        let sink = registry.definition(for: "test_sink")!.makeNode(x: 300, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [source, sink], edges: [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "artifact", targetNodeID: sink.id, targetPortID: "artifact")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { late.started }
        let runsBefore = workflowStore.snapshot.runSummaries.count
        gate.suspend()
        late.release(with: """
        {"approved":true,"title":"迟到写入","content":"不应出现","projectID":"\(projectID.uuidString)"}
        """)
        try await waitUntil { late.finished }
        try await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(downstream.callCount, 0)
        XCTAssertEqual(workspace.projects.first?.notes, originalNotes)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        XCTAssertEqual(workflowStore.snapshot.runSummaries.count, runsBefore)
        XCTAssertFalse(agentStore.snapshot.audit.contains { $0.detail.contains("迟到写入") })
    }

    func testAgentCacheInvalidatesWhenSelectedModelChanges() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let firstProfile = ModelProfile(name: "First", provider: .openAICompatible, baseURL: "https://one.example.com/v1", modelID: "model-one")
        let secondProfile = ModelProfile(name: "Second", provider: .openAICompatible, baseURL: "https://two.example.com/v1", modelID: "model-two")
        try agentStore.addProfile(firstProfile, apiKey: "")
        try agentStore.addProfile(secondProfile, apiKey: "")
        agentStore.snapshot.selectedProfileID = firstProfile.id
        let registry = WorkflowNodeRegistry()
        let executor = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(kind: "agent_analysis", title: "分析", category: "智能", symbol: "sparkles", inputs: [], outputs: [.output("report", "报告", .markdown)]), executor: executor)
        let node = registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let firstKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertEqual(executor.callCount, 1)

        agentStore.snapshot.selectedProfileID = secondProfile.id
        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(executor.callCount, 2)
        XCTAssertEqual(execution.run?.state(for: node.id)?.cacheHit, false)
        let secondKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertNotEqual(firstKey, secondKey)
        XCTAssertFalse(secondKey.contains("apiKey"))

        var edited = secondProfile
        edited.modelID = "model-two-edited"
        try agentStore.updateProfile(edited, apiKey: nil)
        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(executor.callCount, 3)
        let thirdKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertNotEqual(secondKey, thirdKey)
    }

    func testCancelAndCancelNodeRejectLateApprovalWithoutLeakingIntoNextRun() async throws {
        try await assertCancellationRace(cancelWholeRun: false)
        try await assertCancellationRace(cancelWholeRun: true)
    }

    private func assertCancellationRace(cancelWholeRun: Bool) async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let executor = CancellationRaceApprovalExecutor(projectID: projectID)
        registry.register(WorkflowNodeDefinition(
            kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield",
            inputs: [], outputs: [.output("artifact", "产物", .json)]
        ), executor: executor)
        let node = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)

        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { executor.attemptCount == 1 }
        if cancelWholeRun {
            execution.cancel()
        } else {
            execution.cancelNode(node.id)
        }
        try await waitUntil { !execution.isRunning }
        executor.releaseFirstGate()
        try await waitUntil { executor.approvalResults.count == 1 }
        XCTAssertEqual(executor.approvalResults.first, false)
        XCTAssertTrue(execution.pendingApprovals.isEmpty)

        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { executor.attemptCount == 2 && execution.pendingApprovals.count == 1 }
        execution.resolveApproval(approved: true)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(executor.approvalResults, [false, true])
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        XCTAssertTrue(workspace.projects.first?.notes.contains("取消竞态") == true)
    }

    func testCancellingApprovalDoesNotWriteOrCreateArtifact() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        registry.register(WorkflowNodeDefinition(kind: "note_approval", title: "写入笔记", category: "输出", symbol: "checkmark.shield", inputs: [], outputs: [.output("artifact", "产物", .json)]), executor: ApprovalStubExecutor(outputs: [:]))
        let node = registry.definition(for: "note_approval")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node])
        let originalNotes = workspace.projects.first?.notes
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingApproval != nil }
        execution.cancel()
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 0)
        XCTAssertEqual(workspace.projects.first?.notes, originalNotes)
    }

    func testCheckpointPausesDownstreamThenContinuesWithBoundGuidance() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        var source = registry.definition(for: "text_input")!.makeNode(x: 0, y: 0)
        var checkpoint = registry.definition(for: "checkpoint")!.makeNode(x: 280, y: 0)
        checkpoint.parameters["prompt"] = .string("补充实验记录")
        let downstream = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(
            kind: "test_downstream", title: "下游", category: "测试", symbol: "arrow.down",
            inputs: [.input("guidance", "指导", .markdown, required: false)],
            outputs: [.output("text", "文本", .markdown)]
        ), executor: downstream)
        let after = registry.definition(for: "test_downstream")!.makeNode(x: 580, y: 0)
        var workflow = ResearchWorkflow(
            name: "检查点继续", projectID: projectID,
            nodes: [source, checkpoint, after],
            edges: [
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: checkpoint.id, targetPortID: "context"),
                WorkflowEdge(sourceNodeID: checkpoint.id, sourcePortID: "guidance", targetNodeID: after.id, targetPortID: "guidance")
            ]
        )
        source.parameters["text"] = .string("上游结果 A")
        workflow.nodes[0] = source
        workflow.nodes[1] = checkpoint
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        let issues = execution.validate(workflow)
        XCTAssertTrue(issues.isEmpty, "Issues: \(issues.map(\.message))")
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingCheckpoint != nil }
        XCTAssertEqual(downstream.callCount, 0)
        XCTAssertEqual(execution.run?.state(for: checkpoint.id)?.status, .awaitingCheckpoint)
        let request = try XCTUnwrap(execution.pendingCheckpoint)
        XCTAssertEqual(request.runID, execution.run?.id)
        XCTAssertEqual(request.nodeID, checkpoint.id)
        XCTAssertTrue(request.upstreamSummary.contains("上游结果 A"))

        let decision = WorkflowCheckpointDecision(
            runID: request.runID, nodeID: request.nodeID, attemptID: request.attemptID,
            instruction: "补充三组重复实验", materials: []
        )
        execution.resolveCheckpoint(nodeID: checkpoint.id, decision: decision)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(downstream.callCount, 1)
        XCTAssertEqual(execution.run?.status, .succeeded)
        XCTAssertEqual(execution.run?.state(for: checkpoint.id)?.outputs["guidance"]?.payload.textContent, "补充三组重复实验")
        XCTAssertEqual(execution.run?.state(for: checkpoint.id)?.checkpoint?.decision?.instruction, "补充三组重复实验")
    }

    func testTwoParallelCheckpointsResolveIndependentlyAndStopPreservesOtherBranch() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let checkpointA = registry.definition(for: "checkpoint")!.makeNode(x: 0, y: 0)
        let checkpointB = registry.definition(for: "checkpoint")!.makeNode(x: 0, y: 300)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [checkpointA, checkpointB])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingCheckpoints.count == 2 }
        let requests = execution.pendingCheckpoints
        let requestA = try XCTUnwrap(requests.first { $0.nodeID == checkpointA.id })
        let requestB = try XCTUnwrap(requests.first { $0.nodeID == checkpointB.id })
        execution.resolveCheckpoint(nodeID: checkpointA.id, decision: WorkflowCheckpointDecision(
            runID: requestA.runID, nodeID: requestA.nodeID, attemptID: requestA.attemptID,
            instruction: "A 继续"
        ))
        try await waitUntil { execution.run?.state(for: checkpointA.id)?.status == .succeeded }
        XCTAssertEqual(execution.run?.state(for: checkpointB.id)?.status, .awaitingCheckpoint)
        execution.resolveCheckpoint(nodeID: checkpointB.id, decision: WorkflowCheckpointDecision(
            runID: requestB.runID, nodeID: requestB.nodeID, attemptID: requestB.attemptID,
            stopped: true
        ))
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(execution.run?.state(for: checkpointA.id)?.outputs["guidance"]?.payload.textContent, "A 继续")
        XCTAssertEqual(execution.run?.state(for: checkpointB.id)?.status, .cancelled)
        XCTAssertEqual(execution.run?.status, .cancelled)
    }

    func testCheckpointRejectsMaterialFromAnotherProject() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let otherProjectID = workspace.addProject(name: "其他项目", field: "测试", summary: "")
        let foreignPaper = Paper(
            title: "外部项目论文", authors: "", year: "", venue: "", doi: "", tags: [],
            status: .unread, notes: "", fileName: nil, projectID: otherProjectID
        )
        workspace.papers.append(foreignPaper)
        let registry = WorkflowNodeRegistry()
        let checkpoint = registry.definition(for: "checkpoint")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [checkpoint])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingCheckpoint != nil }
        let request = try XCTUnwrap(execution.pendingCheckpoint)
        execution.resolveCheckpoint(nodeID: checkpoint.id, decision: WorkflowCheckpointDecision(
            runID: request.runID, nodeID: request.nodeID, attemptID: request.attemptID,
            instruction: "继续",
            materials: [WorkflowCheckpointMaterial(kind: .paper, title: foreignPaper.title, paperID: foreignPaper.id)]
        ))
        try await waitUntil { !execution.isRunning }
        let state = try XCTUnwrap(execution.run?.state(for: checkpoint.id))
        XCTAssertEqual(state.status, .failed)
        XCTAssertTrue(state.error?.contains("不属于当前项目") == true)
    }

    func testCheckpointImportedPDFIsCopiedAndRecordedWithKindAndSource() async throws {
        let directory = temporaryDirectory()
        let external = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        defer { remove(directory); remove(external) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let sourcePDF = external.appendingPathComponent("figure.pdf")
        try Data("%PDF-1.4\nR2 checkpoint".utf8).write(to: sourcePDF)
        let registry = WorkflowNodeRegistry()
        let checkpoint = registry.definition(for: "checkpoint")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [checkpoint])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.pendingCheckpoint != nil }
        let request = try XCTUnwrap(execution.pendingCheckpoint)
        let paper = try workspace.importPaper(from: sourcePDF, projectID: projectID)
        execution.resolveCheckpoint(nodeID: checkpoint.id, decision: WorkflowCheckpointDecision(
            runID: request.runID,
            nodeID: request.nodeID,
            attemptID: request.attemptID,
            instruction: "补充图表",
            materials: [WorkflowCheckpointMaterial(
                kind: .figure, title: paper.title, paperID: paper.id,
                relativePath: paper.fileName, locator: nil
            )]
        ))
        try await waitUntil { !execution.isRunning }
        let state = try XCTUnwrap(execution.run?.state(for: checkpoint.id))
        XCTAssertEqual(state.status, .succeeded)
        let decision = try XCTUnwrap(state.checkpoint?.decision)
        let material = try XCTUnwrap(decision.materials.first)
        XCTAssertEqual(material.kind, .figure)
        XCTAssertEqual(material.paperID, paper.id)
        XCTAssertEqual(material.relativePath, paper.fileName)
        XCTAssertTrue(material.relativePath?.hasPrefix("Papers/") == true)
        XCTAssertEqual(material.locator, "paper:\(paper.id.uuidString)")
        let copied = try XCTUnwrap(workspace.paperFileURL(paper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
        XCTAssertFalse(copied.path.contains(external.path))
    }

    func testAgentNodeContextContainsOnlyConnectedUpstreamAndIsPersisted() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let connected = registry.definition(for: "text_input")!.makeNode(x: 0, y: 0)
        var analysis = registry.definition(for: "agent_analysis")!.makeNode(x: 300, y: 0)
        let unrelated = registry.definition(for: "text_input")!.makeNode(x: 0, y: 300)
        var workflow = ResearchWorkflow(
            projectID: projectID, nodes: [connected, analysis, unrelated],
            edges: [WorkflowEdge(sourceNodeID: connected.id, sourcePortID: "text", targetNodeID: analysis.id, targetPortID: "documents")]
        )
        var connectedNode = connected
        connectedNode.parameters["text"] = .string("仅连接的上游正文")
        var unrelatedNode = unrelated
        unrelatedNode.parameters["text"] = .string("未连接节点的秘密")
        workflow.nodes = [connectedNode, analysis, unrelatedNode]
        let client = SharedStubModelClient()
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil, client: client)
        try await waitUntil { !execution.isRunning }
        let state = try XCTUnwrap(execution.run?.state(for: analysis.id))
        let packet = try XCTUnwrap(state.contextPacket)
        XCTAssertTrue(packet.userMessage.contains("仅连接的上游正文"))
        XCTAssertFalse(packet.userMessage.contains("未连接节点的秘密"))
        XCTAssertEqual(packet.block("node.instruction")?.source?.nodeID, analysis.id)
        XCTAssertTrue(packet.blocks.contains { $0.source?.nodeID == connected.id })
        XCTAssertFalse(packet.blocks.contains { $0.source?.nodeID == unrelated.id })
        XCTAssertTrue(client.systemPrompt.contains("<context-block id=\"node.rules\""))
        XCTAssertEqual(execution.run?.status, .succeeded)
    }

    func testLegacyNodeRunStateDecodesWithoutR2Fields() throws {
        let nodeID = UUID()
        let json = """
        {
          "nodeID": "\(nodeID.uuidString)",
          "status": "succeeded",
          "detail": "完成",
          "inputs": {},
          "outputs": {},
          "log": [],
          "cacheHit": false
        }
        """
        let state = try WorkflowJSON.makeDecoder().decode(WorkflowNodeRunState.self, from: Data(json.utf8))
        XCTAssertEqual(state.nodeID, nodeID)
        XCTAssertEqual(state.status, .succeeded)
        XCTAssertNil(state.contextPacket)
        XCTAssertNil(state.checkpoint)
        XCTAssertEqual(state.inputs.count, 0)
    }

    func testOrphanedCheckpointIsInterruptedWithoutRestoringActionableContinuation() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let checkpoint = WorkflowNode(kind: "checkpoint", title: "检查点", x: 0, y: 0)
        var run = WorkflowRun(workflow: ResearchWorkflow(projectID: projectID, nodes: [checkpoint]))
        run.status = .running
        var state = WorkflowNodeRunState(nodeID: checkpoint.id, status: .awaitingCheckpoint, detail: "等待补充")
        state.checkpoint = WorkflowCheckpointRecord(prompt: "补充 PDF", upstreamSummary: "上游")
        run.nodeStates = [state]
        workflowStore.recordRun(run)

        let interrupted = workflowStore.markInterruptedRuns()
        XCTAssertEqual(interrupted, [run.id])
        let loaded = try workflowStore.loadRun(id: run.id)
        XCTAssertEqual(loaded.status, .interrupted)
        XCTAssertEqual(loaded.state(for: checkpoint.id)?.status, .interrupted)
        XCTAssertNil(loaded.state(for: checkpoint.id)?.checkpoint?.decision)
        XCTAssertNotNil(loaded.state(for: checkpoint.id)?.checkpoint)

        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore)
        XCTAssertTrue(execution.pendingCheckpoints.isEmpty)
        let staleDecision = WorkflowCheckpointDecision(
            runID: run.id, nodeID: checkpoint.id, attemptID: UUID(), instruction: "旧提交"
        )
        execution.resolveCheckpoint(nodeID: checkpoint.id, decision: staleDecision)
        XCTAssertTrue(execution.pendingCheckpoints.isEmpty)
        XCTAssertEqual(try workflowStore.loadRun(id: run.id).status, .interrupted)
    }

    func testReplayUsesNewRunIDAndValidCompletedCacheWithoutRewritingOldRun() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let counting = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(
            kind: "test_cached_source", title: "缓存源", category: "测试", symbol: "text",
            outputs: [.output("report", "报告", .markdown)]
        ), executor: counting)
        let source = registry.definition(for: "test_cached_source")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [source])
        let first = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        first.run(workflow: workflow, runtime: nil)
        try await waitUntil { !first.isRunning }
        var oldRun = try XCTUnwrap(first.run)
        XCTAssertEqual(counting.callCount, 1)
        // Simulate the process being orphaned after this node's valid output
        // was persisted. The old run remains interrupted forever.
        oldRun.status = .interrupted
        oldRun.error = "模拟应用退出"
        workflowStore.recordRun(oldRun)

        try first.replay(from: oldRun.id)
        try await waitUntil { !first.isRunning && first.run?.id != oldRun.id }
        let replayed = try XCTUnwrap(first.run)
        XCTAssertNotEqual(replayed.id, oldRun.id)
        XCTAssertEqual(replayed.status, .succeeded)
        XCTAssertEqual(replayed.state(for: source.id)?.cacheHit, true)
        XCTAssertEqual(counting.callCount, 1)
        let reloadedOld = try workflowStore.loadRun(id: oldRun.id)
        XCTAssertEqual(reloadedOld.id, oldRun.id)
        XCTAssertEqual(reloadedOld.status, .interrupted)
        XCTAssertEqual(reloadedOld.error, "模拟应用退出")
    }

    func testReportDeliveryWritesManifestAndEmptyReportFailsWithoutSuccessRecord() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let citation = Citation(paperID: UUID(), title: "真实论文", locator: "第 3 页", excerpt: "摘录")
        let attachment = WorkflowFileRef(relativePath: "Artifacts/old/table.csv", fileName: "table.csv", byteCount: 12)
        registry.register(WorkflowNodeDefinition(
            kind: "test_delivery_source", title: "交付输入", category: "测试", symbol: "doc",
            outputs: [
                .output("report", "报告", .markdown),
                .output("citations", "引用", .citations),
                .output("files", "附件", .fileRefs)
            ]
        ), executor: FixedOutputExecutor(outputs: [
            "report": WorkflowValue(payload: .markdown("# 结果\n\n实验重复三次，结论稳定。")),
            "citations": WorkflowValue(payload: .citations([citation])),
            "files": WorkflowValue(payload: .fileRefs([attachment]))
        ]))
        let source = registry.definition(for: "test_delivery_source")!.makeNode(x: 0, y: 0)
        var report = registry.definition(for: "report_output")!.makeNode(x: 300, y: 0)
        report.parameters["delivery_type"] = .string(WorkflowDeliveryType.experimentReport.rawValue)
        report.parameters["requirements"] = .string("包含方法、结果与局限")
        let workflow = ResearchWorkflow(
            projectID: projectID, nodes: [source, report],
            edges: [
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "report", targetNodeID: report.id, targetPortID: "report"),
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "citations", targetNodeID: report.id, targetPortID: "citations"),
                WorkflowEdge(sourceNodeID: source.id, sourcePortID: "files", targetNodeID: report.id, targetPortID: "attachments")
            ]
        )
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        let issues = execution.validate(workflow)
        XCTAssertTrue(issues.isEmpty, "Issues: \(issues.map(\.message))")
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let run = try XCTUnwrap(execution.run)
        XCTAssertEqual(run.status, .succeeded)
        let state = try XCTUnwrap(run.state(for: report.id))
        let manifestText = try XCTUnwrap(state.outputs["manifest"]?.payload.textContent)
        let manifest = try WorkflowJSON.makeDecoder().decode(WorkflowDeliveryManifest.self, from: Data(manifestText.utf8))
        XCTAssertEqual(manifest.type, .experimentReport)
        XCTAssertEqual(manifest.status, "succeeded")
        XCTAssertEqual(manifest.workflowRunID, run.id)
        XCTAssertEqual(manifest.nodeID, report.id)
        XCTAssertEqual(manifest.workflowID, workflow.id)
        XCTAssertEqual(manifest.citationCount, 1)
        XCTAssertEqual(manifest.attachments.count, 1)
        XCTAssertEqual(manifest.attachments.first?.sourceNodeID, source.id)
        XCTAssertEqual(manifest.attachments.first?.sourcePortID, "files")
        XCTAssertEqual(manifest.mainFile.hasSuffix(".md"), true)
        let runDirectory = try workflowStore.runDirectory(for: run.id)
        let mainURL = runDirectory.appendingPathComponent(manifest.mainFile)
        let mainText = try String(contentsOf: mainURL, encoding: .utf8)
        XCTAssertTrue(mainText.contains("实验报告"))
        XCTAssertTrue(mainText.contains("包含方法、结果与局限"))
        XCTAssertTrue(mainText.contains("实验重复三次"))
        XCTAssertTrue(execution.executionRecords.contains { $0.operation == "report_delivery" && $0.status == .succeeded })

        // Empty report: no manifest output, no successful delivery index.
        let emptyRegistry = WorkflowNodeRegistry()
        emptyRegistry.register(WorkflowNodeDefinition(
            kind: "test_empty_source", title: "空输入", category: "测试", symbol: "doc",
            outputs: [.output("report", "报告", .markdown)]
        ), executor: FixedOutputExecutor(outputs: ["report": WorkflowValue(payload: .markdown("  \n"))]))
        let emptySource = emptyRegistry.definition(for: "test_empty_source")!.makeNode(x: 0, y: 0)
        let emptyReport = emptyRegistry.definition(for: "report_output")!.makeNode(x: 300, y: 0)
        let emptyWorkflow = ResearchWorkflow(
            projectID: projectID, nodes: [emptySource, emptyReport],
            edges: [WorkflowEdge(sourceNodeID: emptySource.id, sourcePortID: "report", targetNodeID: emptyReport.id, targetPortID: "report")]
        )
        let emptyExecution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: emptyRegistry)
        emptyExecution.run(workflow: emptyWorkflow, runtime: nil)
        try await waitUntil { !emptyExecution.isRunning }
        let emptyState = try XCTUnwrap(emptyExecution.run?.state(for: emptyReport.id))
        XCTAssertEqual(emptyState.status, .failed)
        XCTAssertNil(emptyState.outputs["manifest"])
        XCTAssertFalse(emptyExecution.executionRecords.contains { $0.workflowID == emptyWorkflow.id && $0.operation == "report_delivery" })
        let emptyRunDirectory = try workflowStore.runDirectory(for: try XCTUnwrap(emptyExecution.run?.id))
        let files = try FileManager.default.contentsOfDirectory(atPath: emptyRunDirectory.path)
        XCTAssertFalse(files.contains { $0.hasSuffix("manifest.json") })
    }

    func testReplayReExecutesReportDeliveryIntoNewRunDirectory() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let source = registry.definition(for: "text_input")!.makeNode(x: 0, y: 0)
        var sourceNode = source
        sourceNode.parameters["text"] = .string("可复用的非空报告")
        let report = registry.definition(for: "report_output")!.makeNode(x: 300, y: 0)
        let workflow = ResearchWorkflow(
            projectID: projectID, nodes: [sourceNode, report],
            edges: [WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: report.id, targetPortID: "report")]
        )
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let oldRun = try XCTUnwrap(execution.run)
        let oldManifest = try XCTUnwrap(oldRun.state(for: report.id)?.outputs["manifest"]?.payload.textContent)
        var orphaned = oldRun
        orphaned.status = .interrupted
        workflowStore.recordRun(orphaned)

        try execution.replay(from: oldRun.id)
        try await waitUntil { !execution.isRunning && execution.run?.id != oldRun.id }
        let newRun = try XCTUnwrap(execution.run)
        let newState = try XCTUnwrap(newRun.state(for: report.id))
        XCTAssertNotEqual(newState.cacheHit, true)
        let newManifestText = try XCTUnwrap(newState.outputs["manifest"]?.payload.textContent)
        let newManifest = try WorkflowJSON.makeDecoder().decode(WorkflowDeliveryManifest.self, from: Data(newManifestText.utf8))
        XCTAssertNotEqual(newManifest.workflowRunID, oldRun.id)
        XCTAssertEqual(newManifest.workflowRunID, newRun.id)
        XCTAssertNotEqual(oldManifest, newManifestText)
        let newDirectory = try workflowStore.runDirectory(for: newRun.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: newDirectory.appendingPathComponent(newManifest.mainFile).path))
    }

    func testLegacyReportNodeWithoutDeliveryParametersDefaultsToResearchReport() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let node = WorkflowNode(
            kind: "report_output", title: "旧报告", x: 0, y: 0,
            parameters: ["title": .string("旧报告")],
            inputs: [.input("report", "报告", .markdown)],
            outputs: [.output("file", "文件", .fileRefs)]
        )
        let workflow = ResearchWorkflow(nodes: [node])
        store.upsert(workflow)
        let loaded = try XCTUnwrap(store.snapshot.workflows.first?.nodes.first)
        XCTAssertEqual(loaded.parameters["delivery_type"]?.stringValue, WorkflowDeliveryType.researchReport.rawValue)
        XCTAssertNotNil(loaded.parameters["requirements"])
        XCTAssertTrue(loaded.inputs.contains { $0.id == "citations" })
        XCTAssertTrue(loaded.outputs.contains { $0.id == "manifest" })
    }

    func testResumeCreatesLinkedRunAndSecondConcurrentResumeIsRejected() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let counting = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(
            kind: "test_resume_source", title: "源", category: "测试", symbol: "text",
            outputs: [.output("report", "报告", .markdown)]
        ), executor: counting)
        let node = registry.definition(for: "test_resume_source")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let oldRun = try XCTUnwrap(execution.run)
        var interrupted = oldRun
        interrupted.status = .interrupted
        interrupted.finishedAt = Date()
        workflowStore.recordRun(interrupted)

        let newID = try execution.resume(from: oldRun.id, runtime: nil)
        XCTAssertThrowsError(try execution.resume(from: oldRun.id, runtime: nil)) { error in
            XCTAssertEqual(error as? WorkflowResumeError, .runActive)
        }
        try await waitUntil { !execution.isRunning }
        let resumed = try XCTUnwrap(execution.run)
        XCTAssertEqual(resumed.id, newID)
        XCTAssertEqual(resumed.parentRunID, oldRun.id)
        XCTAssertEqual(resumed.rootRunID, oldRun.id)
        XCTAssertEqual(resumed.reason, "resume")
        XCTAssertEqual(resumed.state(for: node.id)?.cacheHit, true)
        XCTAssertEqual(counting.callCount, 1)
        XCTAssertTrue(resumed.events.contains { $0.kind == "run_continued" && $0.parentRunID == oldRun.id })
        XCTAssertEqual(try workflowStore.loadRun(id: oldRun.id).status, .interrupted)
    }

    func testScopedNodeRerunDoesNotExecuteDownstreamAndMarksItPreserved() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let sourceCount = CountingCacheExecutor()
        let middleCount = CountingCacheExecutor()
        let downstreamCount = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(kind: "test_scope_source", title: "源", category: "测试", symbol: "text", outputs: [.output("text", "文本", .text)]), executor: sourceCount)
        registry.register(WorkflowNodeDefinition(kind: "test_scope_middle", title: "中间", category: "测试", symbol: "text", inputs: [.input("text", "文本", .text, required: false)], outputs: [.output("text", "文本", .text)]), executor: middleCount)
        registry.register(WorkflowNodeDefinition(kind: "test_scope_down", title: "下游", category: "测试", symbol: "text", inputs: [.input("text", "文本", .text, required: false)], outputs: [.output("text", "文本", .text)]), executor: downstreamCount)
        let source = registry.definition(for: "test_scope_source")!.makeNode(x: 0, y: 0)
        let middle = registry.definition(for: "test_scope_middle")!.makeNode(x: 300, y: 0)
        let down = registry.definition(for: "test_scope_down")!.makeNode(x: 600, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [source, middle, down], edges: [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "text", targetNodeID: middle.id, targetPortID: "text"),
            WorkflowEdge(sourceNodeID: middle.id, sourcePortID: "text", targetNodeID: down.id, targetPortID: "text")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let oldRun = try XCTUnwrap(execution.run)
        let plan = try XCTUnwrap(WorkflowRerunPlan(workflow: workflow, targetNodeID: middle.id, scope: .nodeOnly))
        execution.retry(plan: plan, workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        let newRun = try XCTUnwrap(execution.run)
        XCTAssertEqual(newRun.parentRunID, oldRun.id)
        XCTAssertEqual(newRun.affectedNodeIDs, [middle.id])
        XCTAssertEqual(middleCount.callCount, 2)
        XCTAssertEqual(sourceCount.callCount, 1)
        XCTAssertEqual(downstreamCount.callCount, 1)
        XCTAssertEqual(newRun.state(for: down.id)?.preservedOutOfScope, true)
        XCTAssertEqual(newRun.state(for: down.id)?.cacheHit, false)
        XCTAssertEqual(newRun.state(for: source.id)?.status, .succeeded)
    }

    func testChangedUpstreamForcesDownstreamRecomputeEvenWhenPayloadLooksSame() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let source = MutableTextExecutor(text: "v1")
        let middle = CountingCacheExecutor()
        let sink = CountingCacheExecutor()
        registry.register(WorkflowNodeDefinition(kind: "test_invalidation_source", title: "源", category: "测试", symbol: "text", outputs: [.output("text", "文本", .text)]), executor: source)
        registry.register(WorkflowNodeDefinition(kind: "test_invalidation_middle", title: "中间", category: "测试", symbol: "text", inputs: [.input("text", "文本", .text, required: false)], outputs: [.output("report", "报告", .markdown)]), executor: middle)
        registry.register(WorkflowNodeDefinition(kind: "test_invalidation_sink", title: "下游", category: "测试", symbol: "text", inputs: [.input("report", "报告", .markdown, required: false)], outputs: [.output("report", "报告", .markdown)]), executor: sink)
        var a = registry.definition(for: "test_invalidation_source")!.makeNode(x: 0, y: 0)
        let b = registry.definition(for: "test_invalidation_middle")!.makeNode(x: 300, y: 0)
        let c = registry.definition(for: "test_invalidation_sink")!.makeNode(x: 600, y: 0)
        var workflow = ResearchWorkflow(projectID: projectID, nodes: [a, b, c], edges: [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "text", targetNodeID: b.id, targetPortID: "text"),
            WorkflowEdge(sourceNodeID: b.id, sourcePortID: "report", targetNodeID: c.id, targetPortID: "report")
        ])
        workflow.version = 1
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(middle.callCount, 1)
        XCTAssertEqual(sink.callCount, 1)

        source.text = "v2"
        a.parameters["instruction"] = .string("changed-source-config")
        workflow.nodes[0] = a
        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(middle.callCount, 2, "上游输入变化必须使中间节点失效")
        XCTAssertEqual(sink.callCount, 2, "失效必须沿下游传播，不能因输出碰巧相同而复用")
        XCTAssertEqual(execution.run?.state(for: a.id)?.cacheHit, false)
        XCTAssertEqual(execution.run?.state(for: b.id)?.cacheHit, false)
        XCTAssertEqual(execution.run?.state(for: c.id)?.cacheHit, false)
    }

    func testEnabledAnnotationConstraintEntersNodeContextAndCacheKey() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let node = registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let annotation = WorkflowAnnotation(
            text: "必须保留原始 DOI，不得补全缺失引文",
            x: 0, y: 0, width: 180,
            isExecutionConstraint: true,
            targetNodeIDs: [node.id]
        )
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node], annotations: [annotation])
        let client = SharedStubModelClient()
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil, client: client)
        try await waitUntil { !execution.isRunning }
        XCTAssertEqual(execution.run?.status, .succeeded)
        let packet = try XCTUnwrap(execution.run?.state(for: node.id)?.contextPacket)
        XCTAssertTrue(packet.systemPrompt.contains("必须保留原始 DOI"))
        XCTAssertNotNil(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertTrue(execution.run?.events.contains { $0.kind == "constraints_applied" } == true)
    }

    func testStopEventContainsCompletedNodesAndRelativeArtifactPaths() async throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(workspace.projects.first?.id)
        let registry = WorkflowNodeRegistry()
        let source = registry.definition(for: "test_stop_source") ?? WorkflowNodeDefinition(kind: "test_stop_source", title: "源", category: "测试", symbol: "text", outputs: [.output("file", "文件", .fileRefs)])
        registry.register(source, executor: FixedOutputExecutor(outputs: ["file": WorkflowValue(payload: .fileRefs([WorkflowFileRef(relativePath: "report.md", fileName: "report.md", byteCount: 10)]))]))
        registry.register(WorkflowNodeDefinition(kind: "test_stop_block", title: "阻塞", category: "测试", symbol: "pause", inputs: [.input("file", "文件", .fileRefs, required: false)]), executor: BlockingExecutor())
        let a = source.makeNode(x: 0, y: 0)
        let b = registry.definition(for: "test_stop_block")!.makeNode(x: 300, y: 0)
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [a, b], edges: [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "file", targetNodeID: b.id, targetPortID: "file")
        ])
        let execution = WorkflowExecutionViewModel(workflowStore: workflowStore, workspaceStore: workspace, agentStore: agentStore, registry: registry)
        execution.run(workflow: workflow, runtime: nil)
        try await waitUntil { execution.run?.state(for: b.id)?.status == .running }
        execution.cancel()
        try await waitUntil { !execution.isRunning }
        let event = try XCTUnwrap(execution.run?.events.first { $0.kind == "stop_requested" })
        XCTAssertTrue(event.nodeIDs.contains(a.id))
        XCTAssertTrue(event.relativePaths.contains("report.md"))
        XCTAssertFalse(event.detail.contains(directory.path))
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "Condition not met before timeout")
    }
}

@MainActor
private final class SharedStubModelClient: AgentModelClient {
    private(set) var systemPrompt = ""
    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        self.systemPrompt = systemPrompt
        onText("分析完成")
        return ModelTurn(text: "分析完成", toolCalls: [])
    }
}

@MainActor
private struct FixedOutputExecutor: WorkflowNodeExecutor {
    let outputs: [String: WorkflowValue]
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] { outputs }
}

@MainActor
private final class MutableTextExecutor: WorkflowNodeExecutor {
    var text: String
    init(text: String) { self.text = text }
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        ["text": WorkflowValue(payload: .text(text))]
    }
}

@MainActor
private final class FlakyExecutor: WorkflowNodeExecutor {
    var shouldFail = true
    private(set) var callCount = 0
    private(set) var receivedInstructions: [String] = []

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        callCount += 1
        receivedInstructions.append(node.parameters["instruction"]?.stringValue ?? "")
        if shouldFail {
            throw WorkflowExecutionError.invalidParameter("第一次失败")
        }
        return ["text": WorkflowValue(payload: .text("recovered"))]
    }
}

@MainActor
private struct BlockingExecutor: WorkflowNodeExecutor {
    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        try Task.checkCancellation()
        try await Task.sleep(nanoseconds: 30_000_000_000)
        return [:]
    }
}

@MainActor
private final class CountingExecutor: WorkflowNodeExecutor {
    private(set) var callCount = 0

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        callCount += 1
        return [:]
    }
}

@MainActor
private final class StuckApprovalExecutor: WorkflowNodeExecutor {
    private var continuation: CheckedContinuation<Void, Never>?

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let note = ProposedNote(title: "超时审批", content: "不应写入", projectID: context.workflow.projectID)
        _ = await context.approval(node.id, note)
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        return [:]
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class CancellationRaceApprovalExecutor: WorkflowNodeExecutor {
    let projectID: UUID
    private(set) var attemptCount = 0
    private(set) var approvalResults: [Bool] = []
    private var firstGate: CheckedContinuation<Void, Never>?

    init(projectID: UUID) { self.projectID = projectID }

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        attemptCount += 1
        if attemptCount == 1 {
            await withCheckedContinuation { continuation in
                firstGate = continuation
            }
        }
        let approved = await context.approval(node.id, ProposedNote(title: "取消竞态", content: "验证", projectID: projectID))
        approvalResults.append(approved)
        guard approved else { throw WorkflowExecutionError.rejected }
        return ["artifact": WorkflowValue(payload: .json("""
        {"approved":true,"title":"取消竞态","content":"新运行批准","projectID":"\(projectID.uuidString)"}
        """))]
    }

    func releaseFirstGate() {
        firstGate?.resume()
        firstGate = nil
    }
}

@MainActor
private final class CrossRunApprovalExecutor: WorkflowNodeExecutor {
    private(set) var attemptCount = 0
    private(set) var approvalResults: [Bool] = []
    private var gates: [Int: CheckedContinuation<Void, Never>] = [:]

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        attemptCount += 1
        let index = attemptCount
        if index > 1 {
            let approved = await context.approval(node.id, ProposedNote(title: "跨运行隔离", content: "仅第二次写入", projectID: context.workflow.projectID))
            approvalResults.append(approved)
            guard approved else { throw WorkflowExecutionError.rejected }
            return ["artifact": WorkflowValue(payload: .json("""
            {"approved":true,"title":"跨运行隔离","content":"第二次批准","projectID":"\(context.workflow.projectID?.uuidString ?? "")"}
            """))]
        }

        await withCheckedContinuation { continuation in
            gates[index] = continuation
        }
        let approved = await context.approval(node.id, ProposedNote(title: "旧请求", content: "不应写入", projectID: context.workflow.projectID))
        approvalResults.append(approved)
        throw WorkflowExecutionError.rejected
    }

    func releaseGate(for index: Int) {
        gates[index]?.resume()
        gates.removeValue(forKey: index)
    }
}

@MainActor
private final class LateSuccessExecutor: WorkflowNodeExecutor {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var started = false
    private(set) var finished = false
    private var payload = ""

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        started = true
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        finished = true
        return ["artifact": WorkflowValue(payload: .json(payload))]
    }

    func release(with payload: String) {
        self.payload = payload
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class CountingCacheExecutor: WorkflowNodeExecutor {
    private(set) var callCount = 0

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        callCount += 1
        return ["report": WorkflowValue(payload: .markdown("result"))]
    }
}

@MainActor
private struct ApprovalStubExecutor: WorkflowNodeExecutor {
    let outputs: [String: WorkflowValue]

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let note = ProposedNote(title: "工作流结论", content: "只写一次", projectID: context.workflow.projectID)
        let approved = await context.approval(node.id, note)
        guard approved else { throw WorkflowExecutionError.rejected }
        return outputs
    }
}
