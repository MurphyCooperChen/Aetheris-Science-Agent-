import Foundation

/// 应用内可被自然语言/语音触发的命令。只改变界面或发起既有流程，
/// 不绕过登录、审批、路径安全与研究质量门。
enum AppCommand: Equatable {
    case showCanvas
    case showChat
    case showFiles
    case showPapers
    case showBrowser
    case showGlobalSearch
    case showSettings
    case toggleSidebar
    case setAppearance(String) // dark / light / system
    case selectModel(name: String)
    case addWorkflowStep(kind: String?)
    case generateWorkflow(prompt: String)
    case startResearch(question: String)
    case renameProject(name: String)

    /// 解析"把界面调成深色""切换到 DeepSeek""打开画布""在画布加一步数据分析"等。
    /// 无法识别时返回 nil，交给普通对话模型回答，避免误执行。
    static func parse(_ text: String) -> AppCommand? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let lower = value.lowercased()

        if containsAny(value, ["深色", "暗色", "夜间模式"]) || lower.contains("dark mode") {
            return .setAppearance("dark")
        }
        if containsAny(value, ["浅色", "亮色", "日间模式"]) || lower.contains("light mode") {
            return .setAppearance("light")
        }
        if containsAny(value, ["跟随系统", "自动外观", "系统外观"]) {
            return .setAppearance("system")
        }
        if containsAny(value, ["打开画布", "切换到画布", "看看画布", "画布模式"]) {
            return .showCanvas
        }
        if containsAny(value, ["打开对话", "回到对话", "聊天模式"]) {
            return .showChat
        }
        if containsAny(value, ["打开文件", "资料浏览器", "文件列表"]) {
            return .showFiles
        }
        if containsAny(value, ["打开论文", "论文库", "论文工作区"]) {
            return .showPapers
        }
        if containsAny(value, ["打开浏览器", "任务浏览器", "打开知网", "访问知网"]) {
            return .showBrowser
        }
        // 不把裸“搜一下”当成全局搜索：它更可能是在要求 Agent 联网检索。
        if containsAny(value, ["全局搜索", "搜索对话", "搜索任务"]) {
            return .showGlobalSearch
        }
        if containsAny(value, ["打开设置", "偏好设置"]) {
            return .showSettings
        }
        if containsAny(value, ["隐藏侧栏", "显示侧栏", "切换侧栏"]) {
            return .toggleSidebar
        }
        if let model = extractModelName(value) {
            return .selectModel(name: model)
        }
        if containsAny(value, ["重命名项目", "项目重命名", "项目改名", "把项目改名为"]) {
            if let name = extractQuotedOrAfter(value, markers: ["改名为", "重命名为", "叫做", "叫"]) {
                return .renameProject(name: name)
            }
        }
        if containsAny(value, ["生成步骤", "生成流程", "拆成步骤", "规划画布", "补到画布", "画布补"]) {
            let prompt = extractAfter(value, markers: ["生成步骤链", "生成步骤", "生成流程", "拆成步骤", "规划画布", "画布补"])
                .nilIfEmpty ?? value
            return .generateWorkflow(prompt: prompt)
        }
        if containsAny(value, ["加一步", "添加节点", "添加步骤", "在画布加"]) {
            let kind = inferStepKind(value)
            return .addWorkflowStep(kind: kind)
        }
        if containsAny(value, ["开始研究", "新建研究任务", "帮我研究"]) {
            var question = extractAfter(value, markers: ["开始研究", "新建研究任务", "帮我研究"])
            if question.hasPrefix("一下") {
                question = String(question.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // 只有指令没有研究问题时不劫持输入，交给普通对话解释。
            guard !question.isEmpty else { return nil }
            return .startResearch(question: question)
        }
        return nil
    }

    private static func extractModelName(_ text: String) -> String? {
        let lower = text.lowercased()
        let names: [(String, [String])] = [
            ("deepseek-v4-pro", ["deepseek v4 pro", "deepseek-v4-pro", "v4 pro"]),
            ("deepseek-flash", ["deepseek flash", "deepseek-flash", "deepseek"]),
            ("mimo-v2.6-pro", ["mimo v2.6 pro", "mimo-v2.6-pro", "mimo pro"]),
            ("mimo-v2.6-flash", ["mimo v2.6 flash", "mimo-v2.6-flash", "mimo"]),
        ]
        for (id, aliases) in names where aliases.contains(where: { lower.contains($0) }) {
            guard containsAny(text, ["模型", "切换", "换成", "改用", "选择", "想用", "我要"]) else { continue }
            return id
        }
        return nil
    }

    private static func inferStepKind(_ text: String) -> String? {
        // 先匹配动作意图（检索/分析），再匹配资料对象（文献/数据），
        // 否则“检索文献”会被误判成“读取论文”。
        if containsAny(text, ["检索", "搜索"]) { return "literature_search" }
        if containsAny(text, ["统计", "分析", "图表"]) { return "dataset_analysis" }
        if containsAny(text, ["文献", "论文", "读取"]) { return "read_papers" }
        if containsAny(text, ["数据", "csv", "质量"]) { return "read_dataset" }
        if containsAny(text, ["报告", "综述", "写作"]) { return "report_output" }
        if containsAny(text, ["分支", "条件"]) { return "condition" }
        return nil
    }

    private static func containsAny(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.contains($0) }
    }

    private static func extractAfter(_ text: String, markers: [String]) -> String {
        for marker in markers {
            if let range = text.range(of: marker) {
                let tail = String(text[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ：:，,。."))
                if !tail.isEmpty { return tail }
            }
        }
        return ""
    }

    private static func extractQuotedOrAfter(_ text: String, markers: [String]) -> String? {
        let quotes: [(Character, Character)] = [("“", "”"), ("\"", "\""), ("「", "」")]
        for (open, close) in quotes {
            if let start = text.firstIndex(of: open),
               let end = text[text.index(after: start)...].firstIndex(of: close) {
                let value = String(text[text.index(after: start)..<end])
                if !value.isEmpty { return value }
            }
        }
        let tail = extractAfter(text, markers: markers)
        return tail.isEmpty ? nil : tail
    }
}

private extension String {
    var nilIfEmpty: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
