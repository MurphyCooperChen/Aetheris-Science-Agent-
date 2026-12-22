import AppKit
import Foundation
import Observation
import WebKit

struct BrowserApprovalRequest: Identifiable, Equatable {
    let id: UUID
    let conversationID: UUID
    let toolCallID: String
    let title: String
    let summary: String
    let destination: String?
    var requiresDangerousConfirmation = false
    /// Only ordinary Agent conversations offer task/workspace memory. Mission
    /// and Workflow browser gates keep their original one-shot semantics.
    var supportsRemembering = false
}

struct BrowserElementInfo: Equatable {
    let ref: Int
    let role: String
    let label: String
    let isPassword: Bool
}

struct BrowserInteractiveElement: Equatable {
    let ref: Int
    let role: String
    let label: String
    let href: String?
    let isPassword: Bool

    var renderedLine: String {
        var details = "[\(ref)] \(role)"
        if !label.isEmpty { details += "「\(label)」" }
        if isPassword { details += "（密码框：禁止 Agent 输入，请用户手动登录）" }
        if let href, !href.isEmpty { details += " → \(href)" }
        return details
    }
}

struct BrowserPageSnapshot: Equatable {
    let title: String
    let url: String
    let body: String
    let elements: [BrowserInteractiveElement]

    var renderedText: String {
        var lines: [String] = []
        lines.append("标题：\(title.isEmpty ? "（无标题）" : title)")
        lines.append("URL：\(url)")
        lines.append("正文摘录：\(body.isEmpty ? "（没有可读取的正文）" : body)")
        lines.append("可交互元素（后续 click/type 只能使用这里的最新编号）：")
        if elements.isEmpty {
            lines.append("（未发现可见的链接、输入框或按钮；可提示用户在浏览器中手动操作）")
        } else {
            lines += elements.map(\.renderedLine)
        }
        lines.append("不要尝试读取密码、Cookie 或登录凭据；登录、验证码和付费墙由用户手动处理。")
        return lines.joined(separator: "\n")
    }
}

enum BrowserToolError: LocalizedError {
    case noWebView
    case invalidArguments(String)
    case pageScript(String)
    case elementMissing(Int)
    case passwordField
    case navigationFailed(String)
    case busy

    var errorDescription: String? {
        switch self {
        case .noWebView:
            "浏览器视图尚未打开。请先切换到任务浏览器，再重试。"
        case .invalidArguments(let message):
            "浏览器工具参数无效：\(message)"
        case .pageScript(let message):
            "无法读取或操作当前网页：\(message)"
        case .elementMissing(let ref):
            "元素 [\(ref)] 已不存在或已变化，请重新 browser_snapshot 后使用新编号。"
        case .passwordField:
            "拒绝向密码框输入。请让用户在浏览器中手动登录；不要索取或记录密码。"
        case .navigationFailed(let message):
            "浏览器导航未完成：\(message)"
        case .busy:
            "另一个浏览器操作尚未完成，请等待其结束后重新 snapshot。"
        }
    }
}

@MainActor
@Observable
final class MissionBrowserController: NSObject {
    private(set) weak var webView: WKWebView?
    private(set) var currentURL: URL?
    private(set) var addressText = ""
    private(set) var pageTitle = ""
    private(set) var domain = ""
    private(set) var isLoading = false
    private(set) var loadingProgress = 0.0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var lastError: String?
    private(set) var pendingApprovals: [BrowserApprovalRequest] = []
    private(set) var resolvingApprovalIDs: Set<UUID> = []

    @ObservationIgnored private var panelTaskDirectory: URL?
    @ObservationIgnored private var agentOperationDirectory: URL?
    var taskDirectory: URL? { agentOperationDirectory ?? panelTaskDirectory }
    @ObservationIgnored private var missionID: UUID?
    @ObservationIgnored private var pendingNavigation: URL?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var snapshotGeneration = 0
    @ObservationIgnored private var activeSnapshotGeneration: Int?
    @ObservationIgnored private var isAgentOperationRunning = false
    @ObservationIgnored private var networkPolicy = NavigationNetworkPolicy()
    @ObservationIgnored private var contentRuleList: WKContentRuleList?
    @ObservationIgnored private var contentRuleGeneration = UUID()
    @ObservationIgnored private var contentRuleRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var exceptionExpiryTask: Task<Void, Never>?
    @ObservationIgnored private(set) var networkProtectionWarning: String?

    var networkProtectionLimitations: String {
        BrowserPrivateNetworkContentRules.protectionLimitations
    }

    override init() {
        super.init()
    }

    func updateTaskDirectory(_ directory: URL?) {
        panelTaskDirectory = directory?.standardizedFileURL
    }

    func beginAgentOperation(directory: URL?) -> Bool {
        guard !isAgentOperationRunning else { return false }
        isAgentOperationRunning = true
        agentOperationDirectory = directory?.standardizedFileURL
        return true
    }

    func endAgentOperation() {
        isAgentOperationRunning = false
        agentOperationDirectory = nil
    }

    func configureMission(id: UUID?, directory: URL?) {
        updateTaskDirectory(directory)
        guard missionID != id else { return }
        missionID = id
        pendingNavigation = nil
        lastError = nil
        revokeAllNetworkExceptions()
        if let webView {
            loadDefaultPage(in: webView, directory: directory)
        }
    }

    func attach(_ webView: WKWebView) {
        guard self.webView !== webView else {
            refreshNavigationState()
            return
        }
        observations.removeAll()
        self.webView = webView
        webView.navigationDelegate = self
        webView.uiDelegate = self
        refreshContentRules(in: webView)

        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshNavigationState() }
            }
        ]
        refreshNavigationState()

        if let pendingNavigation {
            self.pendingNavigation = nil
            load(pendingNavigation, in: webView)
        } else if webView.url == nil {
            loadDefaultPage(in: webView, directory: taskDirectory)
        }
    }

    func detach(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        observations.removeAll()
        self.webView = nil
    }

    func navigate(to urlString: String) throws {
        let url = try BrowserURLPolicy.normalize(urlString, taskDirectory: taskDirectory)
        lastError = nil
        if let webView {
            load(url, in: webView)
        } else {
            pendingNavigation = url
            NotificationCenter.default.post(name: .researchOSShowMissionBrowser, object: nil)
        }
    }

    /// Agent navigation waits briefly for the task panel to mount its web view.
    func navigateForAgent(to urlString: String) async throws -> String {
        let url = try BrowserURLPolicy.normalize(urlString, taskDirectory: taskDirectory)
        NotificationCenter.default.post(name: .researchOSShowMissionBrowser, object: nil)
        let view = try await waitForWebView(timeout: 3)
        try Task.checkCancellation()
        lastError = nil
        load(url, in: view)
        return "已请求打开 \(url.absoluteString)。页面可能仍在加载；下一步请重新 browser_snapshot，不要把导航请求当作已读取结果。"
    }

    func openResearchSite() {
        guard let index = researchIndexURL else { return }
        try? navigate(to: index.absoluteString)
    }

    var researchIndexURL: URL? {
        guard let taskDirectory else { return nil }
        let url = taskDirectory.appendingPathComponent("web/index.html")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func goBack() {
        guard let webView, webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward() {
        guard let webView, webView.canGoForward else { return }
        webView.goForward()
    }

    func reload() {
        guard let webView else { return }
        if webView.url != nil {
            webView.reload()
        } else {
            loadDefaultPage(in: webView, directory: taskDirectory)
        }
    }

    func openInSystemBrowser() {
        guard let url = currentURL ?? webView?.url else { return }
        guard let safe = try? BrowserURLPolicy.validate(url, taskDirectory: taskDirectory),
              let scheme = safe.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        NSWorkspace.shared.open(safe)
    }

    func snapshotForAgent() async throws -> String {
        let view = try await waitForWebView(timeout: 3)
        if view.isLoading {
            _ = try? await waitUntilLoaded(view, timeout: 5)
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        snapshotGeneration += 1
        let generation = snapshotGeneration
        let snapshot = try await readSnapshot(in: view, generation: generation)
        activeSnapshotGeneration = generation
        return snapshot.renderedText
    }

    func inspectElement(_ ref: Int) async throws -> BrowserElementInfo {
        let view = try await waitForWebView(timeout: 3)
        guard let generation = activeSnapshotGeneration else { throw BrowserToolError.elementMissing(ref) }
        let result = try await evaluateObject(
            Self.inspectElementScript,
            arguments: ["ref": ref, "generation": generation],
            in: view
        )
        guard let found = result["found"] as? Bool, found else {
            throw BrowserToolError.elementMissing(ref)
        }
        return BrowserElementInfo(
            ref: ref,
            role: result["role"] as? String ?? "元素",
            label: result["label"] as? String ?? "",
            isPassword: result["password"] as? Bool ?? false
        )
    }

    func click(ref: Int) async throws -> String {
        let view = try await waitForWebView(timeout: 3)
        guard let generation = activeSnapshotGeneration else { throw BrowserToolError.elementMissing(ref) }
        let result = try await evaluateObject(
            Self.clickScript,
            arguments: ["ref": ref, "generation": generation],
            in: view
        )
        activeSnapshotGeneration = nil
        guard result["ok"] as? Bool == true else {
            let message = result["error"] as? String ?? "元素已变化"
            if message.contains("不存在") { throw BrowserToolError.elementMissing(ref) }
            throw BrowserToolError.pageScript(message)
        }
        try await settleAfterAction(view)
        return "已点击 [\(ref)]。页面可能已跳转或局部更新；请重新 browser_snapshot 获取新编号和结果。"
    }

    func type(ref: Int, text: String, submit: Bool) async throws -> String {
        let view = try await waitForWebView(timeout: 3)
        guard let generation = activeSnapshotGeneration else { throw BrowserToolError.elementMissing(ref) }
        let result = try await evaluateObject(
            Self.typeScript,
            arguments: ["ref": ref, "text": text, "submit": submit, "generation": generation],
            in: view
        )
        activeSnapshotGeneration = nil
        guard result["ok"] as? Bool == true else {
            let message = result["error"] as? String ?? "无法输入"
            if message.contains("密码") { throw BrowserToolError.passwordField }
            if message.contains("不存在") { throw BrowserToolError.elementMissing(ref) }
            throw BrowserToolError.pageScript(message)
        }
        try await settleAfterAction(view)
        return submit
            ? "已在 [\(ref)] 输入并请求提交。不要假设检索成功；请重新 browser_snapshot 并核对页面结果。"
            : "已在 [\(ref)] 输入文本但未提交。需要检索时，可点击快照中的搜索按钮，或重新调用 type 并设置 submit=true。"
    }

    func scroll(direction: String, amount: Int) async throws -> String {
        let view = try await waitForWebView(timeout: 3)
        let result = try await evaluateObject(
            Self.scrollScript,
            arguments: ["delta": direction == "up" ? -amount : amount],
            in: view
        )
        let y = result["scrollY"] as? Double ?? 0
        return "已向\(direction == "up" ? "上" : "下")滚动约 \(amount) 像素（当前位置 \(Int(y))）。重新 snapshot 可查看更多元素。"
    }

    func extractReferences(maxResults: Int) async throws -> String {
        let view = try await waitForWebView(timeout: 3)
        let result = try await evaluateObject(
            Self.referencesScript,
            arguments: ["limit": maxResults],
            in: view
        )
        let rows = result["references"] as? [[String: Any]] ?? []
        guard !rows.isEmpty else {
            return "未从当前页面识别到结果列表。请重新 browser_snapshot，根据页面正文和元素编号决定是否打开具体结果；不要编造题名、作者或年份。"
        }
        var lines = ["页面结果摘录（来自当前 DOM，字段可能不完整；打开详情核对后再引用）："]
        for (index, row) in rows.enumerated() {
            let title = row["title"] as? String ?? ""
            let authors = row["authors"] as? String ?? ""
            let source = row["source"] as? String ?? ""
            let year = row["year"] as? String ?? ""
            let url = row["url"] as? String ?? ""
            let fallback = row["text"] as? String ?? ""
            if title.isEmpty {
                lines.append("\(index + 1). \(Self.clip(fallback, limit: 420))")
            } else {
                lines.append("\(index + 1). \(title)")
                var metadata: [String] = []
                if !authors.isEmpty { metadata.append("作者：\(authors)") }
                if !source.isEmpty { metadata.append("来源：\(source)") }
                if !year.isEmpty { metadata.append("年份：\(year)") }
                if !metadata.isEmpty { lines.append("   \(metadata.joined(separator: "｜"))") }
                if !url.isEmpty { lines.append("   链接：\(Self.clip(url, limit: 300))") }
            }
        }
        lines.append("共识别 \(rows.count) 条候选结果。仅提取公开题录信息，未下载 PDF；付费或登录内容由用户手动处理。")
        return Self.clip(lines.joined(separator: "\n"), limit: 7_000)
    }

    // MARK: Approval presentation

    func presentApproval(_ request: BrowserApprovalRequest) {
        guard !pendingApprovals.contains(where: { $0.toolCallID == request.toolCallID }) else { return }
        pendingApprovals.append(request)
        NotificationCenter.default.post(name: .researchOSShowMissionBrowser, object: nil)
    }

    func dismissApproval(toolCallID: String) {
        pendingApprovals.removeAll { $0.toolCallID == toolCallID }
    }

    func beginResolving(_ request: BrowserApprovalRequest) {
        pendingApprovals.removeAll { $0.id == request.id }
        resolvingApprovalIDs.insert(request.id)
    }

    func endResolving(_ request: BrowserApprovalRequest) {
        resolvingApprovalIDs.remove(request.id)
    }

    // MARK: Private-network exceptions

    /// Call this only after an explicit user approval. Agent tool calls and
    /// page-initiated navigations must never invoke it implicitly.
    @discardableResult
    func authorizeNetworkAccess(
        to url: URL,
        sourceOrigin: BrowserSiteOrigin? = nil,
        duration: TimeInterval = NavigationNetworkPolicy.defaultDuration
    ) throws -> UUID {
        let id = try networkPolicy.authorize(target: url, sourceOrigin: sourceOrigin, duration: duration)
        refreshContentRules()
        return id
    }

    func revokeNetworkException(id: UUID) {
        networkPolicy.revoke(id: id)
        refreshContentRules()
    }

    func revokeAllNetworkExceptions() {
        networkPolicy.revokeAll()
        refreshContentRules()
    }

    var activeNetworkExceptions: [BrowserNetworkException] {
        networkPolicy.activeExceptions
    }

    /// Central fail-closed check used by navigation actions, responses and
    /// programmatic loads. `sourceOrigin` is the frame initiating the request.
    func validateNavigationTarget(
        _ url: URL,
        sourceOrigin: BrowserSiteOrigin?,
        isMainFrame: Bool,
        webInitiated: Bool
    ) throws -> URL {
        if url.isFileURL {
            if webInitiated && sourceOrigin?.scheme != "file" {
                throw BrowserURLPolicyError.fileNavigationFromWebContent
            }
            return try BrowserURLPolicy.validate(url, taskDirectory: taskDirectory)
        }

        let safe = try BrowserURLPolicy.validate(url, taskDirectory: taskDirectory)
        try networkPolicy.validate(safe, sourceOrigin: sourceOrigin, isMainFrame: isMainFrame)
        return safe
    }

    // MARK: Web view lifecycle

    private func loadDefaultPage(in view: WKWebView, directory: URL?) {
        if let index = researchIndexURL {
            load(index, in: view)
        } else {
            load(BrowserURLPolicy.defaultHomepage, in: view)
        }
    }

    private func load(_ url: URL, in view: WKWebView) {
        activeSnapshotGeneration = nil
        do {
            let safe = try validateNavigationTarget(
                url,
                sourceOrigin: nil,
                isMainFrame: true,
                webInitiated: false
            )
            if safe.isFileURL {
                guard let directory = taskDirectory else { return }
                view.loadFileURL(safe, allowingReadAccessTo: directory)
            } else {
                var request = URLRequest(url: safe)
                request.cachePolicy = .useProtocolCachePolicy
                view.load(request)
            }
            currentURL = safe
            addressText = safe.isFileURL ? safe.path : safe.absoluteString
            domain = safe.isFileURL ? "本地研究网站" : (safe.host ?? "")
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func refreshContentRules(in view: WKWebView? = nil) {
        contentRuleRefreshTask?.cancel()
        exceptionExpiryTask?.cancel()
        networkPolicy.pruneExpired()
        let exceptions = networkPolicy.activeExceptions
        if let expiry = exceptions.map(\.expiresAt).min() {
            let delay = max(0, expiry.timeIntervalSinceNow) + 0.25
            exceptionExpiryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(min(delay, 901) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.refreshContentRules()
            }
        }
        guard let json = try? BrowserPrivateNetworkContentRules.json(exceptions: exceptions) else {
            networkProtectionWarning = "私网内容规则生成失败；导航代理仍默认拒绝，子资源防护不可用。"
            return
        }
        let generation = UUID()
        contentRuleGeneration = generation
        contentRuleRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let store = WKContentRuleListStore.default()
            let identifier = "ResearchOS.PrivateNetwork.v1"
            try? await store?.removeContentRuleList(forIdentifier: identifier)
            guard !Task.isCancelled, self.contentRuleGeneration == generation else { return }
            do {
                let list = try await store?.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: json
                )
                guard !Task.isCancelled, self.contentRuleGeneration == generation else { return }
                if let old = self.contentRuleList {
                    self.webView?.configuration.userContentController.remove(old)
                }
                self.contentRuleList = list
                if let list {
                    (view ?? self.webView)?.configuration.userContentController.add(list)
                }
                self.networkProtectionWarning = nil
            } catch {
                self.networkProtectionWarning = "私网子资源规则编译失败：\(error.localizedDescription)。导航代理仍生效，但不能声称所有子资源均已拦截。"
            }
        }
    }

    private func currentMainFrameOrigin(for view: WKWebView) -> BrowserSiteOrigin? {
        BrowserSiteOrigin(url: view.url ?? currentURL ?? BrowserURLPolicy.defaultHomepage)
    }

    private func refreshNavigationState() {
        guard let webView else {
            canGoBack = false
            canGoForward = false
            isLoading = false
            return
        }
        currentURL = webView.url ?? currentURL
        if let url = webView.url {
            if addressText.isEmpty || webView.isLoading || !url.isFileURL {
                addressText = url.isFileURL ? url.path : url.absoluteString
            }
            domain = url.isFileURL ? "本地研究网站" : (url.host ?? "")
        }
        pageTitle = webView.title ?? pageTitle
        isLoading = webView.isLoading
        loadingProgress = webView.estimatedProgress
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    private func waitForWebView(timeout: TimeInterval) async throws -> WKWebView {
        if let webView { return webView }
        NotificationCenter.default.post(name: .researchOSShowMissionBrowser, object: nil)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            if let webView { return webView }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw BrowserToolError.noWebView
    }

    private func waitUntilLoaded(_ view: WKWebView, timeout: TimeInterval) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while view.isLoading && Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return !view.isLoading
    }

    private func settleAfterAction(_ view: WKWebView) async throws {
        try await Task.sleep(nanoseconds: 650_000_000)
        if view.isLoading {
            _ = try? await waitUntilLoaded(view, timeout: 5)
        }
        try await Task.sleep(nanoseconds: 250_000_000)
    }

    private func readSnapshot(in view: WKWebView, generation: Int) async throws -> BrowserPageSnapshot {
        let result = try await evaluateObject(
            Self.snapshotScript,
            arguments: ["generation": generation],
            in: view
        )
        guard let title = result["title"] as? String,
              let url = result["url"] as? String,
              let body = result["body"] as? String,
              let rawElements = result["elements"] as? [[String: Any]] else {
            throw BrowserToolError.pageScript("快照返回格式无效")
        }
        let elements = rawElements.compactMap { item -> BrowserInteractiveElement? in
            guard let ref = item["ref"] as? Int ?? (item["ref"] as? NSNumber)?.intValue,
                  let role = item["role"] as? String else { return nil }
            return BrowserInteractiveElement(
                ref: ref,
                role: role,
                label: item["label"] as? String ?? "",
                href: item["href"] as? String,
                isPassword: item["password"] as? Bool ?? false
            )
        }
        return BrowserPageSnapshot(title: title, url: url, body: body, elements: elements)
    }

    private func evaluateObject(
        _ script: String,
        arguments: [String: Any],
        in view: WKWebView
    ) async throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: arguments)
        guard let argumentsJSON = String(data: data, encoding: .utf8) else {
            throw BrowserToolError.invalidArguments("无法编码页面参数")
        }
        // The model never supplies JavaScript. Its values are encoded as JSON
        // literals and inserted into one of the fixed scripts below.
        let wrapped = "(() => { const args = \(argumentsJSON); try { return JSON.stringify((() => { \(script) })()); } catch (error) { return JSON.stringify({ ok: false, error: String(error && error.message ? error.message : error) }); } })()"
        let value = try await evaluateJavaScript(wrapped, in: view)
        guard let json = value as? String,
              let jsonData = json.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw BrowserToolError.pageScript("页面没有返回可读结果")
        }
        return object
    }

    private func evaluateJavaScript(_ script: String, in view: WKWebView) async throws -> Any? {
        let world = WKContentWorld.world(name: "ResearchOSBrowserAutomation")
        return try await withCheckedThrowingContinuation { continuation in
            view.evaluateJavaScript(script, in: nil, in: world) { result in
                switch result {
                case .success(let value):
                    continuation.resume(returning: value)
                case .failure(let error):
                    continuation.resume(throwing: BrowserToolError.pageScript(error.localizedDescription))
                }
            }
        }
    }

    private static func clip(_ text: String, limit: Int) -> String {
        let clean = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        guard clean.count > limit else { return clean }
        return String(clean.prefix(limit)) + "…"
    }
}

extension MissionBrowserController: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" && !isMainFrame {
            decisionHandler(.allow)
            return
        }

        let sourceOrigin = BrowserSiteOrigin(securityOrigin: navigationAction.sourceFrame.securityOrigin)
        let webInitiated = sourceOrigin != nil
        do {
            let safe = try validateNavigationTarget(
                url,
                sourceOrigin: sourceOrigin,
                isMainFrame: isMainFrame,
                webInitiated: webInitiated
            )
            // target=_blank is opened in the same controlled web view instead
            // of creating an unaudited separate window.
            if navigationAction.targetFrame == nil,
               navigationAction.navigationType == .linkActivated {
                load(safe, in: webView)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        } catch {
            lastError = error.localizedDescription
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        guard let url = navigationResponse.response.url else {
            decisionHandler(.cancel)
            return
        }
        // Response URLs expose redirects even when the original request was
        // public. Non-main-frame responses are checked as well.
        do {
            let sourceOrigin = navigationResponse.isForMainFrame
                ? nil
                : currentMainFrameOrigin(for: webView)
            _ = try validateNavigationTarget(
                url,
                sourceOrigin: sourceOrigin,
                isMainFrame: navigationResponse.isForMainFrame,
                webInitiated: false
            )
            decisionHandler(.allow)
        } catch {
            lastError = error.localizedDescription
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        lastError = nil
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshNavigationState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        lastError = error.localizedDescription
        refreshNavigationState()
        restoreCommittedNavigationState(in: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // NSURLErrorCancelled is expected after policy cancellation or a new load.
        if (error as NSError).code != NSURLErrorCancelled {
            lastError = error.localizedDescription
        }
        refreshNavigationState()
        restoreCommittedNavigationState(in: webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        lastError = "网页内容进程已结束，可点击重新加载。"
        isLoading = false
        restoreCommittedNavigationState(in: webView)
    }

    /// A requested URL is not a committed page. After a failed provisional
    /// load or content-process termination, do not pair the target address
    /// with the previous page's host or treat it as the current page.
    private func restoreCommittedNavigationState(in view: WKWebView) {
        isLoading = false
        loadingProgress = 0
        guard let url = view.url else {
            currentURL = nil
            addressText = ""
            pageTitle = ""
            domain = "页面未加载"
            canGoBack = view.canGoBack
            canGoForward = view.canGoForward
            return
        }
        currentURL = url
        addressText = url.isFileURL ? url.path : url.absoluteString
        domain = url.isFileURL ? "本地研究网站" : (url.host ?? "")
        pageTitle = view.title ?? ""
        canGoBack = view.canGoBack
        canGoForward = view.canGoForward
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            let sourceOrigin = BrowserSiteOrigin(securityOrigin: navigationAction.sourceFrame.securityOrigin)
            if let safe = try? validateNavigationTarget(
                url,
                sourceOrigin: sourceOrigin,
                isMainFrame: true,
                webInitiated: sourceOrigin != nil
            ) {
                load(safe, in: webView)
            }
        }
        return nil
    }
}

extension Notification.Name {
    static let researchOSShowMissionBrowser = Notification.Name("ResearchOSShowMissionBrowser")
    static let researchOSResolveBrowserApproval = Notification.Name("ResearchOSResolveBrowserApproval")
}

private extension MissionBrowserController {
    static let inspectElementScript = #"""
    const ref = args.ref;
    const el = document.querySelector(`[data-researchos-ref="${ref}"]`);
    if (!el || el.getAttribute('data-researchos-generation') !== String(args.generation)) return { found: false };
    const password = el.tagName === 'INPUT' && el.type === 'password';
    let label = el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.innerText || '';
    if (!label && (el.tagName === 'INPUT' || el.tagName === 'BUTTON')) label = el.value || el.name || '';
    return {
      found: true,
      role: el.tagName.toLowerCase(),
      label: String(label).trim().slice(0, 160),
      password
    };
    """#

    static let clickScript = #"""
    const el = document.querySelector(`[data-researchos-ref="${args.ref}"]`);
    if (!el || el.getAttribute('data-researchos-generation') !== String(args.generation)) return { ok: false, error: '元素不存在或已变化，请重新 snapshot' };
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') return { ok: false, error: '元素当前不可点击' };
    el.scrollIntoView({ block: 'center', inline: 'center' });
    el.click();
    return { ok: true };
    """#

    static let typeScript = #"""
    const el = document.querySelector(`[data-researchos-ref="${args.ref}"]`);
    if (!el || el.getAttribute('data-researchos-generation') !== String(args.generation)) return { ok: false, error: '元素不存在或已变化，请重新 snapshot' };
    if (el.tagName !== 'INPUT' && el.tagName !== 'TEXTAREA') return { ok: false, error: '该编号不是文本输入框' };
    if (el.type === 'password') return { ok: false, error: '密码框禁止 Agent 输入，请用户手动登录' };
    if (el.disabled || el.readOnly) return { ok: false, error: '输入框已禁用或只读' };
    el.scrollIntoView({ block: 'center', inline: 'center' });
    el.focus();
    const prototype = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(prototype, 'value')?.set;
    if (setter) setter.call(el, args.text); else el.value = args.text;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
    if (args.submit) {
      if (el.form && typeof el.form.requestSubmit === 'function') {
        el.form.requestSubmit();
      } else {
        el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
        el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true }));
      }
    }
    return { ok: true };
    """#

    static let scrollScript = #"""
    const delta = Math.max(-2000, Math.min(2000, Number(args.delta) || 0));
    window.scrollBy({ top: delta, left: 0, behavior: 'instant' });
    return { ok: true, scrollY: window.scrollY };
    """#

    static let snapshotScript = #"""
    document.querySelectorAll('[data-researchos-ref]').forEach(el => {
      el.removeAttribute('data-researchos-ref');
      el.removeAttribute('data-researchos-generation');
    });
    const clean = value => String(value || '').replace(/\s+/g, ' ').trim().slice(0, 180);
    const visible = el => {
      if (el.disabled || el.getAttribute('aria-hidden') === 'true') return false;
      const style = window.getComputedStyle(el);
      if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0) return false;
      return el.getClientRects().length > 0;
    };
    const nodes = Array.from(document.querySelectorAll('a[href], button, input, textarea, select')).slice(0, 500);
    const elements = [];
    let ref = 0;
    for (const el of nodes) {
      if (elements.length >= 50) break;
      if (!visible(el)) continue;
      const tag = el.tagName;
      const type = (el.getAttribute('type') || '').toLowerCase();
      if (tag === 'INPUT' && ['hidden', 'checkbox', 'radio', 'file', 'submit', 'reset', 'image'].includes(type)) continue;
      let role = tag === 'A' ? '链接' : tag === 'BUTTON' || type === 'submit' ? '按钮' : tag === 'TEXTAREA' ? '多行输入框' : tag === 'SELECT' ? '选择框' : '输入框';
      if (type === 'password') role = '密码框';
      let label = clean(el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.innerText);
      if (!label && (tag === 'INPUT' || tag === 'BUTTON')) label = clean(el.value || el.name || el.id);
      if (!label && tag === 'A') label = clean(el.getAttribute('title'));
      if (!label && type !== 'password') label = '(无标签)';
      let href = null;
      if (tag === 'A') {
        try {
          const absolute = new URL(el.getAttribute('href'), location.href).href;
          if (/^https?:/i.test(absolute) || /^file:/i.test(absolute)) href = absolute.slice(0, 300);
        } catch (_) {}
      }
      ref += 1;
      el.setAttribute('data-researchos-ref', String(ref));
      el.setAttribute('data-researchos-generation', String(args.generation));
      elements.push({ ref, role, label: label.slice(0, 160), href, password: type === 'password' });
    }
    const body = document.body ? String(document.body.innerText || '').replace(/\n{3,}/g, '\n\n').trim().slice(0, 4200) : '';
    return {
      title: clean(document.title).slice(0, 300),
      url: location.href,
      body,
      elements
    };
    """#

    static let referencesScript = #"""
    const limit = Math.max(1, Math.min(15, Number(args.limit) || 10));
    const clean = value => String(value || '').replace(/\s+/g, ' ').trim().slice(0, 700);
    const selectors = [
      '.result-table-list tbody tr', '.result-list-list tbody tr', '.search-result tbody tr',
      'table tbody tr', '.result-item', '.search-result-item', 'article', 'li'
    ];
    let rows = [];
    for (const selector of selectors) {
      const found = Array.from(document.querySelectorAll(selector)).filter(row => {
        const text = clean(row.innerText);
        return text.length >= 20 && row.querySelector('a');
      });
      if (found.length > 0) { rows = found; break; }
    }
    const references = [];
    const seen = new Set();
    for (const row of rows) {
      if (references.length >= limit) break;
      const titleEl = row.querySelector('a.fz14, .name a, .title a, h3 a, h2 a') || row.querySelector('a');
      const title = clean(titleEl?.innerText || titleEl?.textContent);
      const text = clean(row.innerText);
      const key = title || text.slice(0, 120);
      if (!key || seen.has(key)) continue;
      seen.add(key);
      const authors = Array.from(row.querySelectorAll('.author a, td.author a, .authors a')).map(el => clean(el.innerText)).filter(Boolean).join('; ');
      const source = clean(row.querySelector('.source a, td.source, .source')?.innerText);
      const dateText = clean(row.querySelector('.date, td.date, .year')?.innerText);
      const year = (dateText.match(/(?:19|20)\d{2}/) || text.match(/(?:19|20)\d{2}/) || [''])[0];
      let url = '';
      try {
        const raw = titleEl?.getAttribute('href');
        if (raw) {
          const absolute = new URL(raw, location.href).href;
          if (/^https?:/i.test(absolute)) url = absolute;
        }
      } catch (_) {}
      references.push({ title, authors, source, year, url, text: text.slice(0, 520) });
    }
    return { references };
    """#
}
