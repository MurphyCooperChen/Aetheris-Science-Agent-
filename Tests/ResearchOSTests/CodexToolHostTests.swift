import XCTest
@testable import ResearchOS

/// TR-4.1：shell / apply_patch / 读取搜索三类工具的调用、回填与进度事件测试；
/// 补丁与命令写入必经审批路径（批准落盘、拒绝零写入）。
/// TR-4.2：宿主层观察预算截断不回退（既有 50 条/截断测试由 AgentWorkspaceToolsTests 覆盖，同批回归）。
@MainActor
final class CodexToolHostTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        ResponsesStubURLProtocol.reset()
        super.tearDown()
    }

    // MARK: 夹具

    /// 审批记录（引用类型，供逃逸闭包安全写入）。
    private final class ApprovalLog {
        var requests: [CodexToolApprovalRequest] = []
    }

    private func makeWorkspace() throws -> (URL, WorkspaceWriteGate) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-codex-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return (root, WorkspaceWriteGate())
    }

    private func makeHost(
        root: URL,
        gate: WorkspaceWriteGate,
        decisions: [CodexApprovalDecision] = [.approved],
        configuration: CodexApprovalConfiguration = CodexApprovalConfiguration(),
        permissionSettings: @escaping () -> AgentPermissionSettings = { AgentPermissionSettings() },
        log: ApprovalLog? = nil
    ) -> CodexToolHost {
        var index = 0
        let decisions = decisions
        return CodexToolHost(
            rootURL: root,
            writeGate: gate,
            configuration: configuration,
            permissionSettings: permissionSettings
        ) { request in
            log?.requests.append(request)
            let decision = index < decisions.count ? decisions[index] : (decisions.last ?? .approved)
            index += 1
            return decision
        }
    }

    private func call(_ name: String, _ arguments: [String: Any]) -> CodexToolCall {
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return CodexToolCall(
            itemID: "fc_test",
            callID: "call_test",
            name: name,
            namespace: nil,
            arguments: String(data: data, encoding: .utf8)!
        )
    }

    private func read(_ root: URL, _ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: exec_command（批准执行 / 拒绝不运行）

    func testExecCommandApprovedRunsSandboxedAndFormatsCodexOutput() async throws {
        let (root, gate) = try makeWorkspace()
        let log = ApprovalLog()
        let host = makeHost(root: root, gate: gate, log: log)

        let output = try await host.execute(call: call("exec_command", [
            "cmd": "echo aetheris-exec-ok",
            "yield_time_ms": 10_000,
        ]))

        XCTAssertTrue(output.contains("Wall time:"), output)
        XCTAssertTrue(output.contains("Process exited with code 0"), output)
        XCTAssertTrue(output.contains("Output:"), output)
        XCTAssertTrue(output.contains("aetheris-exec-ok"), output)

        XCTAssertEqual(log.requests.count, 1)
        XCTAssertEqual(log.requests.first?.toolName, "exec_command")
        XCTAssertTrue(log.requests.first?.reviewText.contains("aetheris-exec-ok") == true)
        XCTAssertTrue(log.requests.first?.reviewText.contains("沙箱") == true)
    }

    func testExecCommandAcceptsLegacyArgvArrayAndRunsUnderSandbox() async throws {
        // TR-10.2 实机：MiMo 按旧习惯传 ["echo", "..."]，曾被当成 shell 数组字面量。
        let (root, gate) = try makeWorkspace()
        let log = ApprovalLog()
        let host = makeHost(root: root, gate: gate, log: log)

        let output = try await host.execute(call: call("exec_command", [
            "cmd": ["echo", "argv-ok", "two words"],
        ]))

        XCTAssertTrue(output.contains("Process exited with code 0"), output)
        XCTAssertTrue(output.contains("argv-ok two words"), output)
        XCTAssertFalse(output.contains("command not found"), output)
        XCTAssertEqual(log.requests.first?.summary, "echo argv-ok 'two words'")
        // 非法参数仍应明确失败，不执行空命令。
        XCTAssertNil(CodexToolHost.commandString(["echo", 12]))
        XCTAssertNil(CodexToolHost.commandString([String]()))
        XCTAssertEqual(CodexToolHost.commandString("  pwd  "), "pwd")
    }

    func testExecCommandDeniedDoesNotRun() async throws {
        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate, decisions: [.denied])

        let output = try await host.execute(call: call("exec_command", [
            "cmd": "echo should-not-run > denied-marker.txt",
        ]))

        XCTAssertTrue(output.contains("用户拒绝执行该命令"), output)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent("denied-marker.txt").path),
            "拒绝后不得产生任何文件副作用"
        )
    }

    // MARK: 长会话 exec + write_stdin

    func testExecSessionYieldsSessionIDAndWriteStdinContinues() async throws {
        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate)

        let start = try await host.execute(call: call("exec_command", [
            "cmd": "read line; echo got-$line",
            "yield_time_ms": 250,
        ]))
        XCTAssertTrue(start.contains("Process running with session ID"), start)

        let pattern = try NSRegularExpression(pattern: "session ID (\\d+)")
        let nsRange = NSRange(start.startIndex..., in: start)
        let match = try XCTUnwrap(pattern.firstMatch(in: start, range: nsRange))
        let idRange = Range(match.range(at: 1), in: start)!
        let sessionID = Int(String(start[idRange]))!

        let finish = try await host.execute(call: call("write_stdin", [
            "session_id": sessionID,
            "chars": "hello\n",
            "yield_time_ms": 10_000,
        ]))
        XCTAssertTrue(finish.contains("Process exited with code 0"), finish)
        XCTAssertTrue(finish.contains("got-hello"), finish)
    }

    func testWriteStdinUnknownSessionReportsError() async throws {
        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate)
        let output = try await host.execute(call: call("write_stdin", ["session_id": 999]))
        XCTAssertTrue(output.contains("not found"), output)
    }

    // MARK: apply_patch（多文件原子审批）

    private let multiFilePatch = """
    *** Begin Patch
    *** Add File: added.txt
    +hello from patch
    *** Update File: existing.txt
    @@
    -old line
    +new line
    *** Delete File: gone.txt
    *** End Patch
    """

    func testApplyPatchApprovedWritesAllFilesAndReportsCodexSummary() async throws {
        let (root, gate) = try makeWorkspace()
        try "old line\n".write(to: root.appendingPathComponent("existing.txt"), atomically: true, encoding: .utf8)
        try "delete me\n".write(to: root.appendingPathComponent("gone.txt"), atomically: true, encoding: .utf8)
        let log = ApprovalLog()
        let host = makeHost(root: root, gate: gate, log: log)

        let output = try await host.execute(call: call("apply_patch", ["patch": multiFilePatch]))

        XCTAssertTrue(output.contains("Success. Updated the following files:"), output)
        XCTAssertTrue(output.contains("A added.txt"), output)
        XCTAssertTrue(output.contains("M existing.txt"), output)
        XCTAssertTrue(output.contains("D gone.txt"), output)

        XCTAssertEqual(read(root, "added.txt"), "hello from patch\n")
        XCTAssertEqual(read(root, "existing.txt"), "new line\n")
        XCTAssertNil(read(root, "gone.txt"))

        // 单次审批覆盖整份补丁，reviewText 含各文件 diff
        XCTAssertEqual(log.requests.count, 1)
        XCTAssertEqual(log.requests.first?.toolName, "apply_patch")
        XCTAssertTrue(log.requests.first?.reviewText.contains("added.txt") == true)
        XCTAssertTrue(log.requests.first?.reviewText.contains("existing.txt") == true)
    }

    func testApplyPatchDeniedLeavesAllFilesUnchanged() async throws {
        let (root, gate) = try makeWorkspace()
        try "old line\n".write(to: root.appendingPathComponent("existing.txt"), atomically: true, encoding: .utf8)
        try "delete me\n".write(to: root.appendingPathComponent("gone.txt"), atomically: true, encoding: .utf8)
        let host = makeHost(root: root, gate: gate, decisions: [.denied])

        let output = try await host.execute(call: call("apply_patch", ["patch": multiFilePatch]))

        XCTAssertTrue(output.contains("用户拒绝了此操作"), output)
        XCTAssertNil(read(root, "added.txt"))
        XCTAssertEqual(read(root, "existing.txt"), "old line\n")
        XCTAssertEqual(read(root, "gone.txt"), "delete me\n")
    }

    func testApplyPatchMoveRenamesFileWithUpdatedContent() async throws {
        let (root, gate) = try makeWorkspace()
        try "a\n".write(to: root.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)
        let host = makeHost(root: root, gate: gate)

        let patch = """
        *** Begin Patch
        *** Update File: old.txt
        *** Move to: new.txt
        @@
        -a
        +b
        *** End Patch
        """
        let output = try await host.execute(call: call("apply_patch", ["patch": patch]))

        XCTAssertTrue(output.contains("Success. Updated the following files:"), output)
        XCTAssertTrue(output.contains("A new.txt"), output)
        XCTAssertTrue(output.contains("D old.txt"), output)
        XCTAssertEqual(read(root, "new.txt"), "b\n")
        XCTAssertNil(read(root, "old.txt"))
    }

    func testApplyPatchParseErrorReturnsCodexStyleMessage() async throws {
        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate)

        let output = try await host.execute(call: call("apply_patch", ["patch": "no markers here"]))
        XCTAssertTrue(
            output.contains("The first line of the patch must be '*** Begin Patch'"),
            output
        )

        let missingEnd = try await host.execute(call: call("apply_patch", [
            "patch": "*** Begin Patch\n*** Add File: x.txt\n+x",
        ]))
        XCTAssertTrue(
            missingEnd.contains("The last line of the patch must be '*** End Patch'"),
            missingEnd
        )
        XCTAssertNil(read(root, "x.txt"))
    }

    func testApplyPatchPathEscapeIsRejected() async throws {
        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate)
        let output = try await host.execute(call: call("apply_patch", [
            "patch": "*** Begin Patch\n*** Add File: ../escape.txt\n+x\n*** End Patch",
        ]))
        XCTAssertTrue(output.contains("拒绝") || output.contains("未获授权"), output)
        XCTAssertNil(read(root, "../escape.txt"))
    }

    // MARK: 审批三路径与策略档位（TR-5.1）

    func testApprovalCancelledAbortsTurnWithoutSecondRequest() async throws {
        ResponsesStubURLProtocol.reset()
        let functionCallItem: [String: Any] = [
            "type": "function_call",
            "status": "completed",
            "id": "fc_1",
            "name": "exec_command",
            "arguments": #"{"cmd":"echo cancelled > never-runs.txt"}"#,
            "call_id": "call_1",
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": functionCallItem],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(10, 5)]],
            ])),
            // 不应被消费：取消后 turn 中止
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(1, 1)]],
            ])),
        ]

        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate, decisions: [.cancelled])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test-key",
            session: URLSession(configuration: configuration),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let runner = CodexTurnRunner(
            client: client,
            model: "gpt-5.1-codex",
            tools: CodexToolHost.definitions,
            maxModelRequests: 5,
            executeTool: { call in try await host.execute(call: call) }
        )

        do {
            _ = try await runner.run(initialInput: [
                .message(CodexInputMessage(
                    role: "user",
                    content: [CodexInputContent(type: "input_text", text: "执行")]
                )),
            ]) { _ in }
            XCTFail("审批取消应中止整个 turn")
        } catch is CodexTurnCancelled {
            // 预期：向上传播，不回填继续
        }
        // 取消后不得发起第二次模型请求（无绕过）
        XCTAssertEqual(ResponsesStubURLProtocol.requests.count, 1)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: root.appendingPathComponent("never-runs.txt").path)
        )
    }

    func testPolicyNeverSkipsApprovalPromptButSandboxStillApplies() async throws {
        let (root, gate) = try makeWorkspace()
        let log = ApprovalLog()
        let host = makeHost(
            root: root,
            gate: gate,
            configuration: CodexApprovalConfiguration(policy: .never, sandboxMode: .workspaceWrite),
            log: log
        )

        let output = try await host.execute(call: call("exec_command", ["cmd": "echo no-prompt-needed"]))

        XCTAssertTrue(log.requests.isEmpty, "never 档不得弹审批")
        XCTAssertTrue(output.contains("Process exited with code 0"), output)
        XCTAssertTrue(output.contains("no-prompt-needed"), output)
    }

    func testReadOnlySandboxRejectsPatchWithoutPrompt() async throws {
        let (root, gate) = try makeWorkspace()
        try "old\n".write(to: root.appendingPathComponent("target.txt"), atomically: true, encoding: .utf8)
        let log = ApprovalLog()
        let host = makeHost(
            root: root,
            gate: gate,
            configuration: CodexApprovalConfiguration(policy: .onRequest, sandboxMode: .readOnly),
            log: log
        )

        let output = try await host.execute(call: call("apply_patch", [
            "patch": """
            *** Begin Patch
            *** Update File: target.txt
            @@
            -old
            +changed
            *** End Patch
            """,
        ]))

        XCTAssertTrue(output.contains("read-only sandbox"), output)
        XCTAssertTrue(log.requests.isEmpty, "read-only 档写拒绝发生在沙箱层，不弹审批")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("target.txt"), encoding: .utf8), "old\n")
    }

    func testPermissionMatrixDenyBlocksCommandAndPatchWithoutPrompt() async throws {
        let (root, gate) = try makeWorkspace()
        try "keep\n".write(to: root.appendingPathComponent("m.txt"), atomically: true, encoding: .utf8)
        let log = ApprovalLog()
        let deniedSettings = {
            var settings = AgentPermissionSettings()
            settings.rules = [
                AgentPermissionRule(capability: .executeCommand, scope: .workspace, decision: .deny),
                AgentPermissionRule(capability: .writeFile, scope: .workspace, decision: .deny),
            ]
            return settings
        }
        let host = makeHost(
            root: root,
            gate: gate,
            permissionSettings: deniedSettings,
            log: log
        )

        let commandOutput = try await host.execute(call: call("exec_command", [
            "cmd": "echo matrix-should-not-run > matrix-marker.txt",
        ]))
        XCTAssertTrue(commandOutput.contains("权限矩阵禁止"), commandOutput)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("matrix-marker.txt").path))

        let patchOutput = try await host.execute(call: call("apply_patch", [
            "patch": """
            *** Begin Patch
            *** Update File: m.txt
            @@
            -keep
            +changed
            *** End Patch
            """,
        ]))
        XCTAssertTrue(patchOutput.contains("权限矩阵禁止"), patchOutput)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("m.txt"), encoding: .utf8), "keep\n")
        XCTAssertTrue(log.requests.isEmpty, "矩阵 deny 不得进入审批（无绕过）")
    }

    func testReadOnlyToolsAlsoHonorReadFileDenyWithoutReading() async throws {
        let (root, gate) = try makeWorkspace()
        try "SECRET-CONTENT".write(to: root.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .deny),
        ]
        let log = ApprovalLog()
        let host = makeHost(root: root, gate: gate, permissionSettings: { settings }, log: log)

        let read = try await host.execute(call: call("read_file", ["path": "secret.txt"]))
        let list = try await host.execute(call: call("list_dir", ["path": "."]))
        let grep = try await host.execute(call: call("grep", ["pattern": "SECRET", "path": "."]))

        XCTAssertTrue(read.contains("权限矩阵禁止"), read)
        XCTAssertFalse(read.contains("SECRET-CONTENT"), "deny 后不得返回文件内容")
        XCTAssertTrue(list.contains("权限矩阵禁止"), list)
        XCTAssertTrue(grep.contains("权限矩阵禁止"), grep)
        XCTAssertTrue(log.requests.isEmpty, "deny 不得进入审批或实际读取")
    }

    func testRecursiveSearchFiltersDeniedSubdirectoryEvenWhenRootAllowed() async throws {
        let (root, gate) = try makeWorkspace()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Private"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Open"), withIntermediateDirectories: true)
        try "PRIVATE_SECRET_MARKER".write(to: root.appendingPathComponent("Private/secret.txt"), atomically: true, encoding: .utf8)
        try "OPEN_MARKER".write(to: root.appendingPathComponent("Open/open.txt"), atomically: true, encoding: .utf8)
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .allow),
            AgentPermissionRule(capability: .readFile, scope: .subdirectory, path: "Private", decision: .deny),
        ]
        let host = makeHost(root: root, gate: gate, permissionSettings: { settings })

        let grep = try await host.execute(call: call("grep", ["pattern": "MARKER", "path": "."]))
        let glob = try await host.execute(call: call("glob", ["pattern": "**/*.txt", "path": "."]))
        let list = try await host.execute(call: call("list_dir", ["path": "."]))

        XCTAssertFalse(grep.contains("PRIVATE_SECRET"), "递归 grep 不得读取 deny 子目录：\(grep)")
        XCTAssertTrue(grep.contains("OPEN_MARKER"), "允许目录仍应可搜索：\(grep)")
        XCTAssertFalse(glob.contains("Private/secret"), "glob 不得列出 deny 子目录：\(glob)")
        XCTAssertTrue(glob.contains("Open/open.txt"), "\(glob)")
        XCTAssertFalse(list.contains("Private"), "根目录列表不得暴露 deny 子目录")
    }

    func testAskReadDirectoryPromptsAndDenialReturnsNoContent() async throws {
        let (root, gate) = try makeWorkspace()
        try "SECRET".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .ask),
        ]
        let log = ApprovalLog()
        let host = makeHost(
            root: root, gate: gate,
            decisions: [.denied],
            permissionSettings: { settings },
            log: log
        )
        let output = try await host.execute(call: call("read_file", ["path": "a.txt"]))
        XCTAssertTrue(output.contains("用户拒绝"), output)
        XCTAssertFalse(output.contains("SECRET"))
        XCTAssertEqual(log.requests.count, 1)
        XCTAssertEqual(log.requests.first?.toolName, "read_file")
    }

    func testSymlinkIntoAskDirectoryRequiresApprovalViaRealpathScope() async throws {
        let (root, gate) = try makeWorkspace()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Secret"), withIntermediateDirectories: true)
        try "LINK_ASK_CONTENT".write(to: root.appendingPathComponent("Secret/a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link"),
            withDestinationURL: root.appendingPathComponent("Secret")
        )
        var settings = AgentPermissionSettings()
        settings.rules = [
            AgentPermissionRule(capability: .readFile, scope: .workspace, decision: .allow),
            AgentPermissionRule(capability: .readFile, scope: .subdirectory, path: "Secret", decision: .ask),
        ]
        let log = ApprovalLog()
        let host = makeHost(
            root: root, gate: gate, decisions: [.denied],
            permissionSettings: { settings }, log: log
        )
        let output = try await host.execute(call: call("read_file", ["path": "link/a.txt"]))
        XCTAssertTrue(output.contains("用户拒绝"), output)
        XCTAssertFalse(output.contains("LINK_ASK_CONTENT"))
        XCTAssertEqual(log.requests.count, 1, "realpath 指向 ask 子目录时不得按 symlink 的 allow 静默读取")
    }

    // MARK: 读取搜索

    func testReadOnlyToolsRouteThroughHostWithBounds() async throws {
        let (root, gate) = try makeWorkspace()
        let many = root.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for index in 0..<55 {
            try "needle \(index)\n".write(
                to: many.appendingPathComponent("match-\(index).txt"),
                atomically: true,
                encoding: .utf8
            )
        }
        try "alpha\nneedle target\n".write(
            to: root.appendingPathComponent("a.txt"),
            atomically: true,
            encoding: .utf8
        )
        let host = makeHost(root: root, gate: gate)

        let readOutput = try await host.execute(call: call("read_file", ["path": "a.txt"]))
        XCTAssertTrue(readOutput.contains("needle target"), readOutput)

        let grepOutput = try await host.execute(call: call("grep", [
            "pattern": "needle", "path": "many", "glob": "*.txt",
        ]))
        let matches = grepOutput.components(separatedBy: "\n").filter { $0.contains(":1:") }
        XCTAssertEqual(matches.count, 50, "观察预算 50 条上限不回退")
        XCTAssertTrue(grepOutput.contains("上限") || grepOutput.contains("截断"), grepOutput)

        let unknown = try await host.execute(call: call("no_such_tool", [:]))
        XCTAssertTrue(unknown.contains("Unknown tool"), unknown)
    }

    func testExecOutputIsClippedByObservationBudget() async throws {
        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate)
        let output = try await host.execute(call: call("exec_command", [
            "cmd": "seq 1 20000",
            "yield_time_ms": 10_000,
            "max_output_tokens": 100_000,
        ]))
        XCTAssertTrue(output.contains("已截断"), "超预算输出必须带截断标记：\(output.prefix(200))")
        XCTAssertLessThanOrEqual(output.count, AgentToolCatalog.resultLimit(for: "exec_command") + 500)
    }

    // MARK: 与 run_turn 集成（调用/回填/进度事件）

    func testRunnerIntegrationEmitsToolEventsAndFeedsBackExecOutput() async throws {
        ResponsesStubURLProtocol.reset()
        let functionCallItem: [String: Any] = [
            "type": "function_call",
            "status": "completed",
            "id": "fc_1",
            "name": "exec_command",
            "arguments": #"{"cmd":"echo runner-ok"}"#,
            "call_id": "call_1",
        ]
        ResponsesStubURLProtocol.scripted = [
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_1"]],
                ["type": "response.output_item.done", "item": functionCallItem],
                ["type": "response.completed", "response": ["id": "resp_1", "usage": usage(10, 5)]],
            ])),
            .init(status: 200, body: sse([
                ["type": "response.created", "response": ["id": "resp_2"]],
                ["type": "response.output_item.done", "item": [
                    "type": "message", "id": "msg_2", "role": "assistant",
                    "content": [["type": "output_text", "text": "命令已完成。"]],
                ]],
                ["type": "response.completed", "response": ["id": "resp_2", "usage": usage(10, 5)]],
            ])),
        ]

        let (root, gate) = try makeWorkspace()
        let host = makeHost(root: root, gate: gate)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponsesStubURLProtocol.self]
        let client = CodexResponsesClient(
            baseURL: URL(string: "http://127.0.0.1:9/v1")!,
            apiKey: "sk-test-key",
            session: URLSession(configuration: configuration),
            maxRetryCount: 0,
            delay: { _ in }
        )
        let runner = CodexTurnRunner(
            client: client,
            model: "gpt-5.1-codex",
            tools: CodexToolHost.definitions,
            maxModelRequests: 5,
            executeTool: { call in try await host.execute(call: call) }
        )

        var events: [CodexTurnEvent] = []
        let result = try await runner.run(initialInput: [
            .message(CodexInputMessage(
                role: "user",
                content: [CodexInputContent(type: "input_text", text: "执行 echo")]
            )),
        ]) { events.append($0) }

        let kinds = events.map { event -> String in
            switch event {
            case .toolStarted(let call): return "toolStarted:\(call.name)"
            case .toolCompleted(let call, _): return "toolCompleted:\(call.name)"
            default: return "other"
            }
        }
        XCTAssertTrue(kinds.contains("toolStarted:exec_command"), "\(kinds)")
        XCTAssertTrue(kinds.contains("toolCompleted:exec_command"), "\(kinds)")

        // 回填：第二请求的 function_call_output 含 Codex 形态 exec 输出
        let secondBody = try XCTUnwrap(ResponsesStubURLProtocol.requestBodies.last)
        let secondRequest = try JSONDecoder().decode(CodexResponsesRequest.self, from: secondBody)
        guard case .functionCallOutput(let fill) = secondRequest.input.last else {
            return XCTFail("末项应回填 function_call_output：\(secondRequest.input)")
        }
        let text = fill.output.first?.text ?? ""
        XCTAssertTrue(text.contains("Process exited with code 0"), text)
        XCTAssertTrue(text.contains("runner-ok"), text)
        XCTAssertEqual(result.toolCallCount, 1)
        XCTAssertEqual(result.text, "命令已完成。")
    }

    // MARK: SSE 桩辅助（与 CodexTurnRunnerTests 同构）

    private func jsonLine(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { "data: " + jsonLine($0) + "\n" }.joined() + "\n"
    }

    private func usage(_ input: Int, _ output: Int) -> [String: Any] {
        [
            "input_tokens": input,
            "output_tokens": output,
            "total_tokens": input + output,
        ]
    }
}
