import XCTest
@testable import ResearchOS

/// TR-9.1：科研上层（registry/记忆/画布/子代理）在新循环宿主下接线；
/// 写类路径经三态审批（approved 落盘、denied 零写入）。
/// 既有模块专项测试（Memory/Canvas/Subagent/Analysis/PlanBridge）同批回归。
@MainActor
final class CodexResearchBridgeTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    // MARK: 夹具

    private final class ApprovalLog {
        var requests: [CodexToolApprovalRequest] = []
    }

    private struct Env {
        var root: URL
        var store: WorkspaceStore
        var bridge: CodexResearchBridge
        var log: ApprovalLog
    }

    private func makeEnv(
        decisions: [CodexApprovalDecision] = [.approved],
        canvasTools: AgentCanvasTools? = nil
    ) throws -> Env {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-research-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let store = WorkspaceStore(storageDirectory: root)
        store.writeGate = WorkspaceWriteGate()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test-key",
            session: URLSession(configuration: configuration),
            maxRetryCount: 0,
            delay: { _ in }
        )

        let log = ApprovalLog()
        var index = 0
        let decisions = decisions
        let bridge = CodexResearchBridge(
            store: store,
            modelClient: client,
            modelName: "m",
            canvasTools: canvasTools
        ) { request in
            log.requests.append(request)
            let decision = index < decisions.count ? decisions[index] : (decisions.last ?? .approved)
            index += 1
            return decision
        }
        return Env(root: root, store: store, bridge: bridge, log: log)
    }

    private func call(_ name: String, _ arguments: [String: Any]) -> CodexToolCall {
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return CodexToolCall(
            itemID: "fc_r",
            callID: "call_r",
            name: name,
            namespace: nil,
            arguments: String(data: data, encoding: .utf8)!
        )
    }

    // MARK: 只读路由与未知工具

    func testReadOnlyResearchToolRoutesThroughHostAndUnknownFallsThrough() async throws {
        let env = try makeEnv()
        let host = CodexToolHost(
            rootURL: env.root,
            writeGate: env.store.writeGate,
            research: env.bridge
        ) { _ in .approved }

        let output = try await host.execute(call: call("read_project_notes", [:]))
        XCTAssertTrue(output.contains("没有可读取的项目") || output.contains("项目"), output)

        let unknown = try await host.execute(call: call("definitely_unknown_tool", [:]))
        XCTAssertTrue(unknown.contains("Unknown tool"), unknown)
        XCTAssertTrue(env.log.requests.isEmpty, "只读与未知工具不触发审批")
    }

    // MARK: update_plan

    func testUpdatePlanNotifiesAndReports() async throws {
        let env = try makeEnv()
        var received: AgentPlan?
        env.bridge.onPlanUpdated = { received = $0 }

        let output = try await env.bridge.execute(call: call("update_plan", [
            "goal": "完成移植",
            "steps": [["id": "s1", "title": "第一步"]],
        ])) ?? ""

        XCTAssertTrue(output.contains("计划已更新为 1 步"), output)
        XCTAssertEqual(received?.steps.count, 1)
        XCTAssertEqual(env.bridge.state.plan?.steps.count, 1)
    }

    // MARK: 笔记提案审批

    func testNoteProposalApprovalSavesOrDenies() async throws {
        let env = try makeEnv(decisions: [.approved, .denied])
        let project = ResearchProject(name: "测试项目", field: "AI", summary: "s")
        env.store.projects.append(project)

        let approved = try await env.bridge.execute(call: call("propose_research_note", [
            "title": "笔记T",
            "content": "笔记正文C",
            "projectID": project.id.uuidString,
        ])) ?? ""
        XCTAssertTrue(approved.contains("已将《笔记T》追加"), approved)
        XCTAssertTrue(env.store.projects[0].notes.contains("笔记正文C"))

        let denied = try await env.bridge.execute(call: call("propose_research_note", [
            "title": "笔记T2",
            "content": "不应保存",
            "projectID": project.id.uuidString,
        ])) ?? ""
        XCTAssertTrue(denied.contains("用户拒绝了这次写入"), denied)
        XCTAssertFalse(env.store.projects[0].notes.contains("不应保存"))
        XCTAssertEqual(env.log.requests.count, 2)
    }

    // MARK: 记忆提案审批

    func testMemoryProposalApprovedPersistsToFile() async throws {
        let env = try makeEnv(decisions: [.approved])
        let output = try await env.bridge.execute(call: call("propose_memory", [
            "type": "reference",
            "summary": "记忆摘要S",
            "detail": "记忆细节D",
            "target": "project",
        ])) ?? ""

        XCTAssertTrue(output.contains("记忆已按提案写入"), output)
        let memoryFile = env.store.supportDirectory.appendingPathComponent("PROJECT_MEMORY.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: memoryFile.path), "approve 后必须落盘")
        let text = try String(contentsOf: memoryFile, encoding: .utf8)
        XCTAssertTrue(text.contains("记忆摘要S"), text)
        XCTAssertEqual(env.log.requests.count, 1)
    }

    func testMemoryProposalDeniedDoesNotPersist() async throws {
        let env = try makeEnv(decisions: [.denied])
        let output = try await env.bridge.execute(call: call("propose_memory", [
            "type": "reference",
            "summary": "拒绝的摘要",
            "detail": "d",
            "target": "project",
        ])) ?? ""

        XCTAssertTrue(output.contains("用户拒绝了记忆写入"), output)
        let memoryFile = env.store.supportDirectory.appendingPathComponent("PROJECT_MEMORY.md")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: memoryFile.path),
            "拒绝后不得写入正式记忆"
        )
    }

    // MARK: 工作区写提案审批

    func testWriteFileProposalApprovalCommitsOrDenies() async throws {
        let env = try makeEnv(decisions: [.approved, .denied])
        let target = env.store.supportDirectory.appendingPathComponent("bridge-out.txt")

        let approved = try await env.bridge.execute(call: call("write_file", [
            "path": "bridge-out.txt",
            "content": "X",
        ])) ?? ""
        XCTAssertTrue(approved.contains("bridge-out.txt") || approved.contains("完成"), approved)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "X")

        let denied = try await env.bridge.execute(call: call("write_file", [
            "path": "bridge-out2.txt",
            "content": "Y",
        ])) ?? ""
        XCTAssertTrue(denied.contains("用户拒绝了该操作"), denied)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: env.store.supportDirectory.appendingPathComponent("bridge-out2.txt").path
        ))
    }

    // MARK: 画布读与写审批

    private func makeCanvasFixture() throws -> (WorkflowStore, ResearchWorkflow, AgentCanvasTools, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-canvas-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let store = WorkflowStore(storageDirectory: root)
        store.writeGate = WorkspaceWriteGate()
        let registry = WorkflowNodeRegistry()
        let source = try XCTUnwrap(registry.definition(for: "text_input")).makeNode(x: 40, y: 80)
        let agent = try XCTUnwrap(registry.definition(for: "agent_analysis")).makeNode(x: 340, y: 80)
        var workflow = try XCTUnwrap(store.createWorkflow(name: "桥接画布", projectID: UUID()))
        workflow.nodes = [source, agent]
        store.upsert(workflow)
        let tools = AgentCanvasTools(store: store, workflowID: workflow.id, registry: registry)
        return (store, workflow, tools, root)
    }

    func testCanvasReadAndProposeApprovalCommitOrDeny() async throws {
        let (workflowStore, workflow, canvasTools, _) = try makeCanvasFixture()
        let env = try makeEnv(decisions: [.approved], canvasTools: canvasTools)

        let describe = try await env.bridge.execute(call: call("canvas_describe", [:])) ?? ""
        XCTAssertTrue(describe.contains("桥接画布"), describe)

        let nodes = workflow.nodes
        let edge: [String: Any] = [
            "sourceNodeID": nodes[0].id.uuidString,
            "sourcePortID": "text",
            "targetNodeID": nodes[1].id.uuidString,
            "targetPortID": "documents",
        ]
        let approved = try await env.bridge.execute(call: call("canvas_propose", [
            "edges": [edge],
        ])) ?? ""
        XCTAssertTrue(approved.contains("成功") || approved.contains("已") , approved)
        XCTAssertEqual(workflowStore.snapshot.workflows.first?.edges.count, 1, "批准后边应落盘")
    }

    func testCanvasProposeDeniedLeavesCanvasUnchanged() async throws {
        let (workflowStore, workflow, canvasTools, _) = try makeCanvasFixture()
        let env = try makeEnv(decisions: [.denied], canvasTools: canvasTools)

        let nodes = workflow.nodes
        let edge: [String: Any] = [
            "sourceNodeID": nodes[0].id.uuidString,
            "sourcePortID": "text",
            "targetNodeID": nodes[1].id.uuidString,
            "targetPortID": "documents",
        ]
        let denied = try await env.bridge.execute(call: call("canvas_propose", [
            "edges": [edge],
        ])) ?? ""
        XCTAssertTrue(denied.contains("用户拒绝了画布变更"), denied)
        XCTAssertEqual(workflowStore.snapshot.workflows.first?.edges.count, 0, "拒绝后画布不变")
        XCTAssertTrue(env.log.requests.contains { $0.toolName == "canvas_propose" })
    }

    // MARK: 子代理成本闸门

    func testSpawnSubagentCostGateBlocksWithoutDelegation() async throws {
        let env = try makeEnv()
        env.bridge.lastUserText = "请直接回答这个问题"

        let output = try await env.bridge.execute(call: call("spawn_subagent", [
            "role": "file_explorer",
            "objective": "探索文件",
        ])) ?? ""

        XCTAssertTrue(output.contains("未启动子代理"), output)
        XCTAssertTrue(env.log.requests.isEmpty)
    }

    func testSpawnSubagentRunsWhenExplicitlyRequested() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_1", "role": "assistant",
                    "content": [["type": "output_text", "text": "子代理完成探索，找到 2 个相关文件。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": [
                    "input_tokens": 10, "output_tokens": 5, "total_tokens": 15,
                ]]],
            ])),
        ]

        let env = try makeEnv()
        env.bridge.lastUserText = "请委派子代理并行检索"

        let output = try await env.bridge.execute(call: call("spawn_subagent", [
            "role": "file_explorer",
            "objective": "探索文件",
        ])) ?? ""

        XCTAssertTrue(output.contains("子代理完成探索"), output)
        XCTAssertTrue(output.contains("子代理完成："), output)
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 1, "适配器应发起一次模型请求")
    }

    func testSubagentResearchOperationUsesHostHandlerWithInitiator() async throws {
        ResponsesStubURLProtocol.reset()
        let toolRound: [[String: Any]] = [
            ["type": "response.created", "response": ["id": "resp_subop_1"]],
            ["type": "response.output_item.done", "item": [
                "type": "function_call", "status": "completed", "id": "fc_subop",
                "name": "search_literature", "arguments": #"{"query":"q"}"#, "call_id": "call_subop",
            ]],
            ["type": "response.completed", "response": ["id": "resp_subop_1", "usage": [
                "input_tokens": 10, "output_tokens": 5, "total_tokens": 15,
            ]]],
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse(toolRound)),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_subop_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_subop", "role": "assistant",
                    "content": [["type": "output_text", "text": "检索完成"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_subop_2", "usage": [
                    "input_tokens": 12, "output_tokens": 4, "total_tokens": 16,
                ]]],
            ])),
        ]
        let env = try makeEnv()
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test",
            session: URLSession(configuration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [ResponsesStubURLProtocol.self]
                return config
            }()),
            maxRetryCount: 0,
            delay: { _ in }
        )
        actor InitiatorLog { var values: [String] = []; func add(_ v: String) { values.append(v) } }
        let log = InitiatorLog()
        let bridge = CodexResearchBridge(
            store: env.store,
            modelClient: client,
            modelName: "m",
            researchOperation: { call, initiator in
                if let initiator { await log.add(initiator) }
                return "专用研究执行结果"
            }
        ) { _ in .approved }
        bridge.lastUserText = "请委派文献检索子代理"

        let output = try await bridge.execute(call: call("spawn_subagent", [
            "role": "literature_researcher",
            "objective": "检索文献",
        ])) ?? ""

        XCTAssertTrue(output.contains("检索完成"), output)
        let initiators = await log.values
        XCTAssertEqual(initiators, ["文献检索员"],
                       "子代理 search_literature 必须走 researchOperation 并带 initiator，而非 registry unknown tool")
    }

    func testSubagentReadAskUsesExplicitApprovalWithInitiator() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_subask_1"]],
                ["type": "response.output_item.done", "item": [
                    "type": "function_call", "status": "completed", "id": "fc_subask",
                    "name": "read_file", "arguments": #"{"path":"a.txt"}"#, "call_id": "call_subask",
                ]],
                ["type": "response.completed", "response": ["id": "resp_subask_1", "usage": [
                    "input_tokens": 10, "output_tokens": 5, "total_tokens": 15,
                ]]],
            ])),
        ]
        let env = try makeEnv()
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .ask),
        ]
        let log = ApprovalLog()
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test",
            session: URLSession(configuration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [ResponsesStubURLProtocol.self]
                return config
            }()),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let bridge = CodexResearchBridge(
            store: env.store,
            modelClient: client,
            modelName: "m",
            permissionSettings: { settings }
        ) { request in
            log.requests.append(request)
            return .denied
        }
        bridge.lastUserText = "请委派文件探索子代理"
        _ = try await bridge.execute(call: call("spawn_subagent", [
            "role": "file_explorer", "objective": "读取 a.txt",
        ])) ?? ""
        XCTAssertEqual(log.requests.count, 1, "子代理 readFile=ask 不得静默执行")
        XCTAssertTrue(log.requests.first?.title.contains("文件探索员") == true,
                      "审批卡必须标明子代理发起者：\(String(describing: log.requests.first?.title))")
    }

    func testSubagentAdapterPreservesFunctionCallAndOutputHistory() async throws {
        ResponsesStubURLProtocol.reset()
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: """
            data: {"type":"response.completed","response":{"id":"resp_sub","usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}}

            """),
        ]
        let adapter = CodexAgentModelClientAdapter(
            client: CodexResponsesClient(
                baseURL: URL(string: "http://127.0.0.1:9/v1")!,
                apiKey: "sk-test",
                session: URLSession(configuration: {
                    let config = URLSessionConfiguration.ephemeral
                    config.protocolClasses = [ResponsesStubURLProtocol.self]
                    return config
                }()),
                maxRetryCount: 0,
                delay: { _ in }
            ),
            model: "m"
        )
        let messages = [
            ModelWireMessage(role: "user", content: "读取 a.txt"),
            ModelWireMessage(
                role: "assistant", content: "",
                toolCalls: [ModelWireToolCall(id: "call_sub_1", name: "read_file", argumentsJSON: #"{"path":"a.txt"}"#)]
            ),
            ModelWireMessage(role: "tool", content: "alpha marker", toolCallID: "call_sub_1", name: "read_file"),
        ]
        _ = try await adapter.streamTurn(systemPrompt: "sys", messages: messages, tools: [], onText: { _ in })
        let request = try JSONDecoder().decode(
            CodexResponsesRequest.self,
            from: XCTUnwrap(ResponsesStubURLProtocol.requestBodies.first)
        )
        XCTAssertEqual(request.input.map(\.type), [
            "message", "message", "function_call", "function_call_output",
        ])
        guard case .functionCallOutput(let output) = request.input[3] else {
            return XCTFail("tool 消息必须保留为 function_call_output")
        }
        XCTAssertEqual(output.callID, "call_sub_1")
        XCTAssertEqual(output.output.first?.text, "alpha marker")
    }

    // MARK: 权限矩阵（Review P0-2）

    func testResearchToolsHonorPermissionMatrixDeny() async throws {
        let denied = {
            var settings = AgentPermissionSettings()
            settings.rules = [
                AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .deny),
                AgentPermissionRule(capability: .writeFile, scope: .workspace, decision: .deny),
                AgentPermissionRule(capability: .networkOutbound, scope: .global, decision: .deny),
            ]
            return settings
        }()
        let env = try makeEnv()
        // makeEnv 不接受 settings；用独立 host+bridge 组合验证（重建 bridge）。
        let root = env.root
        let store = env.store
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test",
            session: URLSession(configuration: .ephemeral),
            maxRetryCount: 0,
            delay: { _ in }
        )
        var approvalCalls = 0
        let bridge = CodexResearchBridge(
            store: store,
            modelClient: client,
            modelName: "m",
            permissionSettings: { denied },
            researchOperation: { _, _ in
                XCTFail("矩阵 deny 后不得进入研究执行")
                return "should-not-run"
            }
        ) { _ in
            approvalCalls += 1
            return .approved
        }
        _ = root

        let readOutput = try await bridge.execute(call: call("read_project_notes", [:])) ?? ""
        XCTAssertTrue(readOutput.contains("权限矩阵禁止"), readOutput)

        let noteOutput = try await bridge.execute(call: call("propose_research_note", [
            "title": "T", "content": "C",
        ])) ?? ""
        XCTAssertTrue(noteOutput.contains("权限矩阵禁止"), noteOutput)

        let searchOutput = try await bridge.execute(call: call("search_literature", [
            "query": "test",
        ])) ?? ""
        XCTAssertTrue(searchOutput.contains("权限矩阵禁止"), searchOutput)

        let datasetOutput = try await bridge.execute(call: call("analyze_dataset", [
            "dataset_id": UUID().uuidString,
        ])) ?? ""
        XCTAssertTrue(datasetOutput.contains("权限矩阵禁止"), datasetOutput)

        XCTAssertEqual(approvalCalls, 0, "deny 不得进入审批/执行")
    }

    // MARK: 三类固定研究执行（Review P0-1）

    func testResearchOperationToolsRouteToHostHandler() async throws {
        let env = try makeEnv()
        var handled: [String] = []
        // 用带 researchOperation 的 bridge 重新构造（env.bridge 无钩子）。
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test",
            session: URLSession(configuration: .ephemeral),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let bridge = CodexResearchBridge(
            store: env.store,
            modelClient: client,
            modelName: "m",
            researchOperation: { call, initiator in
                XCTAssertNil(initiator, "主会话执行不得标记为子代理")
                handled.append(call.name)
                return "研究执行结果：\(call.name)"
            }
        ) { _ in .approved }

        for name in ["search_literature", "analyze_dataset", "chemistry_descriptors"] {
            let args: [String: Any] = name == "search_literature"
                ? ["query": "q"]
                : name == "analyze_dataset"
                    ? ["dataset_id": UUID().uuidString]
                    : ["smiles": "CCO"]
            let output = try await bridge.execute(call: call(name, args)) ?? ""
            XCTAssertEqual(output, "研究执行结果：\(name)", "\(name) 必须可执行而非 Unknown tool")
        }
        XCTAssertEqual(Set(handled), ["search_literature", "analyze_dataset", "chemistry_descriptors"])
    }

    func testSubagentRegistrySearchFiltersDeniedSubdirectory() async throws {
        let env = try makeEnv()
        try FileManager.default.createDirectory(at: env.root.appendingPathComponent("Private"), withIntermediateDirectories: true)
        try "PRIVATE_SUBAGENT_SECRET".write(
            to: env.root.appendingPathComponent("Private/secret.txt"),
            atomically: true, encoding: .utf8
        )
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .allow),
            AgentPermissionRule(capability: .readFile, scope: .subdirectory, path: "Private", decision: .deny),
        ]
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test",
            session: URLSession(configuration: .ephemeral),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let bridge = CodexResearchBridge(
            store: env.store,
            modelClient: client,
            modelName: "m",
            permissionSettings: { settings }
        ) { _ in .approved }
        let output = try await bridge.execute(call: call("grep", [
            "pattern": "PRIVATE_SUBAGENT_SECRET", "path": ".",
        ])) ?? ""
        XCTAssertFalse(output.contains("PRIVATE_SUBAGENT_SECRET"), output)
    }

    func testResearchReadAskPromptsAndDenialDoesNotExecute() async throws {
        let env = try makeEnv()
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .ask),
        ]
        var approvals = 0
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test",
            session: URLSession(configuration: .ephemeral),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let bridge = CodexResearchBridge(
            store: env.store,
            modelClient: client,
            modelName: "m",
            permissionSettings: { settings }
        ) { _ in
            approvals += 1
            return .denied
        }
        let output = try await bridge.execute(call: call("read_project_notes", [:])) ?? ""
        XCTAssertTrue(output.contains("用户拒绝"), output)
        XCTAssertEqual(approvals, 1, "readFile=ask 的科研读取必须弹审批，不能静默执行")
    }

    // MARK: 工具面

    func testBridgeDefinitionsIncludeResearchCanvasAndSubagentTools() throws {
        let (_, _, canvasTools, _) = try makeCanvasFixture()
        let env = try makeEnv(canvasTools: canvasTools)
        let names = env.bridge.definitions.map(\.name)

        XCTAssertTrue(names.contains("read_project_notes"))
        XCTAssertTrue(names.contains("propose_memory"))
        XCTAssertTrue(names.contains("canvas_describe"))
        XCTAssertTrue(names.contains("canvas_propose"))
        XCTAssertTrue(names.contains("spawn_subagent"))
        XCTAssertTrue(names.contains("update_plan"))
    }

    /// 真实上游会拒绝重名 function tool（HTTP 400 duplicate function tool name）：
    /// host 合并内置+科研+MCP 后必须名称唯一。
    func testMergedToolSurfaceHasUniqueNamesAndKeepsBuiltinPriority() async throws {
        let env = try makeEnv()
        let host = CodexToolHost(
            rootURL: env.root,
            writeGate: env.store.writeGate,
            research: env.bridge
        ) { _ in .approved }

        let definitions = await host.toolDefinitions()
        let names = definitions.map(\.name)
        XCTAssertEqual(names.count, Set(names).count, "工具名不得重复：\(names)")

        // 内置 read_file 优先于科研 registry 同名定义（schema 取内置）。
        let readFiles = definitions.filter { $0.name == "read_file" }
        XCTAssertEqual(readFiles.count, 1)
        XCTAssertEqual(readFiles.first?.description, CodexToolHost.definitions.first { $0.name == "read_file" }?.description)

        // 科研独有工具仍在。
        XCTAssertTrue(names.contains("read_project_notes"))
        XCTAssertTrue(names.contains("propose_memory"))
        XCTAssertTrue(names.contains("spawn_subagent"))
    }

    // MARK: SSE 桩辅助

    private func jsonLine(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }
}
