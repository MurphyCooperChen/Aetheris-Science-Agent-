import XCTest
@testable import ResearchOS

final class AgentCommandTrustClassificationTests: XCTestCase {
    func testMetadataCommandsAreEligibleForSmartAutoExecution() {
        XCTAssertTrue(AgentCommandRunner.isAutomaticallySafeShellCommand("ls -la"))
        XCTAssertTrue(AgentCommandRunner.isAutomaticallySafeShellCommand("pwd"))
        XCTAssertTrue(AgentCommandRunner.isAutomaticallySafeShellCommand("git status --short"))
        XCTAssertTrue(AgentCommandRunner.isAutomaticallySafeShellCommand("git ls-files"))
        XCTAssertTrue(AgentCommandRunner.isAutomaticallySafeCommand(["find", "Sources", "-name", "*.swift"]))
    }

    func testContentReadsAreReadOnlyButNotAutomaticallySafe() {
        for command in ["cat notes/a.md", "grep -r keyword Sources", "git diff", "git show HEAD:a.md", "head -n 20 a.md"] {
            XCTAssertTrue(AgentCommandRunner.isReadOnlyShellCommand(command), command)
            XCTAssertFalse(AgentCommandRunner.isAutomaticallySafeShellCommand(command), command)
        }
    }

    func testShellControlExpansionAndOutputRedirectionAreNotReadOnly() {
        let commands = [
            "ls; rm -rf .",
            "ls | cat",
            "pwd && echo hacked",
            "echo $(pwd)",
            "cat `pwd`",
            "cat < .env",
            "echo secret > outputs/a.txt",
            "ls\nrm outputs/a.md",
            "git status --output=/tmp/out",
            "find . -delete",
        ]
        for command in commands {
            XCTAssertFalse(AgentCommandRunner.isReadOnlyShellCommand(command), command)
            XCTAssertFalse(AgentCommandRunner.isAutomaticallySafeShellCommand(command), command)
        }
    }

    func testAbsoluteAndTraversalPathsAreNotAutomaticallySafe() {
        XCTAssertFalse(AgentCommandRunner.isAutomaticallySafeCommand(["cat", "/etc/passwd"]))
        XCTAssertFalse(AgentCommandRunner.isAutomaticallySafeCommand(["ls", "~/Documents"]))
        XCTAssertFalse(AgentCommandRunner.isAutomaticallySafeCommand(["grep", "x", "../outside"]))
        XCTAssertFalse(AgentCommandRunner.isAutomaticallySafeCommand(["git", "status", "--git-dir=/outside/.git"]))
    }
}
