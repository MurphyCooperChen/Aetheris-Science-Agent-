import XCTest
@testable import ResearchOS

final class CopyGuardTests: XCTestCase {
    func testCleanUserFacingCopyHasNoViolations() {
        let text = """
        Text("任务已完成，报告已保存。")
        Text("当前不可用：请使用系统 App 打开。")
        let id = UUID()
        let key = "labCrewShowSettings"
        """
        XCTAssertTrue(CopyGuard.scan(text: text, file: "Fixture.swift").isEmpty)
    }

    func testPlantedEngineeringCopyFailsForEveryRule() {
        let text = """
        Text("该功能即将开放")
        Text("内部任务 550E8400-E29B-41D4-A716-446655440000")
        Text("文件位于 /Users/cooper/private/report.pdf")
        Text("LABCREW")
        """
        let violations = CopyGuard.scan(text: text, file: "Planted.swift")
        XCTAssertEqual(Set(violations.map(\.rule)), Set(CopyGuard.Rule.allCases))
        XCTAssertEqual(violations.count, 4)
        XCTAssertEqual(violations.first?.file, "Planted.swift")
        XCTAssertEqual(violations.first?.line, 1)
    }

    func testOnlyStringLiteralsAreScanned() {
        let text = """
        let path = "/tmp/ok"
        let id = "stable"
        // 即将开放 in a comment is not shipped UI copy.
        """
        XCTAssertTrue(CopyGuard.scan(text: text, file: "Code.swift").isEmpty)
    }

    func testOwnedNonAgentFilesAreClean() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ResearchOS")
        let paths = [
            "App/CodexSidebar.swift",
            "App/CodexConversationColumn.swift",
            "App/MissionArtifactCards.swift",
            "App/MissionFeedbackCard.swift",
            "App/MissionStartConfirmation.swift",
            "App/InterruptSheet.swift",
            "App/InterruptConfirmation.swift",
            "App/GlobalSearchModel.swift",
            "App/GlobalSearchView.swift",
            "App/WorkspaceFileBrowserView.swift",
            "App/CapabilityRoadmapView.swift",
            "App/WorkspaceWelcomeView.swift",
            "Paper/PaperWorkspaceView.swift",
            "Mission/MissionRunner.swift",
            "Workflow/WorkflowValidator.swift"
        ]
        var violations: [CopyGuard.Violation] = []
        for relative in paths {
            let url = root.appendingPathComponent(relative)
            let text = try String(contentsOf: url, encoding: .utf8)
            violations.append(contentsOf: CopyGuard.scan(text: text, file: relative))
        }
        // CopyGuard itself contains the forbidden words as detector data.
        violations.removeAll { $0.file.hasSuffix("CopyGuard.swift") }
        XCTAssertTrue(
            violations.isEmpty,
            violations.map { "\($0.file):\($0.line) [\($0.rule.rawValue)] \($0.text)" }.joined(separator: "\n")
        )
    }
}
