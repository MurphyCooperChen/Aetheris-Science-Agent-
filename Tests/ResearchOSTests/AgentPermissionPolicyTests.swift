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
        XCTAssertEqual(decision(.writeFile, "outputs/a.md", settings), .allowWithoutPrompt) // explicit allow rule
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

    func testOldWorkspaceSettingsDecodeUsesManualTrustMode() throws {
        let json = #"{"workspaceName":"旧工作区","interfaceVersion":3}"#
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.agentPermissions.rules.count, AgentCapability.allCases.count)
        XCTAssertEqual(settings.agentPermissions.trustMode, .manual)
        XCTAssertTrue(decision(.mcp, "x", settings.agentPermissions).isDenied)

        let missingMode = #"{"rules":[],"auditEvents":[]}"#
        let decoded = try JSONDecoder().decode(AgentPermissionSettings.self, from: Data(missingMode.utf8))
        XCTAssertEqual(decoded.trustMode, .manual)
    }

    func testSmartModeAllowsOnlyNarrowSafeOperations() {
        let settings = AgentPermissionSettings(trustMode: .smart)
        let create = AgentPermissionRequest(capability: .writeFile, target: "outputs/new.md", scopePath: "outputs/new.md")
        XCTAssertEqual(AgentPermissionEngine.decision(for: create, settings: settings), .allowWithoutPrompt)

        let update = AgentPermissionRequest(capability: .writeFile, target: "outputs/a.md", modifiesExistingFile: true)
        XCTAssertEqual(AgentPermissionEngine.decision(for: update, settings: settings), .allowWithoutPrompt)

        let list = commandRequest("ls -la", safe: true)
        XCTAssertEqual(AgentPermissionEngine.decision(for: list, settings: settings), .allowWithoutPrompt)
        let cat = commandRequest("cat outputs/a.md", readOnly: true, safe: false)
        XCTAssertEqual(AgentPermissionEngine.decision(for: cat, settings: settings), .ask)

        let passive = AgentPermissionRequest(
            capability: .browser, target: "https://www.cnki.net/", scopePath: "https://www.cnki.net/",
            isPassiveObservation: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: passive, settings: settings), .allowWithoutPrompt)
        let outbound = AgentPermissionRequest(
            capability: .networkOutbound, target: "api.crossref.org: query",
            scopePath: "https://api.crossref.org/works", containsOutboundData: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: outbound, settings: settings), .ask)
    }

    func testStrictModeAndExplicitAllowStillKeepDangerousConfirmation() {
        let strict = AgentPermissionSettings(trustMode: .strict)
        let read = AgentPermissionRequest(capability: .readFile, target: "a.md")
        XCTAssertEqual(AgentPermissionEngine.decision(for: read, settings: strict), .ask)

        var allowed = AgentPermissionSettings(trustMode: .smart)
        AgentPermissionEngine.updateRule(capability: .writeFile, scope: .workspace, path: "", decision: .allow, settings: &allowed)
        let deletion = AgentPermissionRequest(capability: .writeFile, target: "a.md", isDestructive: true)
        XCTAssertEqual(AgentPermissionEngine.decision(for: deletion, settings: allowed), .ask)
        let bulk = AgentPermissionRequest(capability: .writeFile, target: "a.md", isBulkMutation: true)
        XCTAssertEqual(AgentPermissionEngine.decision(for: bulk, settings: allowed), .ask)
    }

    func testTaskGrantsAreScopedByConversationAndExactCommandOrHost() {
        let settings = AgentPermissionSettings(trustMode: .manual)
        let first = UUID(), second = UUID()
        let command = commandRequest("pwd", conversation: first, readOnly: true, safe: true)
        let commandGrant = AgentTaskPermissionGrant(conversationID: first, capability: .executeCommand, exactTarget: "pwd")
        XCTAssertEqual(AgentPermissionEngine.decision(for: command, settings: settings, taskGrants: [commandGrant]), .allowWithoutPrompt)
        let otherCommand = commandRequest("ls", conversation: first, readOnly: true, safe: true)
        XCTAssertEqual(AgentPermissionEngine.decision(for: otherCommand, settings: settings, taskGrants: [commandGrant]), .ask)
        let otherConversation = commandRequest("pwd", conversation: second, readOnly: true, safe: true)
        XCTAssertEqual(AgentPermissionEngine.decision(for: otherConversation, settings: settings, taskGrants: [commandGrant]), .ask)

        let browser = AgentPermissionRequest(
            capability: .browser, target: "https://example.org/path?q=1",
            scopePath: "https://example.org/path?q=1", conversationID: first,
            serviceTarget: "example.org"
        )
        let siteGrant = AgentTaskPermissionGrant(conversationID: first, capability: .browser, exactTarget: "example.org")
        XCTAssertTrue(AgentPermissionEngine.decision(for: browser, settings: settings, taskGrants: [siteGrant]).isDenied,
                      "a task grant cannot create an applicable rule for an arbitrary website")
        let global = AgentPermissionRule(capability: .browser, scope: .global, path: "example.org", decision: .ask)
        var siteSettings = settings
        siteSettings.rules.append(global)
        XCTAssertEqual(AgentPermissionEngine.decision(for: browser, settings: siteSettings, taskGrants: [siteGrant]), .allowWithoutPrompt)
    }

    func testRememberedCNKIHostOverridesBuiltInServiceDefault() {
        var settings = AgentPermissionSettings(trustMode: .manual)
        AgentPermissionEngine.updateRule(
            capability: .browser, scope: .global, path: "cnki.net",
            decision: .allow, settings: &settings
        )
        let request = AgentPermissionRequest(
            capability: .browser, target: "https://www.cnki.net/",
            scopePath: "https://www.cnki.net/"
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: request, settings: settings), .allowWithoutPrompt)
    }

    func testLargeWriteRequiresSecondConfirmation() {
        let lines = (0..<205).map { "+\($0)" }.joined(separator: "\n")
        let change = AgentFileChange(
            relativePath: "outputs/large.md", operation: .update,
            before: "old", after: String(repeating: "x", count: 10),
            unifiedDiff: lines, beforeSHA256: nil, afterSHA256: nil
        )
        let request = AgentPermissionRequest(
            capability: .writeFile, target: change.relativePath,
            isBulkMutation: AgentPermissionEngine.isLargeWrite(change)
        )
        XCTAssertTrue(AgentPermissionEngine.requiresSecondConfirmation(request))
        let settings = AgentPermissionSettings(trustMode: .smart)
        XCTAssertEqual(AgentPermissionEngine.decision(for: request, settings: settings), .ask)
    }

    func testSpecificWebsiteRuleWinsOverBroadWebsiteDeny() {
        var settings = AgentPermissionSettings(trustMode: .manual)
        settings.rules = [
            AgentPermissionRule(capability: .browser, scope: .global, path: "", decision: .deny),
            AgentPermissionRule(capability: .browser, scope: .global, path: "example.org", decision: .allow),
        ]
        let request = AgentPermissionRequest(
            capability: .browser, target: "https://docs.example.org/page",
            scopePath: "https://docs.example.org/page"
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: request, settings: settings), .allowWithoutPrompt)
    }

    func testProtectedFilesAndOutsideReferencesFailClosedEvenWithAllowOrGrant() {
        var settings = AgentPermissionSettings(trustMode: .smart)
        AgentPermissionEngine.updateRule(capability: .readFile, scope: .workspace, path: "", decision: .allow, settings: &settings)
        let secret = AgentPermissionRequest(capability: .readFile, target: ".env", scopePath: ".env")
        XCTAssertTrue(AgentPermissionEngine.decision(for: secret, settings: settings).isDenied)
        let git = commandRequest("git status", readOnly: true, safe: true)
        let gitSettings = settings
        _ = gitSettings
        let protectedCommand = AgentPermissionRequest(
            capability: .executeCommand, target: "cat .git/config", scopePath: ".",
            isReadOnlyCommand: true
        )
        XCTAssertTrue(AgentPermissionEngine.decision(for: protectedCommand, settings: settings).isDenied)
        let outside = AgentPermissionRequest(
            capability: .executeCommand, target: "cat /etc/passwd", scopePath: ".",
            isReadOnlyCommand: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: outside, settings: settings), .ask)
        let grant = AgentTaskPermissionGrant(conversationID: git.conversationID ?? UUID(), capability: .executeCommand, exactTarget: "cat /etc/passwd")
        let outsideWithConversation = AgentPermissionRequest(
            capability: .executeCommand, target: "cat /etc/passwd", scopePath: ".",
            conversationID: grant.conversationID, isReadOnlyCommand: true
        )
        XCTAssertEqual(AgentPermissionEngine.decision(for: outsideWithConversation, settings: settings, taskGrants: [grant]), .ask)
    }

    private func commandRequest(
        _ command: String,
        conversation: UUID? = nil,
        readOnly: Bool = false,
        safe: Bool = false
    ) -> AgentPermissionRequest {
        AgentPermissionRequest(
            capability: .executeCommand, target: command, scopePath: ".",
            conversationID: conversation, isReadOnlyCommand: readOnly,
            isAutomaticallySafeCommand: safe
        )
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
