import XCTest
@testable import ResearchOS

final class AgentSubagentTests: XCTestCase {
    func testRoleToolWhitelistsAreLeastPrivilege() {
        XCTAssertTrue(AgentSubagentRole.fileExplorer.allowedTools.contains("read_file"))
        XCTAssertFalse(AgentSubagentRole.fileExplorer.allowedTools.contains("write_file"))
        XCTAssertFalse(AgentSubagentRole.fileExplorer.allowedTools.contains("exec_command"))
        XCTAssertTrue(AgentSubagentRole.literatureResearcher.allowedTools.contains("search_literature"))
        XCTAssertFalse(AgentSubagentRole.literatureResearcher.allowedTools.contains("analyze_dataset"))
        XCTAssertTrue(AgentSubagentRole.dataAnalyst.allowedTools.contains("analyze_dataset"))
        XCTAssertFalse(AgentSubagentRole.dataAnalyst.allowedTools.contains("write_file"))
    }

    func testRequestRejectsPathEscapeAndEmptyObjective() {
        let badPath = AgentSubagentRequest(role: .fileExplorer, objective: "查找文件", allowedPaths: ["../secret"])
        XCTAssertNotNil(badPath.validationError())
        let empty = AgentSubagentRequest(role: .fileExplorer, objective: "  ")
        XCTAssertNotNil(empty.validationError())
        let good = AgentSubagentRequest(role: .fileExplorer, objective: "查找报告", allowedPaths: ["Artifacts"])
        XCTAssertNil(good.validationError())
    }

    func testOutputSchemaAndParentSummaryAreBounded() {
        let json = """
        ```json
        {"status":"ok","summary_md":"发现两条证据","findings":[{"claim":"A","source":"p.2"}],"artifacts":["Artifacts/a.md"]}
        ```
        """
        let result = AgentSubagentOutputParser.parse(json, toolCallCount: 3, duration: 12)
        XCTAssertEqual(result.status, .ok)
        XCTAssertEqual(result.findings.first?.source, "p.2")
        XCTAssertEqual(result.artifactPaths, ["Artifacts/a.md"])
        XCTAssertTrue(result.parentMessage().contains("发现两条证据"))
        XCTAssertTrue(result.parentMessage().contains("Artifacts/a.md"))

        let huge = AgentSubagentResult(
            status: .ok, summaryMarkdown: String(repeating: "x", count: 20_000), findings: [],
            artifactPaths: [], toolCallCount: 1, duration: 1
        )
        XCTAssertLessThanOrEqual(huge.parentMessage().count, 4_500)
    }

    func testPathGuardCanonicalizesDotDotSymlinkAndImplicitSearchRoots() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-subagent-paths-\(UUID().uuidString)", isDirectory: true)
        let allowed = root.appendingPathComponent("Artifacts", isDirectory: true)
        let sibling = root.appendingPathComponent("Papers", isDirectory: true)
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "secret".write(to: sibling.appendingPathComponent("private.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: allowed.appendingPathComponent("escape"), withDestinationURL: sibling)

        XCTAssertNoThrow(try AgentSubagentPathGuard.validate(
            toolName: "read_file", argumentsJSON: #"{"path":"Artifacts/report.md"}"#,
            allowedPaths: ["Artifacts"], workspaceRoot: root
        ))
        for path in ["Artifacts/../Papers/private.md", "Papers/private.md", "Artifacts/escape/private.md"] {
            XCTAssertThrowsError(try AgentSubagentPathGuard.validate(
                toolName: "read_file", argumentsJSON: #"{"path":"\#(path)"}"#,
                allowedPaths: ["Artifacts"], workspaceRoot: root
            )) { error in
                guard case AgentSubagentRunnerError.denied = error else {
                    return XCTFail("应为拒绝：\(path) -> \(error)")
                }
            }
        }
        XCTAssertThrowsError(try AgentSubagentPathGuard.validate(
            toolName: "grep", argumentsJSON: #"{"pattern":"needle"}"#,
            allowedPaths: ["Artifacts"], workspaceRoot: root
        ), "省略 path 的 grep 默认搜索整个工作区，必须拒绝")
        XCTAssertNoThrow(try AgentSubagentPathGuard.validate(
            toolName: "grep", argumentsJSON: #"{"pattern":"needle","path":"Artifacts"}"#,
            allowedPaths: ["Artifacts"], workspaceRoot: root
        ))
        XCTAssertNoThrow(try AgentSubagentPathGuard.validate(
            toolName: "search_literature", argumentsJSON: #"{"query":"x"}"#,
            allowedPaths: ["Artifacts"], workspaceRoot: root
        ), "非文件工具不受路径参数限制，仍由项目授权和研究审批约束")
    }

    func testLegacyResultDecodesWithoutStopReason() throws {
        let json = #"{"status":"budgetExceeded","summaryMarkdown":"部分观察","findings":[],"artifactPaths":[],"toolCallCount":2,"duration":1.5,"errorMessage":"预算"}"#
        let result = try JSONDecoder().decode(AgentSubagentResult.self, from: Data(json.utf8))
        XCTAssertNil(result.stopReason)
        XCTAssertEqual(result.status, .budgetExceeded)
        XCTAssertEqual(result.summaryMarkdown, "部分观察")
    }

    func testCostGateRequiresExplicitOrHighValueAndEnoughWork() {
        let trivial = AgentSubagentRequest(role: .fileExplorer, objective: "读一个文件")
        XCTAssertFalse(AgentSubagentCostGate.shouldStart(request: trivial, estimatedOutputTokens: 100, independentParallelWork: false, highValue: false))
        XCTAssertFalse(AgentSubagentCostGate.shouldStart(request: trivial, estimatedOutputTokens: 100, independentParallelWork: false, highValue: true))
        let parallel = AgentSubagentRequest(role: .fileExplorer, objective: "并行探索三个目录")
        XCTAssertTrue(AgentSubagentCostGate.shouldStart(request: parallel, estimatedOutputTokens: 100, independentParallelWork: true, highValue: false))
        let explicit = AgentSubagentRequest(role: .fileExplorer, objective: "读一个文件", explicitlyRequested: true)
        XCTAssertTrue(AgentSubagentCostGate.shouldStart(request: explicit, estimatedOutputTokens: 3_500, independentParallelWork: false, highValue: false))
    }
}
