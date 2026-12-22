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
        defer { AgentLiteratureMockProtocol.reset() }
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
    }

    func testLiteratureSubagentRejectionDoesNotSendNetworkOrCreateArtifacts() async throws {
        let (root, store, agentStore, conversation, _) = try makeFixture(includeDataset: false)
        defer { try? FileManager.default.removeItem(at: root) }
        AgentLiteratureMockProtocol.reset()
        defer { AgentLiteratureMockProtocol.reset() }
        AgentLiteratureMockProtocol.handler = { request in
            AgentLiteratureMockProtocol.recordRequest()
            let data = try JSONSerialization.data(withJSONObject: [
                "message": ["items": [["DOI": "10.1/should-not-happen", "title": ["不应检索"]]]]
            ])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, data)
        }
        defer { AgentLiteratureMockProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AgentLiteratureMockProtocol.self]
        let literature = LiteratureSearchClient(session: URLSession(configuration: configuration))
        let runtime = AgentRuntime(store: store, agentStore: agentStore, literatureClient: literature)
        // Delegation must not inherit the parent's automatic research approval.
        runtime.approvalMode = "automatic"
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "委派检索", toolCalls: [
                spawnCall(role: "literature_researcher", objective: "检索已验证文献")
            ]),
            ModelTurn(text: "子代理请求检索", toolCalls: [
                ModelWireToolCall(id: "child-search-reject", name: "search_literature", argumentsJSON: #"{"query":"perovskite"}"#)
            ]),
            ModelTurn(text: "父代理收到拒绝", toolCalls: [])
        ])

        runtime.send(
            prompt: "请委派子代理检索文献", conversation: conversation,
            context: AgentContext(projectID: conversation.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitForCondition { runtime.pendingApproval?.toolCallID == "child-search-reject" }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.kind, .literatureSearch)
        XCTAssertTrue(approval.title.contains("文献检索员"))
        runtime.resolveApproval(approved: false)
        try await waitForCondition { !runtime.isRunning }

        XCTAssertEqual(AgentLiteratureMockProtocol.requestCount, 0)
        let records = ResearchExecutionStore(root: root, paths: store.paths).records
        XCTAssertEqual(records.first?.status, .denied)
        XCTAssertTrue(records.first?.artifacts.isEmpty == true)
        let spawnResult = try XCTUnwrap(agentStore.snapshot.conversations.first?
            .messages.flatMap(\.toolCalls).first { $0.id == "spawn-research-1" }?.result)
        XCTAssertTrue(spawnResult.contains("未批准") || spawnResult.contains("拒绝"), spawnResult)
        XCTAssertEqual(client.requestCount, 3)
    }

    func testLiteratureSubagentApprovalRunsFullExecutionAndReturnsArtifactReferences() async throws {
        let (root, store, agentStore, conversation, _) = try makeFixture(includeDataset: false)
        defer { try? FileManager.default.removeItem(at: root) }
        AgentLiteratureMockProtocol.reset()
        defer { AgentLiteratureMockProtocol.reset() }
        AgentLiteratureMockProtocol.handler = { request in
            AgentLiteratureMockProtocol.recordRequest()
            let data = try JSONSerialization.data(withJSONObject: [
                "message": ["items": [["DOI": "10.1/verified", "title": ["Verified Child Paper"]]]]
            ])
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, data)
        }
        defer { AgentLiteratureMockProtocol.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AgentLiteratureMockProtocol.self]
        let literature = LiteratureSearchClient(session: URLSession(configuration: configuration))
        let runtime = AgentRuntime(store: store, agentStore: agentStore, literatureClient: literature)
        runtime.approvalMode = "automatic"
        let finalJSON = #"{"status":"ok","summary_md":"找到一条可核验题录","findings":[{"claim":"Verified Child Paper","source":"10.1/verified"}],"artifacts":[]}"#
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "委派检索", toolCalls: [
                spawnCall(role: "literature_researcher", objective: "检索并返回真实题录")
            ]),
            ModelTurn(text: "子代理请求检索", toolCalls: [
                ModelWireToolCall(id: "child-search-approve", name: "search_literature", argumentsJSON: #"{"query":"perovskite","max_results":3}"#)
            ]),
            ModelTurn(text: finalJSON, toolCalls: []),
            ModelTurn(text: "父代理已核验摘要", toolCalls: [])
        ])

        runtime.send(
            prompt: "请委派文献子代理并行检索", conversation: conversation,
            context: AgentContext(projectID: conversation.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitForCondition { runtime.pendingApproval?.toolCallID == "child-search-approve" }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertTrue(approval.requiresDangerousConfirmation)
        XCTAssertTrue(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "child-search-approve",
            approvalID: approval.id, approved: true, dangerousConfirmed: true
        ))
        try await waitForCondition { !runtime.isRunning }

        XCTAssertNil(runtime.errorMessage)
        XCTAssertEqual(AgentLiteratureMockProtocol.requestCount, 1)
        let records = ResearchExecutionStore(root: root, paths: store.paths).records
        XCTAssertEqual(records.first?.status, .succeeded)
        XCTAssertEqual(records.first?.artifacts.count, 2)
        let spawnResult = try XCTUnwrap(agentStore.snapshot.conversations.first?
            .messages.flatMap(\.toolCalls).first { $0.id == "spawn-research-1" }?.result)
        XCTAssertTrue(spawnResult.contains("Verified Child Paper") || spawnResult.contains("找到一条可核验题录"), spawnResult)
        for path in records.first?.artifacts ?? [] {
            XCTAssertTrue(spawnResult.contains(path), "父上下文缺少真实产物引用 \(path)\n\(spawnResult)")
        }
        XCTAssertEqual(client.requestCount, 4)
    }

    func testDataAnalystSubagentRejectionCancelsPreparedExecution() async throws {
        let (root, store, agentStore, conversation, dataset) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "委派分析", toolCalls: [
                spawnCall(role: "data_analyst", objective: "分析授权数据集")
            ]),
            ModelTurn(text: "子代理请求分析", toolCalls: [
                ModelWireToolCall(id: "child-analysis-reject", name: "analyze_dataset", argumentsJSON: #"{"dataset_id":"\#(dataset.id.uuidString)"}"#)
            ]),
            ModelTurn(text: "父代理收到拒绝", toolCalls: [])
        ])

        runtime.send(
            prompt: "请委派数据分析子代理", conversation: conversation,
            context: AgentContext(projectID: conversation.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitForCondition { runtime.pendingApproval?.toolCallID == "child-analysis-reject" }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.kind, .datasetAnalysis)
        XCTAssertNotNil(approval.action?.executionID)
        let executionID = try XCTUnwrap(approval.action?.executionID)
        runtime.resolveApproval(approved: false)
        try await waitForCondition { !runtime.isRunning }

        let record = ResearchExecutionStore(root: root, paths: store.paths).record(id: executionID)
        XCTAssertEqual(record?.status, .denied)
        XCTAssertTrue(record?.artifacts.isEmpty == true)
    }

    func testSubagentTimeoutReleasesPendingApprovalAndFinishesRun() async throws {
        let (root, store, agentStore, conversation, _) = try makeFixture(includeDataset: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var permissions = store.settings.agentPermissions
        AgentPermissionEngine.updateRule(
            capability: .readFile, scope: .workspace, path: "", decision: .ask,
            settings: &permissions
        )
        store.settings.agentPermissions = permissions
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        var timeoutAction: (() -> Void)?
        runtime.subagentTimeoutScheduler = { _, action in
            timeoutAction = action
            return Task { @MainActor in }
        }
        let client = ExecutionScriptedModelClient(turns: [
            ModelTurn(text: "委派", toolCalls: [
                spawnCall(role: "file_explorer", objective: "读取授权目录")
            ]),
            ModelTurn(text: "子代理请求读取", toolCalls: [
                ModelWireToolCall(id: "child-read-timeout", name: "read_file", argumentsJSON: #"{"path":"notes.md"}"#)
            ]),
            ModelTurn(text: "不应继续", toolCalls: [])
        ])
        runtime.send(
            prompt: "请委派文件子代理", conversation: conversation,
            context: AgentContext(projectID: conversation.projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitForCondition { runtime.pendingApproval?.toolCallID == "child-read-timeout" }
        let fireTimeout = try XCTUnwrap(timeoutAction)
        fireTimeout()
        try await waitForCondition { !runtime.isRunning }

        XCTAssertNil(runtime.pendingApproval)
        let spawnResult = try XCTUnwrap(agentStore.snapshot.conversations.first?
            .messages.flatMap(\.toolCalls).first { $0.id == "spawn-research-1" }?.result)
        XCTAssertTrue(spawnResult.contains("timedOut") || spawnResult.contains("时限"), spawnResult)
        XCTAssertEqual(client.requestCount, 3, "超时摘要返回后应允许父代理收尾，且不得继续子代理模型循环")
    }

    private func spawnCall(role: String, objective: String) -> ModelWireToolCall {
        let arguments: [String: Any] = [
            "role": role,
            "objective": objective,
            "context_digest": "仅使用父会话摘要",
            "estimated_output_tokens": 3_500
        ]
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return ModelWireToolCall(
            id: "spawn-research-1", name: "spawn_subagent",
            argumentsJSON: String(data: data, encoding: .utf8)!
        )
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
    private static var _requestCount = 0
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }
    static var requestCount: Int {
        lock.lock(); defer { lock.unlock() }; return _requestCount
    }
    static func reset() { lock.lock(); _handler = nil; _requestCount = 0; lock.unlock() }
    static func recordRequest() { lock.lock(); _requestCount += 1; lock.unlock() }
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
