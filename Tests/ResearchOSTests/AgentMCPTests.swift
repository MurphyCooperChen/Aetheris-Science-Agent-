import XCTest
@testable import ResearchOS

private actor MCPTimeoutTrigger {
    var action: (() async -> Void)?

    func set(_ action: @escaping () async -> Void) {
        self.action = action
    }

    func fire() async {
        await action?()
    }
}

@MainActor
final class AgentMCPTests: XCTestCase {
    func testInitializeListCallAndPathDenial() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "one\ntwo needle\n".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let handler = AgentMCPRequestHandler(tools: AgentMCPToolFactory.workspace(rootURL: root))
        let initialized = try decode(handler.handle(data: json([
            "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]
        ])))
        let result = initialized["result"] as? [String: Any]
        XCTAssertEqual(result?["protocolVersion"] as? String, AgentMCPRequestHandler.protocolVersion)

        let listed = try decode(handler.handle(data: json([
            "jsonrpc": "2.0", "id": 2, "method": "tools/list"
        ])))
        let tools = (listed["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(tools.count, 4)
        XCTAssertTrue(tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true })

        let called = try decode(handler.handle(data: json([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "aetheris_read_file", "arguments": ["path": "note.txt"]]
        ])))
        let callResult = called["result"] as? [String: Any]
        XCTAssertEqual(callResult?["isError"] as? Bool, false)
        let content = callResult?["content"] as? [[String: Any]]
        XCTAssertTrue((content?.first?["text"] as? String)?.contains("needle") == true)

        let denied = try decode(handler.handle(data: json([
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "aetheris_read_file", "arguments": ["path": "../secret"]]
        ])))
        let deniedResult = denied["result"] as? [String: Any]
        XCTAssertEqual(deniedResult?["isError"] as? Bool, true)
        XCTAssertTrue(((deniedResult?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("拒绝") == true)
    }

    func testMalformedAndUnknownMethodsUseJSONRPCErrors() throws {
        let handler = AgentMCPRequestHandler(tools: [])
        let invalid = try decode(handler.handle(data: Data("not json".utf8)))
        XCTAssertEqual(invalid["error"] != nil, true)
        let unknown = try decode(handler.handle(data: json([
            "jsonrpc": "2.0", "id": "abc", "method": "nope"
        ])))
        let error = unknown["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? Int, -32601)
    }

    func testStdioClientDiscoveryCallAndRefusal() async throws {
        guard let executable = ProcessInfo.processInfo.environment["AETHERIS_TEST_BINARY"],
              FileManager.default.isExecutableFile(atPath: executable) else {
            throw XCTSkip("设置 AETHERIS_TEST_BINARY 为已构建的 Aetheris 可执行文件后运行真实 stdio 客户端测试")
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-mcp-client-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "client needle\n".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root) }

        let client = AgentMCPClient(executableURL: URL(fileURLWithPath: executable), workspaceURL: root)
        do {
            try await client.start()
            let tools = try await client.listTools()
            XCTAssertEqual(tools.count, 4)
            let text = try await client.callTool(name: "aetheris_read_file", arguments: ["path": "note.txt"])
            XCTAssertTrue(text.contains("client needle"))
            do {
                _ = try await client.callTool(name: "aetheris_read_file", arguments: ["path": "../secret"])
                XCTFail("越界路径不应成功")
            } catch let error as AgentMCPClientError {
                guard case .server(let message) = error else { return XCTFail("应为 server 错误") }
                XCTAssertTrue(message.contains("拒绝"))
            }
            await client.stop()
        } catch {
            await client.stop()
            throw error
        }
    }

    func testClientRequestTimeoutReleasesPendingAndCanStop() async throws {
        let (executable, root) = try makeFakeServerScript(kind: "hang")
        defer { try? FileManager.default.removeItem(at: root) }
        let trigger = MCPTimeoutTrigger()
        let client = AgentMCPClient(executableURL: executable, workspaceURL: root) { _, action in
            Task { await trigger.set(action) }
            return Task {}
        }

        let startTask = Task { try await client.start() }
        try await waitForMCPCondition { await trigger.action != nil }
        await trigger.fire()
        do {
            _ = try await startTask.value
            XCTFail("无响应的 initialize 应超时")
        } catch let error as AgentMCPClientError {
            XCTAssertEqual(error, .timeout)
        }
        await client.stop()
    }

    func testClientServerExitReleasesPending() async throws {
        let (executable, root) = try makeFakeServerScript(kind: "exit")
        defer { try? FileManager.default.removeItem(at: root) }
        let client = AgentMCPClient(executableURL: executable, workspaceURL: root)
        do {
            try await client.start()
            XCTFail("server 退出后 initialize 不应成功")
        } catch let error as AgentMCPClientError {
            guard case .processExited(let status) = error else {
                return XCTFail("应为 processExited，实际 \(error)")
            }
            XCTAssertEqual(status, 7)
        }
        await client.stop()
        await client.stop()
    }

    private func makeFakeServerScript(kind: String) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-mcp-\(kind)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("fake-server.sh")
        let script: String
        if kind == "exit" {
            script = "#!/bin/zsh\nexit 7\n"
        } else {
            script = "#!/bin/zsh\nwhile true; do sleep 1; done\n"
        }
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return (executable, root)
    }

    private func waitForMCPCondition(_ condition: @escaping @Sendable () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("MCP 条件等待超时")
    }

    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func decode(_ data: Data?) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
    }
}
