import XCTest
@testable import ResearchOS

@MainActor
final class AgentResearchExecutionTests: XCTestCase {
    func testDatasetAnalysisRejectionDoesNotRunScriptOrCreateArtifacts() async throws {
        let (root, store, agentStore, conversation, dataset) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "请求分析", toolCalls: [
                ModelWireToolCall(id: "analysis-1", name: "analyze_dataset", argumentsJSON: #"{"dataset_id":"\#(dataset.id.uuidString)"}"#)
            ]),
            ModelTurn(text: "用户拒绝，未分析。", toolCalls: []),
        ])
        runtime.send(
            prompt: "分析数据", conversation: conversation,
            context: AgentContext(projectID: dataset.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )
        try await waitForCondition { runtime.pendingApproval != nil }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.kind, .datasetAnalysis)
        XCTAssertNil(approval.note)
        let executionID = try XCTUnwrap(approval.action?.executionID)
        runtime.resolveApproval(approved: false)
        try await waitForCondition { !runtime.isRunning }

        let executions = ResearchExecutionStore(root: root, paths: store.paths)
        XCTAssertEqual(executions.record(id: executionID)?.status, .denied)
        XCTAssertTrue(executions.record(id: executionID)?.artifacts.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.paths.artifacts.appendingPathComponent("Executions").path
        ))
        XCTAssertTrue(agentStore.snapshot.audit.contains { $0.action == "research_execution_rejected" })
    }

    func testChemistryApprovalRunsOnceAndReturnsRealDescriptors() async throws {
        let runtimeAvailable = await ResearchExecutionService().detectRuntime().rdkitAvailable
        try XCTSkipUnless(runtimeAvailable, "当前环境没有 RDKit")
        let (root, store, agentStore, conversation, _) = try makeFixture(includeDataset: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "计算", toolCalls: [
                ModelWireToolCall(id: "chem-1", name: "chemistry_descriptors", argumentsJSON: #"{"smiles":"CCO"}"#)
            ]),
            ModelTurn(text: "已获得结果", toolCalls: []),
        ])
        runtime.send(
            prompt: "计算乙醇", conversation: conversation,
            context: AgentContext(projectID: conversation.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )
        try await waitForCondition { runtime.pendingApproval != nil }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.kind, .chemistry)
        runtime.resolveApproval(approved: true)
        try await waitForCondition { !runtime.isRunning }

        let toolMessage = agentStore.snapshot.conversations
            .first(where: { $0.id == conversation.id })?
            .messages.last(where: { $0.role == .tool })
        XCTAssertTrue(toolMessage?.content.contains("C2H6O") == true, toolMessage?.content ?? "")
        let executions = ResearchExecutionStore(root: root, paths: store.paths)
        let record = try XCTUnwrap(executions.records.first)
        XCTAssertEqual(record.status, .succeeded)
        XCTAssertEqual(record.artifacts.count, 1)
    }

    func testLiteratureSearchRequiresApprovalBeforeNetworkAndDoesNotCreatePaper() async throws {
        let (root, store, agentStore, conversation, _) = try makeFixture(includeDataset: false)
        defer { try? FileManager.default.removeItem(at: root) }
        AgentLiteratureMockProtocol.reset()
        AgentLiteratureMockProtocol.handler = { request in
            let data = try JSONSerialization.data(withJSONObject: [
                "message": ["items": [["DOI": "10.1/test", "title": ["Verified Paper"]]]]
            ])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, data)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AgentLiteratureMockProtocol.self]
        let literature = LiteratureSearchClient(session: URLSession(configuration: configuration))
        let runtime = AgentRuntime(store: store, agentStore: agentStore, literatureClient: literature)
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "检索", toolCalls: [
                ModelWireToolCall(id: "search-1", name: "search_literature", argumentsJSON: #"{"query":"perovskite"}"#)
            ]),
            ModelTurn(text: "已完成", toolCalls: []),
        ])
        runtime.send(
            prompt: "检索", conversation: conversation,
            context: AgentContext(projectID: conversation.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitForCondition { runtime.pendingApproval?.kind == .literatureSearch }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.action?.destination, "api.crossref.org")
        XCTAssertTrue(approval.requiresDangerousConfirmation)
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "search-1", approvalID: approval.id,
            approved: true, dangerousConfirmed: false
        ))
        XCTAssertNotNil(runtime.pendingApproval)
        XCTAssertTrue(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "search-1", approvalID: approval.id,
            approved: true, dangerousConfirmed: true
        ))
        try await waitForCondition { !runtime.isRunning }
        XCTAssertTrue(agentStore.snapshot.conversations.first?.messages.contains { $0.role == .tool && $0.content.contains("Verified Paper") } == true)
        XCTAssertTrue(store.papers.isEmpty)
        let records = ResearchExecutionStore(root: root, paths: store.paths).records
        XCTAssertEqual(records.first?.status, .succeeded)
        XCTAssertEqual(records.first?.artifacts.count, 2)
        AgentLiteratureMockProtocol.reset()
    }

    func testStoppingConversationCancelsPendingExecutionWithoutArtifacts() async throws {
        let (root, store, agentStore, conversation, dataset) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "请求分析", toolCalls: [
                ModelWireToolCall(id: "analysis-cancel", name: "analyze_dataset", argumentsJSON: #"{"dataset_id":"\#(dataset.id.uuidString)"}"#)
            ]),
        ])
        runtime.send(
            prompt: "分析数据", conversation: conversation,
            context: AgentContext(projectID: dataset.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitForCondition { runtime.pendingApproval?.action?.executionID != nil }
        let executionID = try XCTUnwrap(runtime.pendingApproval?.action?.executionID)
        runtime.cancel(conversationID: conversation.id)
        try await waitForCondition { !runtime.isRunning }

        let records = ResearchExecutionStore(root: root, paths: store.paths)
        XCTAssertEqual(records.record(id: executionID)?.status, .cancelled)
        XCTAssertTrue(records.record(id: executionID)?.artifacts.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: store.paths.artifacts.appendingPathComponent("Executions").path
        ))
    }

    private func waitForCondition(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Condition timed out")
    }

    private func makeFixture(includeDataset: Bool = true) throws -> (URL, WorkspaceStore, AgentStore, AgentConversation, ResearchDataset) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrewAgentExecution-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = WorkspaceStore(storageDirectory: root)
        let agentStore = AgentStore(storageDirectory: root)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        var dataset = ResearchDataset(
            name: "Empty", fileName: "missing.csv", headers: [], rowCount: 0,
            preview: [], projectID: projectID
        )
        if includeDataset {
            let url = store.paths.datasets.appendingPathComponent("agent-data.csv")
            try "x\n1\n2\n".write(to: url, atomically: true, encoding: .utf8)
            dataset = ResearchDataset(
                name: "Agent Data", fileName: url.lastPathComponent, headers: ["x"],
                rowCount: 2, preview: [], projectID: projectID
            )
            store.datasets.append(dataset)
        }
        return (root, store, agentStore, conversation, dataset)
    }
}

@MainActor
private final class AgentLiteratureMockProtocol: URLProtocol {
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

private final class ExecutionScriptedModelClient: AgentModelClient {
    var turns: [ModelTurn]
    private(set) var requestCount = 0

    init(turns: [ModelTurn]) { self.turns = turns }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        requestCount += 1
        let turn = turns.removeFirst()
        onText(turn.text)
        return turn
    }
}
