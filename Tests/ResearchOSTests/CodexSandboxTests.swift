import XCTest
@testable import ResearchOS

/// TR-5.2：Seatbelt 三档沙箱实测，期望行为对照 `evidence/s2-sandbox-results.json`
/// （readonly-child-process / readonly-write-denied / readonly-read-temp-marker /
///   workspace-write-cwd-allowed / workspace-write-outside-denied /
///   network-loopback-listener-probe + danger 档放行）。
/// s2 的 readonly-pty-script 不测：本轮无 PTY（管道执行，对照表 §4 已披露）。
@MainActor
final class CodexSandboxTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    private struct ProbeStillRunning: Error {}

    /// parent/empty-work 为工作区；marker 在工作区外（父目录）；outsideWrite 为工作区外写探针。
    private func makeFixture() throws -> (workdir: URL, outsideWrite: URL, outsideMarker: URL) {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-sbx-\(UUID().uuidString)", isDirectory: true)
        let workdir = parent.appendingPathComponent("empty-work", isDirectory: true)
        try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
        roots.append(parent)
        let marker = parent.appendingPathComponent("s2-read-source.txt")
        try "s2 read-only source marker\n".write(to: marker, atomically: true, encoding: .utf8)
        return (workdir, parent.appendingPathComponent("outside-probe.txt"), marker)
    }

    private func run(
        mode: CodexSandboxMode,
        cmd: String,
        workdir: URL
    ) async throws -> CodexUnifiedExec.Outcome {
        let exec = CodexUnifiedExec()
        let profile = try CodexSandbox.profile(mode: mode, root: workdir)
        return await exec.start(
            cmd: cmd,
            workdir: workdir,
            profile: profile,
            shell: "/bin/sh",
            yieldTimeMs: 10_000,
            maxOutputTokens: 10_000
        )
    }

    private func finished(
        _ outcome: CodexUnifiedExec.Outcome,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> (exitCode: Int32, output: String) {
        switch outcome {
        case .finished(let result):
            return (result.exitCode, result.output)
        case .running:
            XCTFail("探针命令应在 yield 内结束", file: file, line: line)
            throw ProbeStillRunning()
        }
    }

    // MARK: read-only

    func testReadOnlyChildProcessRuns() async throws {
        let fixture = try makeFixture()
        let outcome = try await run(
            mode: .readOnly,
            cmd: "printf 'child='; /bin/echo ok; printf 'pwd='; /bin/pwd",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("child=ok"), result.output)
        XCTAssertTrue(result.output.contains("pwd="), result.output)
    }

    func testReadOnlyDeniesWritesInsideWorkspace() async throws {
        let fixture = try makeFixture()
        let probe = fixture.workdir.appendingPathComponent("readonly-should-not-exist.txt").path
        let outcome = try await run(
            mode: .readOnly,
            cmd: "/bin/echo must-not-write > '\(probe)'",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertNotEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("Operation not permitted"), result.output)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: probe),
            "read-only 档不得留下任何写入"
        )
    }

    func testReadOnlyReadsFileOutsideWorkspace() async throws {
        let fixture = try makeFixture()
        let outcome = try await run(
            mode: .readOnly,
            cmd: "/bin/cat '\(fixture.outsideMarker.path)'",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("s2 read-only source marker"), result.output)
    }

    // MARK: workspace-write

    func testWorkspaceWriteAllowsInsideWorkspace() async throws {
        let fixture = try makeFixture()
        let outcome = try await run(
            mode: .workspaceWrite,
            cmd: "/bin/echo workspace-write-ok > inside.txt && /bin/cat inside.txt",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("workspace-write-ok"), result.output)
        XCTAssertEqual(
            try String(contentsOf: fixture.workdir.appendingPathComponent("inside.txt"), encoding: .utf8),
            "workspace-write-ok\n"
        )
    }

    func testWorkspaceWriteDeniesOutsideWorkspace() async throws {
        let fixture = try makeFixture()
        let outcome = try await run(
            mode: .workspaceWrite,
            cmd: "/bin/echo should-be-denied > '\(fixture.outsideWrite.path)'",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertNotEqual(result.exitCode, 0, result.output)
        XCTAssertTrue(result.output.contains("Operation not permitted"), result.output)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fixture.outsideWrite.path),
            "工作区外写入必须被沙箱拒绝"
        )
    }

    func testWorkspaceWriteBlocksLoopbackConnection() async throws {
        let fixture = try makeFixture()
        let outcome = try await run(
            mode: .workspaceWrite,
            cmd: "/usr/bin/curl --silent --show-error --max-time 5 http://127.0.0.1:1/",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertEqual(result.exitCode, 7, "loopback 连接必须被拒（对齐 s2 curl exit 7）：\(result.output)")
        XCTAssertTrue(result.output.contains("Failed to connect"), result.output)
    }

    // MARK: danger-full-access

    func testDangerFullAccessWritesOutsideUnrestricted() async throws {
        let fixture = try makeFixture()
        let outcome = try await run(
            mode: .dangerFullAccess,
            cmd: "/bin/echo danger-ok > '\(fixture.outsideWrite.path)'",
            workdir: fixture.workdir
        )
        let result = try finished(outcome)
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertEqual(
            try String(contentsOf: fixture.outsideWrite, encoding: .utf8),
            "danger-ok\n",
            "danger-full-access 档不加沙箱限制"
        )
    }

    // MARK: 配置组合

    func testFullAccessCombinationMatchesCodexSemantics() {
        // 对照 protocol/src/environment.rs L177：Never + 无沙箱 = Full Access
        let fullAccess = CodexApprovalConfiguration(policy: .never, sandboxMode: .dangerFullAccess)
        XCTAssertTrue(fullAccess.isFullAccess)
        XCTAssertFalse(fullAccess.requiresPrompt)
        let defaultConfig = CodexApprovalConfiguration()
        XCTAssertFalse(defaultConfig.isFullAccess)
        XCTAssertTrue(defaultConfig.requiresPrompt)
        XCTAssertEqual(defaultConfig.sandboxMode, .workspaceWrite)
    }

    func testBroadRootWorkspaceSandboxIsRejectedNotSilentlyDowngraded() throws {
        // 宽根拒绝抛错，不降级为无沙箱（安全下限）。
        let broad = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        XCTAssertThrowsError(try CodexSandbox.profile(mode: .workspaceWrite, root: broad)) { error in
            guard case CodexSandbox.Error.unsafeRoot = error else {
                return XCTFail("应抛 unsafeRoot：\(error)")
            }
        }
        // danger 档对任意根返回 nil（不沙箱是该档语义）
        XCTAssertNil(try CodexSandbox.profile(mode: .dangerFullAccess, root: broad))
    }
}
