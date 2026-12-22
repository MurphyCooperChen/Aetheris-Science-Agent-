import XCTest
@testable import ResearchOS

/// TR-8.1：合成 MCP server 的发现、调用、错误回传在新循环下通过（FR-8）。
/// 合成 server 为 stdio JSON-RPC python 脚本，经真实 AgentMCPClient 传输层连接。
@MainActor
final class CodexMCPBridgeTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        ResponsesStubURLProtocol.reset()
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    // MARK: 合成 MCP server

    private func makeFakeServer() throws -> (executable: URL, root: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-fake-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let executable = root.appendingPathComponent("fake-mcp-server.py")
        let script = """
        #!/usr/bin/python3
        import sys, json
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
            except Exception:
                continue
            if "id" not in req:
                continue
            method = req.get("method")
            if method == "initialize":
                result = {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}}, "serverInfo": {"name": "fake-mcp", "version": "1.0"}}
            elif method == "tools/list":
                result = {"tools": [{"name": "aetheris_probe", "description": "合成探针工具", "inputSchema": {"type": "object", "properties": {"q": {"type": "string"}}, "required": ["q"]}}]}
            elif method == "tools/call":
                params = req.get("params") or {}
                args = params.get("arguments") or {}
                if args.get("q") == "boom":
                    result = {"isError": True, "content": [{"type": "text", "text": "探针失败：参数触发错误"}]}
                else:
                    result = {"isError": False, "content": [{"type": "text", "text": "探针结果：ok " + str(args.get("q", ""))}]}
            else:
                result = {}
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "result": result}) + "\\n")
            sys.stdout.flush()
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, root)
    }

    /// mcp=ask 的权限矩阵（默认矩阵 mcp=deny，测试须显式放开）。
    private func askMatrix() -> () -> AgentPermissionSettings {
        {
            var settings = AgentPermissionSettings()
            settings.rules = settings.rules.map { rule in
                rule.capability == .mcp
                    ? AgentPermissionRule(capability: .mcp, scope: .workspace, decision: .ask)
                    : rule
            }
            return settings
        }
    }

    private func makeHost(
        bridge: CodexMCPBridge,
        settings: @escaping () -> AgentPermissionSettings,
        log: ApprovalLog? = nil,
        decisions: [CodexApprovalDecision] = [.approved]
    ) throws -> CodexToolHost {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-mcp-host-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        var index = 0
        let decisions = decisions
        return CodexToolHost(
            rootURL: root,
            writeGate: WorkspaceWriteGate(),
            permissionSettings: settings,
            mcp: bridge
        ) { request in
            log?.requests.append(request)
            let decision = index < decisions.count ? decisions[index] : (decisions.last ?? .approved)
            index += 1
            return decision
        }
    }

    private final class ApprovalLog {
        var requests: [CodexToolApprovalRequest] = []
    }

    private func call(_ name: String, _ arguments: [String: Any]) -> CodexToolCall {
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return CodexToolCall(
            itemID: "fc_mcp",
            callID: "call_mcp",
            name: name,
            namespace: nil,
            arguments: String(data: data, encoding: .utf8)!
        )
    }

    func testMCPBridgeWiringGateDefaultsDenyAndAllowsExplicitRule() throws {
        // 生产 AgentRuntime.makeCodexMCPBridgeIfAllowed 是私有方法；这里锁定其
        // 唯一决策依据：默认 mcp=deny 不得启动，显式 ask/workspace 才可启动。
        let defaultSettings = AgentPermissionSettings()
        let defaultEffect = AgentPermissionEngine.decision(
            for: AgentPermissionRequest(capability: .mcp, target: "aetheris"),
            settings: defaultSettings
        )
        guard case .deny = defaultEffect else {
            return XCTFail("默认 MCP 必须 deny，避免意外启动子进程")
        }
        var allowed = AgentPermissionSettings()
        allowed.rules = allowed.rules.map { rule in
            rule.capability == .mcp
                ? AgentPermissionRule(capability: .mcp, scope: .workspace, decision: .ask)
                : rule
        }
        let allowedEffect = AgentPermissionEngine.decision(
            for: AgentPermissionRequest(capability: .mcp, target: "aetheris"),
            settings: allowed
        )
        guard case .ask = allowedEffect else {
            return XCTFail("显式 workspace/ask 应允许进入发现与审批链：\(allowedEffect)")
        }
    }

    func testDiscoveryStartsClientWithoutExplicitStartAndShutdownIsIdempotent() async throws {
        let (executable, root) = try makeFakeServer()
        let client = AgentMCPClient(executableURL: executable, workspaceURL: root)
        let bridge = CodexMCPBridge(client: client, serverName: "aetheris")
        // 故意不调用 client.start()：生产宿主只构造 bridge，discover 必须自行启动。
        let definitions = try await bridge.discover()
        XCTAssertEqual(definitions.map(\.name), ["mcp__aetheris__aetheris_probe"])
        let second = try await bridge.discover()
        XCTAssertEqual(second, definitions, "缓存命中不应重复 initialize")
        await bridge.shutdown()
        await bridge.shutdown()
    }

    // MARK: 发现 / 调用 / 错误回传（经真实 stdio 传输）

    func testDiscoveryCallAndErrorFeedBackThroughNewLoop() async throws {
        let (executable, root) = try makeFakeServer()
        let client = AgentMCPClient(executableURL: executable, workspaceURL: root)
        let bridge = CodexMCPBridge(client: client, serverName: "aetheris")
        do {
            try await client.start()
            try await runDiscoveryScenario(bridge: bridge)
        } catch {
            await bridge.shutdown()
            throw error
        }
        await bridge.shutdown()
    }

    private func runDiscoveryScenario(bridge: CodexMCPBridge) async throws {
        // 1) 发现：Codex 形态限定名 + 描述 + schema
        let definitions = try await bridge.discover()
        XCTAssertEqual(definitions.count, 1)
        XCTAssertEqual(definitions.first?.name, "mcp__aetheris__aetheris_probe")
        XCTAssertEqual(definitions.first?.description, "合成探针工具")
        XCTAssertEqual(definitions.first?.parameters?.objectValue?["type"]?.stringValue, "object")

        // 缓存命中：第二次发现不再请求
        let cached = try await bridge.discover()
        XCTAssertEqual(cached, definitions)

        // 2) 调用回填（经 host：矩阵 ask + 审批通过）
        let log = ApprovalLog()
        let host = try makeHost(bridge: bridge, settings: askMatrix(), log: log)
        let output = try await host.execute(call: call("mcp__aetheris__aetheris_probe", ["q": "hello"]))
        XCTAssertEqual(output, "探针结果：ok hello")
        XCTAssertEqual(log.requests.count, 1)
        XCTAssertEqual(log.requests.first?.toolName, "mcp__aetheris__aetheris_probe")
        XCTAssertTrue(log.requests.first?.reviewText.contains("MCP 工具") == true)

        // 3) 错误回传：server isError → 文本回填给模型（不抛、不中断 turn）
        let errorOutput = try await host.execute(call: call("mcp__aetheris__aetheris_probe", ["q": "boom"]))
        XCTAssertTrue(errorOutput.contains("探针失败：参数触发错误"), errorOutput)
        XCTAssertTrue(errorOutput.contains("MCP 调用失败"), errorOutput)

        // 4) 端到端：runner 发起 MCP 调用 → function_call_output 回填探针结果
        ResponsesStubURLProtocol.reset()
        let mcpCallItem: [String: Any] = [
            "type": "function_call", "status": "completed", "id": "fc_1",
            "name": "mcp__aetheris__aetheris_probe",
            "arguments": #"{"q":"roundtrip"}"#, "call_id": "call_1",
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": mcpCallItem],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage()]],
            ])),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "探针已返回。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage()]],
            ])),
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        let modelClient = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test-key",
            session: URLSession(configuration: configuration),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let runner = CodexTurnRunner(
            client: modelClient,
            model: "m",
            tools: await host.toolDefinitions(),
            maxModelRequests: 5,
            executeTool: { call in try await host.execute(call: call) }
        )
        let result = try await runner.run(initialInput: [
            .message(CodexInputMessage(
                role: "user",
                content: [CodexInputContent(type: "input_text", text: "调用探针")]
            )),
        ]) { _ in }

        XCTAssertEqual(result.text, "探针已返回。")
        XCTAssertEqual(result.toolCallCount, 1)
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        // 工具面含 MCP 限定名
        XCTAssertTrue(secondRequest.tools.contains { $0.name == "mcp__aetheris__aetheris_probe" })
        guard case .functionCallOutput(let fill) = secondRequest.input.last else {
            return XCTFail("末项应回填 function_call_output")
        }
        XCTAssertEqual(fill.output.first?.text, "探针结果：ok roundtrip")
    }

    // MARK: 权限矩阵与命名解析

    func testPermissionMatrixDenyBlocksMCPWithoutPrompt() async throws {
        let (executable, root) = try makeFakeServer()
        let client = AgentMCPClient(executableURL: executable, workspaceURL: root)
        let bridge = CodexMCPBridge(client: client, serverName: "aetheris")
        do {
            try await client.start()
            let log = ApprovalLog()
            // 默认矩阵 mcp=deny
            let host = try makeHost(bridge: bridge, settings: { AgentPermissionSettings() }, log: log)
            let output = try await host.execute(call: call("mcp__aetheris__aetheris_probe", ["q": "hello"]))

            XCTAssertTrue(output.contains("权限矩阵禁止"), output)
            XCTAssertTrue(log.requests.isEmpty, "矩阵 deny 不得进入审批")
        } catch {
            await bridge.shutdown()
            throw error
        }
        await bridge.shutdown()
    }

    func testQualifiedLocalNameParsing() {
        XCTAssertEqual(CodexMCPBridge.localName(qualified: "mcp__aetheris__aetheris_probe"), "aetheris_probe")
        XCTAssertEqual(CodexMCPBridge.localName(qualified: "mcp__srv__tool__with__parts"), "tool__with__parts")
        XCTAssertNil(CodexMCPBridge.localName(qualified: "read_file"))
        XCTAssertNil(CodexMCPBridge.localName(qualified: "mcp__onlyserver"))
        XCTAssertTrue(CodexMCPBridge.isMCPTool("mcp__a__b"))
        XCTAssertFalse(CodexMCPBridge.isMCPTool("exec_command"))
    }

    // MARK: SSE 桩辅助

    private func jsonLine(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func usage() -> [String: Any] {
        ["input_tokens": 10, "output_tokens": 5, "total_tokens": 15]
    }
}
