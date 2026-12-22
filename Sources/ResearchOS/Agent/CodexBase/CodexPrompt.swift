import Foundation

// MARK: - 提示与环境注入（FR-7）

/// 模型请求初始输入的组装（对照 Codex 提示注入形态）：
/// 1. developer 基础指令（`core/src/client.rs` L1315 base_instructions 前缀注入）；
/// 2. AGENTS.md：全局（`~/.codex/AGENTS.md`，对照 `agents_md_manager.rs` user provider）
///    → 项目（`<root>/AGENTS.md`），两者皆可缺省；
/// 3. 环境说明：cwd、日期/时区、沙箱档位（对照 `current_time.rs` / `sandbox_tags.rs`）。
/// 全部以 developer role message 承载，位于历史与用户消息之前；压缩器永不压缩该头部。
enum CodexPromptAssembler {
    /// 基础 developer 指令（调用方可在返回值上追加项目/资料上下文）。
    static let defaultDeveloperInstruction = """
    你是 Aetheris 的科研助理，帮助用户完成文献研读、证据比较、数据检查和研究记录。
    回答使用简体中文，区分事实、推断和不确定之处；不要编造论文、作者、DOI、页码、数据或引用。
    需要资料时调用工具；引用必须来自工具返回的真实内容。不读取未授权的文件，
    不声称执行了未执行的操作；工具结果被截断时要说明。
    写入、命令执行与外部查询必须等待用户批准；被拒绝或取消后不要声称已经执行。
    """

    /// 组装初始 input（developer 指令 → AGENTS.md → 环境说明）。
    /// - Parameters:
    ///   - globalAgentsMDPath: 全局指令文件（默认 Codex 同路径 `~/.codex/AGENTS.md`）。
    ///   - now/timeZone: 注入的日期与时区（测试可注入固定值）。
    static func initialInput(
        developerInstruction: String = CodexPromptAssembler.defaultDeveloperInstruction,
        projectRoot: URL,
        sandboxMode: CodexSandboxMode,
        globalAgentsMDPath: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/AGENTS.md"),
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [CodexResponseInputItem] {
        var items: [CodexResponseInputItem] = [
            .message(CodexInputMessage(role: "developer", content: [
                CodexInputContent(type: "input_text", text: developerInstruction),
            ])),
        ]

        let agentsSections = agentsMarkdownSections(
            projectRoot: projectRoot,
            globalPath: globalAgentsMDPath
        )
        if !agentsSections.isEmpty {
            items.append(.message(CodexInputMessage(role: "developer", content: [
                CodexInputContent(type: "input_text", text: agentsSections),
            ])))
        }

        items.append(.message(CodexInputMessage(role: "developer", content: [
            CodexInputContent(type: "input_text", text: environmentSection(
                projectRoot: projectRoot,
                sandboxMode: sandboxMode,
                now: now,
                timeZone: timeZone
            )),
        ])))
        return items
    }

    /// AGENTS.md 拼接（全局在前、项目在后；对照 agents_md_manager 加载顺序）。
    static func agentsMarkdownSections(projectRoot: URL, globalPath: URL) -> String {
        var sections: [String] = []
        if let global = readIfExists(globalPath) {
            sections.append("Global AGENTS.md (\(globalPath.path)):\n\(global)")
        }
        let projectPath = projectRoot.appendingPathComponent("AGENTS.md")
        if let project = readIfExists(projectPath) {
            sections.append("Project AGENTS.md (\(projectPath.path)):\n\(project)")
        }
        return sections.joined(separator: "\n\n")
    }

    /// 环境说明（cwd / 日期时区 / 沙箱档位）。
    static func environmentSection(
        projectRoot: URL,
        sandboxMode: CodexSandboxMode,
        now: Date,
        timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZ"
        formatter.timeZone = timeZone
        let stamp = formatter.string(from: now)
        return """
        Environment:
        - cwd: \(projectRoot.standardizedFileURL.path)
        - date/time: \(stamp)（时区 \(timeZone.identifier)）
        - sandbox: \(CodexSandbox.describe(sandboxMode))
        """
    }

    private static func readIfExists(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
