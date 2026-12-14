import AppKit
import WebKit
import XCTest
@testable import ResearchOS

@MainActor
final class MissionBrowserToolTests: XCTestCase {
    func testURLPolicyAllowsHTTPAndNormalizesBareHost() throws {
        let task = URL(fileURLWithPath: "/tmp/Missions/task", isDirectory: true)
        let cnki = try BrowserURLPolicy.normalize("https://www.cnki.net/", taskDirectory: task)
        XCTAssertEqual(cnki.host, "www.cnki.net")
        XCTAssertEqual(try BrowserURLPolicy.normalize("www.cnki.net", taskDirectory: task).scheme, "https")
        XCTAssertEqual(try BrowserURLPolicy.normalize("http://example.com/search?q=a", taskDirectory: task).query, "q=a")
    }

    func testURLPolicyRejectsScriptCredentialsAndExternalFiles() throws {
        let task = try makeTaskDirectory()
        defer { try? FileManager.default.removeItem(at: task) }

        XCTAssertThrowsError(try BrowserURLPolicy.normalize("javascript:document.cookie", taskDirectory: task)) { error in
            XCTAssertEqual(error as? BrowserURLPolicyError, .unsupportedScheme("javascript"))
        }
        XCTAssertThrowsError(try BrowserURLPolicy.normalize("data:text/html,hello", taskDirectory: task))
        XCTAssertThrowsError(try BrowserURLPolicy.normalize("file:///etc/passwd", taskDirectory: task)) { error in
            XCTAssertEqual(error as? BrowserURLPolicyError, .fileOutsideTaskDirectory)
        }
        XCTAssertThrowsError(try BrowserURLPolicy.normalize("https://user:secret@example.com", taskDirectory: task))
        XCTAssertThrowsError(try BrowserURLPolicy.normalize("https://example.com/\njavascript:alert(1)", taskDirectory: task))
    }

    func testURLPolicyAllowsOnlyTaskFileTreeAndResolvesSymlinkEscape() throws {
        let task = try makeTaskDirectory()
        defer { try? FileManager.default.removeItem(at: task) }
        let index = task.appendingPathComponent("web/index.html")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<html></html>".utf8).write(to: index)

        let allowed = try BrowserURLPolicy.normalize(index.absoluteString, taskDirectory: task)
        XCTAssertEqual(allowed, index.standardizedFileURL)

        let absolutePath = try BrowserURLPolicy.normalize(index.path, taskDirectory: task)
        XCTAssertTrue(absolutePath.isFileURL)
        XCTAssertEqual(absolutePath, index.standardizedFileURL)
        XCTAssertThrowsError(try BrowserURLPolicy.normalize("/etc/passwd", taskDirectory: task)) { error in
            XCTAssertEqual(error as? BrowserURLPolicyError, .fileOutsideTaskDirectory)
        }

        let outside = task.deletingLastPathComponent().appendingPathComponent("outside-secret.html")
        try Data("secret".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = task.appendingPathComponent("web/escape.html")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertFalse(BrowserURLPolicy.isFileURL(link, within: task))
        XCTAssertThrowsError(try BrowserURLPolicy.validate(link, taskDirectory: task))
    }

    func testPrivateAndReservedAddressClassification() throws {
        let cases: [(String, BrowserAddressCategory)] = [
            ("127.0.0.1", .loopback),
            ("127.1", .loopback),
            ("10.20.30.40", .privateNetwork),
            ("172.15.0.1", .publicInternet),
            ("172.16.0.1", .privateNetwork),
            ("172.31.255.255", .privateNetwork),
            ("172.32.0.1", .publicInternet),
            ("192.168.1.20", .privateNetwork),
            ("169.254.10.20", .linkLocal),
            ("169.254.169.254", .metadata),
            ("0.0.0.0", .unspecified),
            ("100.100.100.200", .reserved),
            ("192.0.2.10", .reserved),
            ("224.0.0.1", .reserved),
            ("localhost", .loopback),
            ("printer.local", .linkLocal),
            ("metadata.google.internal", .metadata),
            ("8.8.8.8", .publicInternet),
            ("example.com", .hostnameWithoutIPLiteral),
            ("[::1]", .loopback),
            ("[fc00::1]", .uniqueLocal),
            ("[fd12:3456::1]", .uniqueLocal),
            ("[fe80::1]", .linkLocal),
            ("[::ffff:127.0.0.1]", .loopback),
            ("[::ffff:192.168.1.4]", .privateNetwork),
            ("[2001:db8::1]", .reserved),
            ("[2606:4700:4700::1111]", .publicInternet),
        ]
        for (host, expected) in cases {
            XCTAssertEqual(
                BrowserURLPolicy.addressClass(forHost: host),
                expected,
                "host=\(host)"
            )
        }
        let mapped = try XCTUnwrap(BrowserURLPolicy.browserIPInfo(forHost: "::ffff:10.0.0.1"))
        XCTAssertTrue(mapped.isIPv4Mapped)
        XCTAssertEqual(mapped.category, .privateNetwork)
    }

    func testNavigationExceptionIsScopedAndExpires() throws {
        let target = try XCTUnwrap(URL(string: "http://127.0.0.1:8765/api"))
        let otherPort = try XCTUnwrap(URL(string: "http://127.0.0.1:9999/api"))
        let source = try XCTUnwrap(BrowserSiteOrigin(url: URL(string: "https://example.com")!))
        let otherSource = try XCTUnwrap(BrowserSiteOrigin(url: URL(string: "https://other.example")!))
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var policy = NavigationNetworkPolicy(now: { now })

        XCTAssertThrowsError(try policy.validate(target, sourceOrigin: source, isMainFrame: false))
        let id = try policy.authorize(target: target, sourceOrigin: source, duration: 30)
        XCTAssertTrue(policy.allows(target, sourceOrigin: source, isMainFrame: false))
        XCTAssertFalse(policy.allows(target, sourceOrigin: otherSource, isMainFrame: false))
        XCTAssertFalse(policy.allows(otherPort, sourceOrigin: source, isMainFrame: false))
        XCTAssertFalse(policy.allows(
            try XCTUnwrap(URL(string: "http://10.0.0.8:8765/")),
            sourceOrigin: source,
            isMainFrame: false
        ))

        now = now.addingTimeInterval(31)
        XCTAssertThrowsError(try policy.validate(target, sourceOrigin: source, isMainFrame: false))
        now = now.addingTimeInterval(-31)
        policy.revoke(id: id)
        XCTAssertThrowsError(try policy.validate(target, sourceOrigin: source, isMainFrame: false))

        XCTAssertThrowsError(try policy.authorize(target: target, duration: 0))
        XCTAssertThrowsError(try policy.authorize(target: target, duration: 901))
        policy.revokeAll()
        XCTAssertTrue(policy.activeExceptions.isEmpty)
        XCTAssertTrue(policy.allows(URL(string: "https://example.org/")!))
    }

    func testFileURLRejectsEncodedTraversalPrefixConfusionAndRemoteHosts() throws {
        let parent = try makeTaskDirectory()
        let task = parent.appendingPathComponent("task", isDirectory: true)
        let sibling = parent.appendingPathComponent("task-secret", isDirectory: true)
        try FileManager.default.createDirectory(at: task, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let secret = sibling.appendingPathComponent("secret.html")
        try Data("secret".utf8).write(to: secret)

        let attacks = [
            "file://\(task.path)/../task-secret/secret.html",
            "file://\(task.path)/%2e%2e/task-secret/secret.html",
            "file://\(task.path)/..%2ftask-secret/secret.html",
            "file://remote-host\(task.path)/index.html",
            "file://\(sibling.path)/secret.html",
        ]
        for raw in attacks {
            XCTAssertThrowsError(
                try BrowserURLPolicy.normalize(raw, taskDirectory: task),
                "url=\(raw)"
            )
        }
        XCTAssertFalse(BrowserURLPolicy.isFileURL(secret, within: task))
    }

    func testWebOriginCannotNavigateToLocalFileButLocalSubresourcesRemainAllowed() throws {
        let task = try makeTaskDirectory()
        defer { try? FileManager.default.removeItem(at: task) }
        let page = MissionBrowserController()
        page.updateTaskDirectory(task)
        let web = try XCTUnwrap(BrowserSiteOrigin(url: URL(string: "https://example.com")!))
        let local = BrowserSiteOrigin(scheme: "file", host: "", port: 0)

        XCTAssertThrowsError(try page.validateNavigationTarget(
            URL(string: "file:///etc/passwd")!,
            sourceOrigin: web,
            isMainFrame: true,
            webInitiated: true
        ))
        let localURL = task.appendingPathComponent("web/app.js")
        XCTAssertNoThrow(try page.validateNavigationTarget(
            localURL,
            sourceOrigin: local,
            isMainFrame: false,
            webInitiated: true
        ))
        XCTAssertThrowsError(try page.validateNavigationTarget(
            URL(string: "http://127.0.0.1:8765/")!,
            sourceOrigin: web,
            isMainFrame: false,
            webInitiated: true
        ))
    }

    func testPrivateNetworkContentRulesAreBoundedAndValidJSON() throws {
        let source = try XCTUnwrap(BrowserSiteOrigin(url: URL(string: "https://example.com")!))
        var policy = NavigationNetworkPolicy()
        let id = try policy.authorize(
            target: URL(string: "http://127.0.0.1:8765/")!,
            sourceOrigin: source,
            duration: 30
        )
        let data = try Data(BrowserPrivateNetworkContentRules.json(exceptions: policy.activeExceptions).utf8)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(rules.isEmpty)
        XCTAssertTrue(rules.contains { ($0["action"] as? [String: Any])?["type"] as? String == "block" })
        XCTAssertTrue(rules.contains { ($0["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules" })
        policy.revoke(id: id)
    }

    func testBrowserToolProtocolIsBoundedAndHasNoArbitraryJavaScriptTool() throws {
        let names = Set(BrowserAgentTools.definitions.map(\.name))
        XCTAssertEqual(names, BrowserAgentTools.names)
        XCTAssertFalse(names.contains("browser_execute_javascript"))
        XCTAssertFalse(names.contains("browser_cookies"))
        for definition in BrowserAgentTools.definitions {
            XCTAssertFalse(definition.description.isEmpty)
            let data = try XCTUnwrap(definition.parametersJSON.data(using: .utf8))
            let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        }
    }

    func testBrowserArgumentsRequireSnapshotRefAndBoundedInput() throws {
        let args = try BrowserAgentTools.arguments(from: #"{"ref":12,"text":"阿司匹林","submit":true}"#)
        XCTAssertEqual(try BrowserAgentTools.ref(args), 12)
        XCTAssertEqual(try BrowserAgentTools.text(args), "阿司匹林")
        XCTAssertThrowsError(try BrowserAgentTools.ref([:]))
        XCTAssertThrowsError(try BrowserAgentTools.ref(["ref": 0]))
        XCTAssertThrowsError(try BrowserAgentTools.text(["text": ""]))
        XCTAssertThrowsError(try BrowserAgentTools.text(["text": String(repeating: "x", count: 1_001)]))
    }

    func testManualBrowserNavigationRejectionDoesNotLoadOrHang() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: nil, title: "浏览器拒绝测试"))
        let client = BrowserScriptedModelClient(turns: [
            ModelTurn(text: "准备打开知网", toolCalls: [
                ModelWireToolCall(id: "browser-nav-1", name: "browser_navigate", argumentsJSON: #"{"url":"https://www.cnki.net/"}"#)
            ]),
            ModelTurn(text: "用户未允许，因此没有打开网页。", toolCalls: [])
        ])

        runtime.send(
            prompt: "打开知网",
            conversation: conversation,
            context: AgentContext(),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )
        try await waitUntil { !runtime.browserController.pendingApprovals.isEmpty }
        let request = try XCTUnwrap(runtime.browserController.pendingApprovals.first)
        XCTAssertTrue(client.offeredTools.contains("browser_navigate"))
        XCTAssertNil(runtime.pendingApproval)
        XCTAssertNil(runtime.browserController.currentURL)

        NotificationCenter.default.post(
            name: .researchOSResolveBrowserApproval,
            object: nil,
            userInfo: ["approvalID": request.id, "approved": false]
        )
        try await waitUntil { !runtime.isRunning }
        XCTAssertNil(runtime.errorMessage)
        XCTAssertNil(runtime.browserController.currentURL)
        XCTAssertNil(runtime.state(for: conversation.id)?.pendingApproval)
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == conversation.id })
        let toolMessage = try XCTUnwrap(saved.messages.first { $0.role == .tool && $0.toolCallID == "browser-nav-1" })
        XCTAssertTrue(toolMessage.content.contains("用户拒绝"))
        let assistantMessage = try XCTUnwrap(saved.messages.first { $0.toolCalls.contains { $0.id == "browser-nav-1" } })
        XCTAssertEqual(assistantMessage.toolCalls.first?.status, .rejected)
    }

    func testFailedNavigationRestoresCommittedAddressInsteadOfStaleTarget() async throws {
        let task = try makeTaskDirectory()
        let webDirectory = task.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: webDirectory, withIntermediateDirectories: true)
        let index = webDirectory.appendingPathComponent("index.html")
        try Data("<html><head><meta charset=\"utf-8\"><title>Mission Home</title></head><body>ready</body></html>".utf8).write(to: index)
        defer { try? FileManager.default.removeItem(at: task) }

        let controller = MissionBrowserController()
        controller.updateTaskDirectory(task)
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 500, height: 400), configuration: configuration)
        controller.attach(webView)
        try await waitUntil(timeout: 8) { controller.pageTitle == "Mission Home" && !webView.isLoading }

        let missing = task.appendingPathComponent("missing.html")
        try controller.navigate(to: missing.path)
        try await waitUntil(timeout: 8) { controller.lastError != nil && !controller.isLoading }

        XCTAssertEqual(controller.currentURL, index)
        XCTAssertEqual(controller.addressText, index.path)
        XCTAssertEqual(controller.domain, "本地研究网站")
    }

    func testLocalPageSnapshotTypeClickAndPasswordGuard() async throws {
        let task = try makeTaskDirectory()
        defer { try? FileManager.default.removeItem(at: task) }
        let webDirectory = task.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: webDirectory, withIntermediateDirectories: true)
        let index = webDirectory.appendingPathComponent("index.html")
        try """
        <!doctype html><html><head><meta charset="utf-8"><title>本地浏览器测试</title></head><body>
        <h1>研究检索夹具</h1>
        <input id="query" placeholder="搜索关键词">
        <button id="search" onclick="document.getElementById('result').innerText='已点击：'+document.getElementById('query').value">搜索</button>
        <input id="secret" type="password" placeholder="密码">
        <div id="result">等待操作</div>
        </body></html>
        """.write(to: index, atomically: true, encoding: .utf8)

        let controller = MissionBrowserController()
        controller.updateTaskDirectory(task)
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        controller.attach(webView)
        try controller.navigate(to: index.absoluteString)
        let deadline = Date().addingTimeInterval(5)
        while webView.isLoading && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)

        let snapshot = try await controller.snapshotForAgent()
        XCTAssertTrue(snapshot.contains("本地浏览器测试"), snapshot)
        XCTAssertTrue(snapshot.contains("研究检索夹具"), snapshot)
        XCTAssertTrue(snapshot.contains("搜索关键词"), snapshot)
        let passwordInfo = try await controller.inspectElement(3)
        XCTAssertTrue(passwordInfo.isPassword)
        do {
            _ = try await controller.type(ref: 3, text: "不应输入", submit: false)
            XCTFail("密码框不应允许输入")
        } catch let error as BrowserToolError {
            guard case .passwordField = error else { return XCTFail("Unexpected error: \(error)") }
        }

        _ = try await controller.snapshotForAgent()
        _ = try await controller.type(ref: 1, text: "阿司匹林", submit: false)
        _ = try await controller.snapshotForAgent()
        _ = try await controller.click(ref: 2)
        let result = try await controller.snapshotForAgent()
        XCTAssertTrue(result.contains("已点击：阿司匹林"), result)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition())
    }

    private func makeTaskDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@MainActor
private final class BrowserScriptedModelClient: AgentModelClient {
    let turns: [ModelTurn]
    private(set) var offeredTools: Set<String> = []
    private var requestCount = 0

    init(turns: [ModelTurn]) {
        self.turns = turns
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        offeredTools.formUnion(tools.map(\.name))
        let turn = turns[min(requestCount, turns.count - 1)]
        requestCount += 1
        if !turn.text.isEmpty { onText(turn.text) }
        return turn
    }
}
