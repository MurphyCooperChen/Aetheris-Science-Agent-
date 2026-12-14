import XCTest
@testable import ResearchOS

@MainActor
final class WorkflowResearchExecutionTests: XCTestCase {
    func testChemistryNodeApprovalProducesJSONAndFile() async throws {
        let hasRDKit = await ResearchExecutionService().detectRuntime().rdkitAvailable
        try XCTSkipUnless(hasRDKit, "缺少 RDKit")
        let fixture = try makeFixture(kind: "chemistry_descriptors")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var node = fixture.node
        node.parameters["smiles"] = .string("CCO")
        let context = fixture.context(approval: { _, _, _, _ in true })
        let executor = try XCTUnwrap(ResearchNodes.makeExecutor(kind: node.kind))
        let outputs = try await executor.execute(node: node, context: context)
        let json = try XCTUnwrap(outputs["json"]?.payload.textContent)
        XCTAssertTrue(json.contains("C2H6O"))
        if case .fileRefs(let files) = try XCTUnwrap(outputs["files"]?.payload) {
            XCTAssertEqual(files.count, 1)
            XCTAssertTrue(files.first?.relativePath.contains("Artifacts/Executions/") == true)
        } else {
            XCTFail("Expected file outputs")
        }
    }

    func testDatasetNodeApprovalProducesRealReportAndFiles() async throws {
        let fixture = try makeFixture(kind: "dataset_analysis")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let dataset = try fixture.addDataset()
        var node = fixture.node
        node.parameters["dataset_id"] = .string(dataset.id.uuidString)
        let context = fixture.context(approval: { _, _, _, _ in true })
        let executor = try XCTUnwrap(ResearchNodes.makeExecutor(kind: node.kind))
        let outputs = try await executor.execute(node: node, context: context)
        let report = outputs["report"]?.payload.textContent ?? ""
        XCTAssertTrue(report.contains("已分析行数：2"), "Unexpected report: \(report)")
        if case .fileRefs(let files) = try XCTUnwrap(outputs["files"]?.payload) {
            XCTAssertEqual(files.count, 3)
            XCTAssertTrue(files.contains { $0.relativePath.hasSuffix("dataset-analysis.json") })
            XCTAssertTrue(files.contains { $0.relativePath.hasSuffix("dataset-analysis.md") })
            XCTAssertTrue(files.contains { $0.relativePath.hasSuffix("numeric-distributions.png") })
        } else {
            XCTFail("Expected file outputs")
        }
    }

    func testDatasetNodeRejectionDoesNotExecute() async throws {
        let fixture = try makeFixture(kind: "dataset_analysis")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let dataset = try fixture.addDataset()
        var node = fixture.node
        node.parameters["dataset_id"] = .string(dataset.id.uuidString)
        let context = fixture.context(approval: { _, _, _, _ in false })
        let executor = try XCTUnwrap(ResearchNodes.makeExecutor(kind: node.kind))
        do {
            _ = try await executor.execute(node: node, context: context)
            XCTFail("Expected rejection")
        } catch let error as WorkflowExecutionError {
            guard case .rejected = error else { return XCTFail("Wrong error: \(error)") }
        }
        let records = ResearchExecutionStore(root: fixture.root, paths: fixture.store.paths).records
        XCTAssertEqual(records.first?.status, .denied)
        XCTAssertTrue(records.first?.artifacts.isEmpty == true)
    }

    func testLiteratureNodeApprovalUsesInjectedClientAndWritesOnlyArtifacts() async throws {
        let fixture = try makeFixture(kind: "literature_search")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var node = fixture.node
        node.parameters["query"] = .string("perovskite")
        LiteratureWorkflowMockProtocol.reset()
        LiteratureWorkflowMockProtocol.handler = { request in
            let data = try JSONSerialization.data(withJSONObject: [
                "message": ["items": [["DOI": "10.1/workflow", "title": ["Workflow Paper"]]]]
            ])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, data)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LiteratureWorkflowMockProtocol.self]
        let literature = LiteratureSearchClient(session: URLSession(configuration: configuration))
        let execution = WorkflowExecutionViewModel(
            workflowStore: fixture.workflowStore,
            workspaceStore: fixture.store,
            agentStore: fixture.agentStore,
            literatureClient: literature
        )
        let workflow = ResearchWorkflow(projectID: fixture.workflow.projectID, nodes: [node])
        try await runApproved(execution: execution, workflow: workflow)
        let state = try XCTUnwrap(execution.run?.state(for: node.id))
        XCTAssertEqual(state.status, .succeeded, state.error ?? "")
        XCTAssertTrue(state.outputs["report"]?.payload.textContent?.contains("Workflow Paper") == true)
        let records = ResearchExecutionStore(root: fixture.root, paths: fixture.store.paths)
        XCTAssertEqual(records.records.first?.status, .succeeded)
        XCTAssertEqual(records.records.first?.artifacts.count, 2)
        XCTAssertTrue(fixture.store.papers.isEmpty)
        LiteratureWorkflowMockProtocol.reset()
    }

    func testStaleApprovalCardCannotApproveRetriedAttempt() async throws {
        let fixture = try makeFixture(kind: "dataset_analysis")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let dataset = try fixture.addDataset()
        var node = fixture.node
        node.parameters["dataset_id"] = .string(dataset.id.uuidString)
        let execution = WorkflowExecutionViewModel(
            workflowStore: fixture.workflowStore,
            workspaceStore: fixture.store,
            agentStore: fixture.agentStore
        )
        let workflow = ResearchWorkflow(projectID: fixture.workflow.projectID, nodes: [node])
        execution.run(workflow: workflow, runtime: nil)
        try await waitForWorkflow { execution.pendingApproval?.action?.executionID != nil }
        let stale = try XCTUnwrap(execution.pendingApproval)
        let staleExecutionID = try XCTUnwrap(stale.action?.executionID)
        execution.cancelNode(node.id)
        try await waitForWorkflow { !execution.isRunning }

        execution.retryFailedNodes(workflow: workflow, runtime: nil)
        try await waitForWorkflow { execution.pendingApproval?.action?.executionID != nil }
        let current = try XCTUnwrap(execution.pendingApproval)
        XCTAssertNotEqual(current.id, stale.id)
        XCTAssertNotEqual(current.action?.executionID, staleExecutionID)

        execution.resolveApproval(
            nodeID: node.id, approvalID: stale.id,
            executionID: staleExecutionID, approved: true
        )
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertNotNil(execution.pendingApproval)
        XCTAssertEqual(ResearchExecutionStore(root: fixture.root, paths: fixture.store.paths)
            .record(id: current.action?.executionID ?? UUID())?.status, .awaitingApproval)

        execution.resolveApproval(
            nodeID: node.id, approvalID: current.id,
            executionID: current.action?.executionID, approved: false
        )
        try await waitForWorkflow { !execution.isRunning }
        XCTAssertEqual(ResearchExecutionStore(root: fixture.root, paths: fixture.store.paths)
            .record(id: current.action?.executionID ?? UUID())?.status, .denied)
    }

    func testDatasetScriptAndRuntimeChangesInvalidateCache() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrewWorkflowCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let agentStore = AgentStore(storageDirectory: root)
        let workflowStore = WorkflowStore(storageDirectory: root)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let input = store.paths.datasets.appendingPathComponent("cache-data.csv")
        try "x\n1\n".write(to: input, atomically: true, encoding: .utf8)
        let dataset = ResearchDataset(
            name: "Cache", fileName: input.lastPathComponent,
            headers: ["x"], rowCount: 1, preview: [], projectID: projectID
        )
        store.datasets.append(dataset)
        let node = WorkflowNode(
            kind: "dataset_analysis", title: "统计数据集", x: 0, y: 0,
            parameters: ["dataset_id": .string(dataset.id.uuidString)],
            inputs: [.input("dataset", "数据集", .datasetRefs, required: false)],
            outputs: [.output("report", "报告", .markdown), .output("json", "JSON", .json), .output("files", "文件", .fileRefs)]
        )
        let workflow = ResearchWorkflow(projectID: projectID, nodes: [node])
        let runtime = CacheExecutionRuntime()
        let registry = WorkflowNodeRegistry()
        let execution = WorkflowExecutionViewModel(
            workflowStore: workflowStore, workspaceStore: store, agentStore: agentStore,
            registry: registry, executionRuntime: runtime
        )
        try await runApproved(execution: execution, workflow: workflow)
        XCTAssertEqual(runtime.runCount, 1)
        let firstKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)

        try await runApproved(execution: execution, workflow: workflow, retry: true)
        XCTAssertEqual(runtime.runCount, 1)
        XCTAssertEqual(execution.run?.state(for: node.id)?.cacheHit, true)

        try "x\n1\n2\n".write(to: input, atomically: true, encoding: .utf8)
        try await runApproved(execution: execution, workflow: workflow, retry: true)
        XCTAssertEqual(runtime.runCount, 2)
        let dataKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertNotEqual(firstKey, dataKey)

        runtime.scriptHash = String(repeating: "b", count: 64)
        try await runApproved(execution: execution, workflow: workflow, retry: true)
        XCTAssertEqual(runtime.runCount, 3)
        let scriptKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertNotEqual(dataKey, scriptKey)

        runtime.runtimeVersion = "test-version-2"
        try await runApproved(execution: execution, workflow: workflow, retry: true)
        XCTAssertEqual(runtime.runCount, 4)
        let runtimeKey = try XCTUnwrap(execution.run?.state(for: node.id)?.cacheKey)
        XCTAssertNotEqual(scriptKey, runtimeKey)
    }

    func testCancellingWorkflowMarksPendingExecutionCancelled() async throws {
        let fixture = try makeFixture(kind: "dataset_analysis")
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let dataset = try fixture.addDataset()
        var node = fixture.node
        node.parameters["dataset_id"] = .string(dataset.id.uuidString)
        let execution = WorkflowExecutionViewModel(
            workflowStore: fixture.workflowStore,
            workspaceStore: fixture.store,
            agentStore: fixture.agentStore
        )
        let workflow = ResearchWorkflow(projectID: fixture.workflow.projectID, nodes: [node])
        execution.run(workflow: workflow, runtime: nil)
        try await waitForWorkflow { execution.pendingApproval?.action?.executionID != nil }
        let executionID = try XCTUnwrap(execution.pendingApproval?.action?.executionID)
        execution.cancel()
        try await waitForWorkflow { !execution.isRunning }
        let records = ResearchExecutionStore(root: fixture.root, paths: fixture.store.paths)
        XCTAssertEqual(records.record(id: executionID)?.status, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fixture.store.paths.artifacts.appendingPathComponent("Executions").path
        ))
    }

    private func runApproved(
        execution: WorkflowExecutionViewModel,
        workflow: ResearchWorkflow,
        retry: Bool = false
    ) async throws {
        if retry {
            execution.retryFailedNodes(workflow: workflow, runtime: nil)
        } else {
            execution.run(workflow: workflow, runtime: nil)
        }
        try await waitForWorkflow { execution.pendingApproval != nil || !execution.isRunning }
        if let approval = execution.pendingApproval {
            execution.resolveApproval(
                nodeID: UUID(uuidString: approval.toolCallID),
                approvalID: approval.id,
                executionID: approval.action?.executionID,
                approved: true
            )
        }
        try await waitForWorkflow { !execution.isRunning }
    }

    private func waitForWorkflow(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Condition timed out")
    }

    private func makeFixture(kind: String) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrewWorkflowExecution-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = WorkspaceStore(storageDirectory: root)
        let agentStore = AgentStore(storageDirectory: root)
        let workflowStore = WorkflowStore(storageDirectory: root)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let workflow = ResearchWorkflow(name: "Execution", projectID: projectID)
        let node = WorkflowNode(
            kind: kind, title: kind, x: 0, y: 0,
            parameters: [:],
            inputs: kind == "dataset_analysis" ? [.input("dataset", "数据集", .datasetRefs, required: false)] : [.input("smiles", "SMILES", .text, required: false)],
            outputs: [.output("json", "JSON", .json), .output("report", "报告", .markdown), .output("files", "文件", .fileRefs)]
        )
        let executionStore = ResearchExecutionStore(root: root, paths: store.paths, writeGate: store.writeGate)
        let analysis = ResearchAnalysisService(workspaceStore: store, executionStore: executionStore, agentStore: agentStore)
        return Fixture(
            root: root, store: store, agentStore: agentStore, workflowStore: workflowStore,
            workflow: workflow, node: node,
            executionStore: executionStore, analysis: analysis
        )
    }

    @MainActor
    private struct Fixture {
        let root: URL
        let store: WorkspaceStore
        let agentStore: AgentStore
        let workflowStore: WorkflowStore
        let workflow: ResearchWorkflow
        let node: WorkflowNode
        let executionStore: ResearchExecutionStore
        let analysis: ResearchAnalysisService

        func addDataset() throws -> ResearchDataset {
            let projectID = try XCTUnwrap(store.projects.first?.id)
            let url = store.paths.datasets.appendingPathComponent("workflow-data.csv")
            try "x\n1\n2\n".write(to: url, atomically: true, encoding: .utf8)
            let dataset = ResearchDataset(
                name: "Workflow Data", fileName: url.lastPathComponent,
                headers: ["x"], rowCount: 2, preview: [], projectID: projectID
            )
            store.datasets.append(dataset)
            return dataset
        }

        func context(approval: @escaping @MainActor (UUID, UUID, ResearchApprovalAction, String) async -> Bool) -> WorkflowExecutionContext {
            let runDirectory = store.paths.artifacts.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
            let values = WorkflowValueStore(directory: runDirectory, writeGate: store.writeGate)
            return WorkflowExecutionContext(
                workflow: workflow,
                runID: UUID(),
                project: store.projects.first,
                workspaceStore: store,
                inputs: [:],
                valueStore: values,
                logEvent: { _, _, _ in },
                requestApproval: { _, _, _ in true },
                requestExecutionApproval: approval,
                analysisService: analysis,
                executionStore: executionStore
            )
        }
    }
}

@MainActor
private final class LiteratureWorkflowMockProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }
    static func reset() { lock.lock(); _handler = nil; lock.unlock() }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@MainActor
private final class CacheExecutionRuntime: ResearchExecutionOperations {
    var scriptHash = String(repeating: "a", count: 64)
    var runtimeVersion = "cache-test"
    private(set) var runCount = 0

    func detectRuntime() async -> PythonRuntime {
        PythonRuntime(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            pythonVersion: "3.9.6", rdkitVersion: runtimeVersion,
            pythonAvailable: true, detectionMessage: nil
        )
    }

    func scriptSHA256(for operation: ResearchScriptOperation) throws -> String {
        scriptHash
    }

    func runFixed(
        operation: ResearchScriptOperation,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval,
        outputLimit: Int,
        standardInput: Data?
    ) async throws -> ResearchProcessResult {
        runCount += 1
        let response: [String: Any] = [
            "ok": true, "rowCount": 1, "columnCount": 1, "truncated": false,
            "analysis": ["ok": true, "rowCount": 1, "columnCount": 1, "truncated": false],
            "markdown": "# 分析\n",
        ]
        let data = try JSONSerialization.data(withJSONObject: response)
        let output = String(decoding: data, as: UTF8.self)
        return ResearchProcessResult(
            status: .succeeded, exitCode: 0, standardOutput: output, standardError: "",
            outputTruncated: false, duration: 0.01
        )
    }
}
