import XCTest
@testable import ResearchOS

final class AgentPermissionPolicyTests: XCTestCase {
    func testDefaultsAllowReadsButAskWriteExecAndDenyMCP() {
        var settings = AgentPermissionSettings()
        XCTAssertEqual(decision(.readFile, "notes/a.md", settings), .allowWithoutPrompt)
        XCTAssertEqual(decision(.writeFile, "notes/a.md", settings), .ask)
        XCTAssertEqual(decision(.executeCommand, "/bin/ls", settings), .ask)
        XCTAssertEqual(decision(.browser, "https://www.cnki.net/", settings), .ask)
        XCTAssertTrue(decision(.browser, "https://example.com", settings).isDenied)
        XCTAssertTrue(decision(.mcp, "tool", settings).isDenied)
    }

    func testExplicitDenyWinsAndGlobalFileScopeIsRejected() {
        var settings = AgentPermissionSettings()
        AgentPermissionEngine.updateRule(capability: .writeFile, scope: .workspace, path: "", decision: .allow, settings: &settings)
        AgentPermissionEngine.updateRule(capability: .writeFile, scope: .subdirectory, path: "Datasets", decision: .deny, settings: &settings)
        XCTAssertTrue(decision(.writeFile, "Datasets/raw.csv", settings).isDenied)
        XCTAssertEqual(decision(.writeFile, "outputs/a.md", settings), .ask) // mandatory approval despite allow
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .global, path: "", decision: .allow, settings: &settings)
        XCTAssertTrue(decision(.readFile, "/etc/passwd", settings).isDenied)
    }

    func testSubdirectoryMatchingRejectsTraversalAndSiblingPrefix() {
        var settings = AgentPermissionSettings()
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "outputs", decision: .allow, settings: &settings)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .workspace, path: "", decision: .deny, settings: &settings)
        XCTAssertEqual(decision(.readFile, "outputs/report.md", settings), .allowWithoutPrompt)
        XCTAssertTrue(decision(.readFile, "outputs-evil/secret.md", settings).isDenied)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "../etc", decision: .allow, settings: &settings)
        XCTAssertTrue(settings.rules.contains { $0.path == "__invalid__" })
    }

    func testLongestMatchingSubdirectoryAndSameScopeDenyWin() {
        var settings = AgentPermissionSettings()
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .workspace, path: "", decision: .deny, settings: &settings)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "outputs", decision: .allow, settings: &settings)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "outputs/public", decision: .allow, settings: &settings)
        XCTAssertEqual(decision(.readFile, "outputs/public/report.md", settings), .allowWithoutPrompt)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "outputs/public", decision: .deny, settings: &settings)
        XCTAssertTrue(decision(.readFile, "outputs/public/report.md", settings).isDenied)
        XCTAssertEqual(decision(.readFile, "outputs/private.md", settings), .allowWithoutPrompt)

        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "outputs", decision: .deny, settings: &settings)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .subdirectory, path: "outputs", decision: .allow, settings: &settings)
        XCTAssertEqual(decision(.readFile, "outputs/other.md", settings), .allowWithoutPrompt)
        XCTAssertEqual(settings.rules.filter { $0.capability == .readFile && $0.path == "outputs" }.count, 1)
        settings.rules.append(AgentPermissionRule(capability: .readFile, scope: .subdirectory, path: "outputs", decision: .deny))
        XCTAssertTrue(decision(.readFile, "outputs/other.md", settings).isDenied, "duplicate legacy rules at the same path must fail closed with deny priority")
    }

    func testCommandScopeUsesWorkingDirectoryRatherThanExecutablePath() {
        var settings = AgentPermissionSettings()
        let root = AgentPermissionRequest(capability: .executeCommand, target: "/bin/ls -la", scopePath: ".")
        XCTAssertEqual(AgentPermissionEngine.decision(for: root, settings: settings), .ask)
        AgentPermissionEngine.updateRule(capability: .executeCommand, scope: .subdirectory, path: "outputs", decision: .deny, settings: &settings)
        let denied = AgentPermissionRequest(capability: .executeCommand, target: "/bin/ls -la", scopePath: "outputs")
        XCTAssertTrue(AgentPermissionEngine.decision(for: denied, settings: settings).isDenied)
        let allowed = AgentPermissionRequest(capability: .executeCommand, target: "/bin/ls -la", scopePath: "Datasets")
        XCTAssertEqual(AgentPermissionEngine.decision(for: allowed, settings: settings), .ask)
    }

    func testResearchServiceScopeDoesNotAuthorizeArbitraryWebsites() {
        var settings = AgentPermissionSettings()
        let crossref = AgentPermissionRequest(
            capability: .networkOutbound, target: "api.crossref.org: query",
            scopePath: "https://api.crossref.org/works", containsOutboundData: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: crossref, settings: settings), .ask)
        let other = AgentPermissionRequest(
            capability: .networkOutbound, target: "https://example.com",
            scopePath: "https://example.com"
        )
        XCTAssertTrue(AgentPermissionEngine.decision(for: other, settings: settings).isDenied)
        AgentPermissionEngine.updateRule(capability: .networkOutbound, scope: .global, path: "", decision: .ask, settings: &settings)
        XCTAssertEqual(AgentPermissionEngine.decision(for: other, settings: settings), .ask)

        let cnki = AgentPermissionRequest(
            capability: .browser, target: "https://www.cnki.net/",
            scopePath: "https://www.cnki.net/"
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: cnki, settings: settings), .ask)
        let arbitrary = AgentPermissionRequest(
            capability: .browser, target: "https://example.org",
            scopePath: "https://example.org"
        )
        XCTAssertTrue(AgentPermissionEngine.decision(for: arbitrary, settings: settings).isDenied)
    }

    func testBrowserPassiveObservationAndFileURLScopes() {
        var settings = AgentPermissionSettings()
        let snapshot = AgentPermissionRequest(
            capability: .browser, target: "https://www.cnki.net/",
            scopePath: "https://www.cnki.net/", isPassiveObservation: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: snapshot, settings: settings), .allowWithoutPrompt)
        let click = AgentPermissionRequest(
            capability: .browser, target: "https://www.cnki.net/",
            scopePath: "https://www.cnki.net/"
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: click, settings: settings), .ask)
        let blank = AgentPermissionRequest(
            capability: .browser, target: "about:blank", scopePath: "about:blank", isPassiveObservation: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: blank, settings: settings), .allowWithoutPrompt)
        let localFile = AgentPermissionRequest(
            capability: .browser, target: "file:///tmp/task/web/index.html",
            scopePath: "file:///tmp/task/web/index.html", isPassiveObservation: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: localFile, settings: settings), .allowWithoutPrompt)
        AgentPermissionEngine.updateRule(capability: .browser, scope: .workspace, path: "", decision: .deny, settings: &settings)
        XCTAssertTrue(AgentPermissionEngine.decision(for: localFile, settings: settings).isDenied)
    }

    func testDangerousOperationNeedsSecondConfirmationRegardlessOfMatrix() {
        var settings = AgentPermissionSettings()
        AgentPermissionEngine.updateRule(capability: .writeFile, scope: .workspace, path: "", decision: .allow, settings: &settings)
        let request = AgentPermissionRequest(capability: .writeFile, target: "a.md", isDestructive: true)
        let effect = AgentPermissionEngine.decision(for: request, settings: settings)
        XCTAssertEqual(effect, .ask)
        XCTAssertTrue(AgentPermissionEngine.requiresSecondConfirmation(request))
        let outbound = AgentPermissionRequest(capability: .networkOutbound, target: "api", containsOutboundData: true)
        XCTAssertTrue(AgentPermissionEngine.requiresSecondConfirmation(outbound))
    }

    func testAuditRecordsIDsAndCapsHistory() {
        var settings = AgentPermissionSettings()
        let conversation = UUID(), call = "call-1", approval = UUID()
        let request = AgentPermissionRequest(capability: .writeFile, target: "a.md", conversationID: conversation, toolCallID: call)
        for _ in 0...1_005 {
            AgentPermissionEngine.record(.ask, request: request, approvalID: approval, reason: "测试", settings: &settings)
        }
        XCTAssertEqual(settings.auditEvents.count, 1_000)
        XCTAssertEqual(settings.auditEvents.last?.conversationID, conversation)
        XCTAssertEqual(settings.auditEvents.last?.toolCallID, call)
        XCTAssertEqual(settings.auditEvents.last?.approvalID, approval)
    }

    func testOldWorkspaceSettingsDecodeUsesPermissionDefaults() throws {
        let json = #"{"workspaceName":"旧工作区","interfaceVersion":3}"#
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.agentPermissions.rules.count, AgentCapability.allCases.count)
        XCTAssertTrue(decision(.mcp, "x", settings.agentPermissions).isDenied)
    }

    private func decision(_ capability: AgentCapability, _ target: String, _ settings: AgentPermissionSettings) -> AgentPermissionEffect {
        AgentPermissionEngine.decision(for: AgentPermissionRequest(capability: capability, target: target), settings: settings)
    }
}

private extension AgentPermissionEffect {
    var isDenied: Bool {
        if case .deny = self { return true }
        return false
    }
}
