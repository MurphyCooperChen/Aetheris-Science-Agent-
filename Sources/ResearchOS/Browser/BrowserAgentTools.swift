import Foundation

enum BrowserAgentTools {
    static let names: Set<String> = [
        "browser_navigate",
        "browser_snapshot",
        "browser_click",
        "browser_type",
        "browser_scroll",
        "browser_extract_references"
    ]

    static func isBrowserTool(_ name: String) -> Bool {
        names.contains(name)
    }

    static let systemPromptAddendum = """
    【任务浏览器】
    需要检索公开网页时使用 browser_* 工具，不要编造检索结果。知网流程：browser_navigate 打开 https://www.cnki.net/ → browser_snapshot → 对搜索输入框 browser_type（关键词，submit=true）或点击搜索按钮 → 再次 browser_snapshot，必要时 browser_extract_references。
    每次 click/type 前必须使用最新 snapshot 编号；页面变化后旧编号会失效。只读取标题、URL、正文摘录和可见交互元素，不执行任意 JavaScript，不读取 Cookie、密码或钥匙串。密码框禁止输入；登录、验证码、付费墙由用户手动完成，不得绕过。
    外部导航、点击、输入和提交沿用当前审批模式；用户拒绝后不得绕过或重复强行请求。不要自动下载付费 PDF，提取结果的字段不完整时必须说明并在打开详情核对后再引用。浏览器工具最多返回短摘录，不得索要整页 HTML。
    """

    static let definitions: [ModelToolDefinition] = [
        ModelToolDefinition(
            name: "browser_navigate",
            description: "在任务浏览器打开 http(s) 网址或当前任务目录 web/ 内的本地页面。外部导航在手动审批模式需用户批准。不能打开 javascript:、file:// 任意路径或读取 Cookie。知网检索先调用此工具打开 https://www.cnki.net/，再 snapshot。",
            parametersJSON: #"{"type":"object","properties":{"url":{"type":"string","maxLength":2000,"description":"完整网址、主机名，或当前任务内的 file URL"}},"required":["url"],"additionalProperties":false}"#
        ),
        ModelToolDefinition(
            name: "browser_snapshot",
            description: "读取当前网页的标题、URL、少量正文和最多 50 个可见链接/输入框/按钮及其最新编号。不返回 HTML、Cookie 或密码。click/type 前必须重新 snapshot 使用最新编号。",
            parametersJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#
        ),
        ModelToolDefinition(
            name: "browser_click",
            description: "点击最近 snapshot 中指定编号的链接、按钮或搜索控件。只接受数字编号，不接受 CSS 选择器或 JavaScript。手动审批模式需用户批准。",
            parametersJSON: #"{"type":"object","properties":{"ref":{"type":"integer","minimum":1,"description":"快照中的元素编号"}},"required":["ref"],"additionalProperties":false}"#
        ),
        ModelToolDefinition(
            name: "browser_type",
            description: "向最近 snapshot 中指定编号的文本输入框输入内容；submit=true 时请求所在表单提交，也可随后点击搜索按钮。密码框会被拒绝，登录/验证码/付费墙必须让用户手动完成。手动审批模式需用户批准。",
            parametersJSON: #"{"type":"object","properties":{"ref":{"type":"integer","minimum":1},"text":{"type":"string","maxLength":1000},"submit":{"type":"boolean","default":false,"description":"是否请求提交表单，默认 false"}},"required":["ref","text"],"additionalProperties":false}"#
        ),
        ModelToolDefinition(
            name: "browser_scroll",
            description: "上下滚动当前页面以查看更多结果，然后重新 snapshot。仅接受方向和像素量，不能执行脚本。",
            parametersJSON: #"{"type":"object","properties":{"direction":{"type":"string","enum":["up","down"],"default":"down"},"amount":{"type":"integer","minimum":100,"maximum":2000,"default":700}},"required":[],"additionalProperties":false}"#
        ),
        ModelToolDefinition(
            name: "browser_extract_references",
            description: "从当前检索结果页的可见列表提取候选题名、作者、来源、年份和链接，字段可能不完整。不会下载付费 PDF；引用前应打开详情或明确标注需核对。",
            parametersJSON: #"{"type":"object","properties":{"max_results":{"type":"integer","minimum":1,"maximum":15,"default":10}},"required":[],"additionalProperties":false}"#
        )
    ]

    static func arguments(from json: String) throws -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ResearchToolError.invalidArguments("参数必须是 JSON 对象")
        }
        return object
    }

    static func ref(_ arguments: [String: Any]) throws -> Int {
        let value = arguments["ref"] as? Int ?? (arguments["ref"] as? NSNumber)?.intValue
        guard let value, value > 0, value <= 500 else {
            throw ResearchToolError.invalidArguments("ref 必须是 1 到 500 的快照元素编号")
        }
        return value
    }

    static func text(_ arguments: [String: Any]) throws -> String {
        guard let text = arguments["text"] as? String,
              !text.isEmpty,
              text.count <= 1_000,
              !text.contains("\0") else {
            throw ResearchToolError.invalidArguments("text 不能为空且不得超过 1000 字符")
        }
        return text
    }
}

/// Executes the same bounded browser protocol inside a Mission DAG node.
/// Missions are pre-authorized for literature search; password fields and
/// CAPTCHA remain unavailable to the model and must be handled by the user.
@MainActor
enum MissionBrowserToolRunner {
    static func execute(
        call: ModelWireToolCall,
        controller: MissionBrowserController,
        directory: URL?
    ) async throws -> String {
        let arguments = try BrowserAgentTools.arguments(from: call.argumentsJSON)
        guard controller.beginAgentOperation(directory: directory) else {
            throw BrowserToolError.busy
        }
        defer { controller.endAgentOperation() }

        switch call.name {
        case "browser_snapshot":
            return try await controller.snapshotForAgent()
        case "browser_scroll":
            let direction = arguments["direction"] as? String ?? "down"
            guard direction == "up" || direction == "down" else {
                throw ResearchToolError.invalidArguments("direction 只能是 up 或 down")
            }
            let amount = min(max((arguments["amount"] as? NSNumber)?.intValue ?? 700, 100), 2_000)
            return try await controller.scroll(direction: direction, amount: amount)
        case "browser_extract_references":
            let maxResults = min(max((arguments["max_results"] as? NSNumber)?.intValue ?? 10, 1), 15)
            return try await controller.extractReferences(maxResults: maxResults)
        case "browser_navigate":
            let rawURL = try requiredString("url", in: arguments)
            let url = try BrowserURLPolicy.normalize(rawURL, taskDirectory: controller.taskDirectory)
            return try await controller.navigateForAgent(to: url.absoluteString)
        case "browser_click":
            let ref = try BrowserAgentTools.ref(arguments)
            _ = try await controller.inspectElement(ref)
            return try await controller.click(ref: ref)
        case "browser_type":
            let ref = try BrowserAgentTools.ref(arguments)
            let text = try BrowserAgentTools.text(arguments)
            let submit = arguments["submit"] as? Bool ?? false
            let info = try await controller.inspectElement(ref)
            guard !info.isPassword else { throw BrowserToolError.passwordField }
            return try await controller.type(ref: ref, text: text, submit: submit)
        default:
            throw ResearchToolError.unknownTool(call.name)
        }
    }

    private static func requiredString(_ key: String, in arguments: [String: Any]) throws -> String {
        guard let value = arguments[key] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.count <= 2_000 else {
            throw ResearchToolError.invalidArguments("\(key) 必须是非空字符串且不超过 2000 字符")
        }
        return value
    }
}
