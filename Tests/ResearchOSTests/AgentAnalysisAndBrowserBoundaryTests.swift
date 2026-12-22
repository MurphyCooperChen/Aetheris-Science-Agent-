import XCTest
@testable import ResearchOS

@MainActor
final class AgentAnalysisAndBrowserBoundaryTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        temporaryDirectories.forEach { try? FileManager.default.removeItem(at: $0) }
        temporaryDirectories = []
        super.tearDown()
    }

    func testBrowserNoWebViewErrorMessageIsActionable() {
        let error = BrowserToolError.noWebView
        XCTAssertTrue(error.errorDescription?.contains("浏览器") == true)
        XCTAssertTrue(error.errorDescription?.contains("重试") == true)
    }

    func testAgentAnalysisRejectsEmptyModelResponse() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-analysis-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let node = registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(
            projectID: workspace.projects.first?.id,
            nodes: [node], edges: []
        )
        let client = AnalysisBoundaryStubClient(result: .empty)
        let execution = WorkflowExecutionViewModel(
            workflowStore: workflowStore,
            workspaceStore: workspace,
            agentStore: agentStore,
            registry: registry
        )
        execution.run(workflow: workflow, runtime: nil, client: client)
        while execution.isRunning {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(client.callCount, 1)
        let state = execution.run?.state(for: node.id)
        XCTAssertEqual(state?.status, .failed)
        XCTAssertFalse(state?.detail.isEmpty ?? true)
    }

    func testAgentAnalysisSuccessReportIsReadableByDownstreamNode() async throws {
        let fixture = try makeFixture()
        let analysis = fixture.registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let sink = WorkflowNode(
            kind: "test_downstream_report", title: "下游捕获", x: 320, y: 0,
            inputs: [.input("report", "报告", .markdown)],
            outputs: [.output("ok", "确认", .text)]
        )
        let captured = CapturingReportExecutor()
        fixture.registry.register(WorkflowNodeDefinition(
            kind: "test_downstream_report", title: "下游捕获", category: "测试", symbol: "arrow.down",
            inputs: sink.inputs, outputs: sink.outputs
        ), executor: captured)
        let edge = WorkflowEdge(
            sourceNodeID: analysis.id, sourcePortID: "report",
            targetNodeID: sink.id, targetPortID: "report"
        )
        let workflow = ResearchWorkflow(
            projectID: fixture.workspace.projects.first?.id,
            nodes: [analysis, sink], edges: [edge]
        )
        let client = AnalysisBoundaryStubClient(result: .success("可引用的分析结论"))

        fixture.execution.run(workflow: workflow, runtime: nil, client: client)
        await fixture.execution.waitUntilFinished()

        XCTAssertEqual(fixture.execution.run?.status, .succeeded)
        XCTAssertEqual(fixture.execution.run?.state(for: analysis.id)?.outputs["report"]?.payload.textContent, "可引用的分析结论")
        XCTAssertEqual(captured.receivedReport, "可引用的分析结论")
        XCTAssertEqual(fixture.execution.run?.state(for: sink.id)?.status, .succeeded)
    }

    func testAgentAnalysisRejectsMissingInputBeforeCallingModel() async throws {
        let fixture = try makeFixture()
        var node = fixture.registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        node.parameters["instruction"] = .string("   ")
        let workflow = ResearchWorkflow(projectID: fixture.workspace.projects.first?.id, nodes: [node])
        let client = AnalysisBoundaryStubClient(result: .success("不应生成"))

        fixture.execution.run(workflow: workflow, runtime: nil, client: client)
        await fixture.execution.waitUntilFinished()

        XCTAssertEqual(client.callCount, 0)
        let state = fixture.execution.run?.state(for: node.id)
        XCTAssertEqual(state?.status, .failed)
        XCTAssertTrue(state?.error?.contains("任务说明或上游资料") == true)
    }

    func testAgentAnalysisTimeoutFailsWithoutWaitingForModel() async throws {
        let fixture = try makeFixture()
        var node = fixture.registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        node.parameters[WorkflowNodePolicy.timeoutSeconds] = .int(1)
        let workflow = ResearchWorkflow(projectID: fixture.workspace.projects.first?.id, nodes: [node])
        let client = AnalysisBoundaryStubClient(result: .delayedSuccess)
        let started = Date()

        fixture.execution.run(workflow: workflow, runtime: nil, client: client)
        await fixture.execution.waitUntilFinished()

        XCTAssertLessThan(Date().timeIntervalSince(started), 4.0)
        let state = fixture.execution.run?.state(for: node.id)
        XCTAssertEqual(state?.status, .failed)
        XCTAssertNil(state?.outputs["report"])
        XCTAssertTrue(state?.error?.contains("超时") == true || state?.detail.contains("超时") == true)
    }

    func testAgentAnalysisModelFailureIsExplicitAndDoesNotProduceReport() async throws {
        let fixture = try makeFixture()
        let node = fixture.registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let workflow = ResearchWorkflow(projectID: fixture.workspace.projects.first?.id, nodes: [node])
        let client = AnalysisBoundaryStubClient(result: .failure)

        fixture.execution.run(workflow: workflow, runtime: nil, client: client)
        await fixture.execution.waitUntilFinished()

        XCTAssertEqual(client.callCount, 1)
        let state = fixture.execution.run?.state(for: node.id)
        XCTAssertEqual(state?.status, .failed)
        XCTAssertNil(state?.outputs["report"])
        XCTAssertTrue(state?.error?.contains("测试模型失败") == true || state?.detail.contains("测试模型失败") == true)
    }

    private func makeFixture() throws -> (
        workspace: WorkspaceStore,
        registry: WorkflowNodeRegistry,
        execution: WorkflowExecutionViewModel
    ) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-analysis-boundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectories.append(directory)
        // The stores own the temporary directory for the duration of the test.
        let workspace = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let workflowStore = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let execution = WorkflowExecutionViewModel(
            workflowStore: workflowStore,
            workspaceStore: workspace,
            agentStore: agentStore,
            registry: registry
        )
        return (workspace, registry, execution)
    }
}

@MainActor
private final class CapturingReportExecutor: WorkflowNodeExecutor {
    private(set) var receivedReport: String?

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        if let report = ResearchNodeInputs.value(for: "report", node: node, context: context),
           case .markdown(let text) = report.payload {
            receivedReport = text
        }
        return ["ok": WorkflowValue(payload: .text("received"))]
    }
}

private extension WorkflowExecutionViewModel {
    func waitUntilFinished() async {
        while isRunning {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}

@MainActor
private final class AnalysisBoundaryStubClient: AgentModelClient {
    enum Result { case success(String), empty, failure, delayedSuccess }
    private(set) var callCount = 0
    private let result: Result

    init(result: Result) { self.result = result }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        callCount += 1
        switch result {
        case .success(let text):
            return ModelTurn(text: text, toolCalls: [])
        case .empty:
            return ModelTurn(text: "   \n", toolCalls: [])
        case .failure:
            throw AgentModelError.invalidResponse("测试模型失败")
        case .delayedSuccess:
            try await Task.sleep(nanoseconds: 30_000_000_000)
            return ModelTurn(text: "迟到的报告", toolCalls: [])
        }
    }
}
