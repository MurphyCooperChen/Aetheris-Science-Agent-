import XCTest
@testable import ResearchOS

@MainActor
final class AgentWorkspaceToolsTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    private func makeWorkspace() throws -> (URL, WorkspaceStore, AgentWorkspaceTools) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-tools-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let store = WorkspaceStore(storageDirectory: root)
        store.writeGate = WorkspaceWriteGate()
        let tools = AgentWorkspaceTools(rootURL: root, writeGate: store.writeGate)
        return (root, store, tools)
    }

    func testReadListGlobGrepAndLineLimits() throws {
        let (root, _, tools) = try makeWorkspace()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try "alpha\nneedle beta\ngamma\n".write(to: root.appendingPathComponent("notes/a.txt"), atomically: true, encoding: .utf8)
        try "needle in csv\n".write(to: root.appendingPathComponent("notes/b.csv"), atomically: true, encoding: .utf8)

        let listing = try tools.listDirectory(arguments: ["path": "notes"])
        XCTAssertTrue(listing.contains("a.txt"))
        let read = try tools.readFile(arguments: ["path": "notes/a.txt", "start_line": 2, "max_lines": 1])
        XCTAssertTrue(read.contains("needle beta"), read)
        XCTAssertTrue(read.components(separatedBy: "\n").contains { $0.hasSuffix("\tneedle beta") }, read)
        let glob = try tools.glob(arguments: ["pattern": "*.txt", "path": "notes"])
        XCTAssertEqual(glob, "a.txt")
        let grep = try tools.grep(arguments: ["pattern": "needle", "path": "notes", "glob": "*.txt"])
        XCTAssertTrue(grep.contains("notes/a.txt:2:"))
        XCTAssertFalse(grep.contains("b.csv"))
    }

    func testSearchResultCapLargeFileAndOutOfRangeAreDistinguishable() throws {
        let (root, _, tools) = try makeWorkspace()
        let many = root.appendingPathComponent("many", isDirectory: true)
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for index in 0..<55 {
            try "needle \(index)\n".write(
                to: many.appendingPathComponent("match-\(index).txt"),
                atomically: true, encoding: .utf8
            )
        }

        let glob = try tools.glob(arguments: ["pattern": "*.txt", "path": "many"])
        let globLines = glob.components(separatedBy: "\n").filter { $0.hasSuffix(".txt") }
        XCTAssertEqual(globLines.count, 50)
        XCTAssertTrue(glob.contains("50"))
        XCTAssertTrue(glob.contains("上限") || glob.contains("可能还有更多"))
        let allNames = (0..<55).map { "match-\($0).txt" }
        XCTAssertTrue(allNames.contains { !glob.contains($0) }, "达到上限时必须至少省略一个匹配文件")

        let grep = try tools.grep(arguments: ["pattern": "needle", "path": "many", "glob": "*.txt"])
        let grepMatches = grep.components(separatedBy: "\n").filter { $0.contains(":1:") }
        XCTAssertEqual(grepMatches.count, 50)
        XCTAssertTrue(grep.contains("50"))
        XCTAssertTrue(grep.contains("截断") || grep.contains("上限"))

        let large = root.appendingPathComponent("large.txt")
        try (0..<2_500).map { "line \($0)" }.joined(separator: "\n")
            .write(to: large, atomically: true, encoding: .utf8)
        let window = try tools.readFile(arguments: ["path": "large.txt", "start_line": 1, "max_lines": 200])
        XCTAssertTrue(window.contains("共 2500 行"))
        XCTAssertTrue(window.contains("第 1–200 行"))
        let outOfRange = try tools.readFile(arguments: ["path": "large.txt", "start_line": 9_999, "max_lines": 20])
        XCTAssertTrue(outOfRange.contains("[超出范围]"))
        XCTAssertTrue(outOfRange.contains("共 2500 行"))
        XCTAssertFalse(outOfRange.contains("[空结果]"))

        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let emptyResult = try tools.listDirectory(arguments: ["path": "empty"])
        XCTAssertTrue(emptyResult.contains("空目录"))
        let emptySearch = try tools.glob(arguments: ["pattern": "*.none", "path": "empty"])
        XCTAssertTrue(emptySearch.contains("[空结果]"))
        XCTAssertFalse(emptySearch.contains("[超出范围]"))

        let oversized = root.appendingPathComponent("oversized.txt")
        try Data(repeating: 0x61, count: 600_000).write(to: oversized)
        let byteLimit = try tools.readFile(arguments: ["path": "oversized.txt"])
        XCTAssertTrue(byteLimit.contains("超过单次文本读取上限"))
        XCTAssertFalse(byteLimit.contains("aaaa"), "超大文件不得把正文返回模型")
    }

    func testPathTraversalAbsoluteAndSymlinkEscapeAreRejected() throws {
        let (root, _, tools) = try makeWorkspace()
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }

        XCTAssertThrowsError(try tools.readFile(arguments: ["path": "../outside"]))
        XCTAssertThrowsError(try tools.readFile(arguments: ["path": outside.path]))
        XCTAssertThrowsError(try tools.proposeWrite(path: "../escape", content: "x", callID: "c1"))

        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try tools.readFile(arguments: ["path": "link"]))
        XCTAssertThrowsError(try tools.proposeWrite(path: "link/new.txt", content: "x", callID: "c2"))
    }

    func testInternalStoresAndResourceDirectoriesAreReserved() throws {
        let (_, _, tools) = try makeWorkspace()
        for path in ["agent-workspace.json", "workspace.json", "papers.json", "missions.json", ".labcrew/state", "Missions/x/a.py", "Papers/id/manuscript.docx"] {
            XCTAssertThrowsError(try tools.proposeWrite(path: path, content: "{}", callID: "call"), path)
        }
    }

    func testWriteProposalDoesNotWriteUntilApprovedCommit() throws {
        let (root, _, tools) = try makeWorkspace()
        let target = root.appendingPathComponent("draft.md")
        let proposal = try tools.proposeWrite(path: "draft.md", content: "# Hello\n", callID: "call-1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "proposal 本身不得落盘")
        guard case .fileChange(let change) = proposal.kind else { return XCTFail("应为文件变更") }
        XCTAssertEqual(change.operation, .create)
        XCTAssertTrue(change.unifiedDiff.contains("+# Hello"))

        _ = try tools.commit(change, approvalID: UUID())
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "# Hello\n")
    }

    func testApprovedOverwriteDetectsExternalChangeAndDoesNotClobber() throws {
        let (root, _, tools) = try makeWorkspace()
        let target = root.appendingPathComponent("code.py")
        try "print('old')\n".write(to: target, atomically: true, encoding: .utf8)
        let proposal = try tools.proposeWrite(path: "code.py", content: "print('new')\n", callID: "call")
        try "print('external')\n".write(to: target, atomically: true, encoding: .utf8)
        guard case .fileChange(let change) = proposal.kind else { return XCTFail() }
        XCTAssertThrowsError(try tools.commit(change, approvalID: UUID()))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "print('external')\n")
    }

    func testPatchAppliesExactContextAndRejectsMismatch() throws {
        let original = "one\ntwo\nthree\n"
        let patch = """
        --- a/a.txt
        +++ b/a.txt
        @@
         one
        -two
        +TWO
         three
        """
        let updated = try UnifiedPatchApplier.apply(patch, to: original, path: "a.txt")
        XCTAssertEqual(updated, "one\nTWO\nthree\n")
        XCTAssertThrowsError(try UnifiedPatchApplier.apply(patch, to: "one\nchanged\nthree\n", path: "a.txt"))
    }

    func testDeleteProposalAndCommitRemovesOnlyTextFile() throws {
        let (root, _, tools) = try makeWorkspace()
        let target = root.appendingPathComponent("remove.txt")
        try "bye".write(to: target, atomically: true, encoding: .utf8)
        let proposal = try tools.proposeDelete(path: "remove.txt", callID: "call")
        XCTAssertTrue(proposal.dangerous)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        guard case .fileChange(let change) = proposal.kind else { return XCTFail() }
        _ = try tools.commit(change, approvalID: UUID())
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testSuspendedWriteGateBlocksCommit() throws {
        let (_, store, tools) = try makeWorkspace()
        let proposal = try tools.proposeWrite(path: "a.txt", content: "a", callID: "c")
        store.writeGate?.suspend()
        guard case .fileChange(let change) = proposal.kind else { return XCTFail() }
        XCTAssertThrowsError(try tools.commit(change, approvalID: UUID()))
    }

    func testCommandValidationRejectsShellArbitraryAndNetworkGit() {
        XCTAssertThrowsError(try AgentCommandRunner.validate(command: ["/bin/zsh", "-c", "echo hi"]))
        XCTAssertThrowsError(try AgentCommandRunner.validate(command: ["/usr/bin/sudo", "ls"]))
        XCTAssertThrowsError(try AgentCommandRunner.validate(command: ["/usr/bin/git", "push"]))
        XCTAssertNoThrow(try AgentCommandRunner.validate(command: ["/usr/bin/git", "diff", "--", "."]))
        XCTAssertNoThrow(try AgentCommandRunner.validate(command: ["/bin/ls", "-la"]))
        XCTAssertNoThrow(try AgentCommandRunner.validate(command: ["/usr/bin/find", ".", "-name", "*.swift"]))
        for forbidden in [
            ["find", ".", "-exec", "rm", "{}", ";"],
            ["/usr/bin/find", ".", "-delete"],
            ["/usr/bin/find", ".", "-fprint", "/tmp/find-output"],
            ["/usr/bin/find", ".", "-ok", "cat", "{}", ";"],
            ["/usr/bin/git", "diff", "--ext-diff"],
            ["/usr/bin/git", "show", "--textconv", "HEAD:file"],
            ["/usr/bin/git", "log", "--output=/tmp/git-output"],
            ["/usr/bin/git", "status", "--output=/tmp/git-output"],
        ] {
            XCTAssertThrowsError(try AgentCommandRunner.validate(command: forbidden), forbidden.joined(separator: " "))
        }
    }

    func testExecRunsWhitelistedCommandAndReturnsExitCode() async throws {
        let (root, _, _) = try makeWorkspace()
        let result = try await AgentCommandRunner.run(command: ["/bin/echo", "aetheris-ok"], root: root, timeout: 10)
        XCTAssertEqual(result.exitCode, 0, "command stderr: \(result.stderr)")
        XCTAssertTrue(result.stdout.contains("aetheris-ok"), "command stdout: \(result.stdout)")
        XCTAssertFalse(result.timedOut)
    }
}
