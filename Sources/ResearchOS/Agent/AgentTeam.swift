import Foundation

// MARK: - 团体模型

/// 一个 Agent 团体：1 名召集人 + 若干专业成员。
/// 本阶段所有成员共用当前选中的模型 profile，差异来自角色说明。
struct AgentTeamMember: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var rolePrompt: String
    var symbolIndex: Int
    var isConvenor: Bool

    init(id: UUID = UUID(), name: String, rolePrompt: String, symbolIndex: Int = 0, isConvenor: Bool = false) {
        self.id = id
        self.name = name
        self.rolePrompt = rolePrompt
        self.symbolIndex = symbolIndex
        self.isConvenor = isConvenor
    }
}

struct AgentTeam: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var summary: String
    var members: [AgentTeamMember]
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        summary: String = "",
        members: [AgentTeamMember],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var convenor: AgentTeamMember? { members.first(where: \.isConvenor) ?? members.first }
    var specialists: [AgentTeamMember] { members.filter { !$0.isConvenor } }

    func member(named name: String) -> AgentTeamMember? {
        members.first { $0.name == name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

enum AgentTeamPresets {
    static let convenorRole = """
    你是研究团体的召集人。负责理解用户目标、拆解任务、协调成员，并在最后汇总。
    你不替代成员完成他们的专业部分；汇总时只使用对话中真实出现的成员结果与工具证据。
    """

    static let researcherRole = """
    你是文献调研员。负责检索与梳理研究文献、核对题录、区分题录信息与全文证据。
    不得编造论文、DOI、作者、页码；没有读到全文时必须明确说明。需要外部检索时按应用规则请求批准。
    """

    static let analystRole = """
    你是数据分析员。负责检查数据集质量、设计可复现的分析步骤、解释统计结果与局限。
    只基于真实读取到的数据作答；不声称执行了未执行的脚本或修改了原始数据。
    """

    static let writerRole = """
    你是科研撰稿人。负责把已有证据与成员结论整理成结构清晰、措辞克制的研究报告或笔记。
    不得新增未经证实的数字、引用或结论；资料不足时明确列出缺口。需要保存笔记时走现有审批流程。
    """

    static func makeDefault(name: String = "我的调研团体") -> AgentTeam {
        let convenor = AgentTeamMember(name: "召集人", rolePrompt: convenorRole, symbolIndex: 0, isConvenor: true)
        let researcher = AgentTeamMember(name: "文献调研员", rolePrompt: researcherRole, symbolIndex: 1)
        let analyst = AgentTeamMember(name: "数据分析员", rolePrompt: analystRole, symbolIndex: 2)
        let writer = AgentTeamMember(name: "撰稿人", rolePrompt: writerRole, symbolIndex: 3)
        return AgentTeam(
            name: name,
            summary: "文献调研、数据分析与撰稿协作",
            members: [convenor, researcher, analyst, writer]
        )
    }

    static func memberPresets() -> [AgentTeamMember] {
        [
            AgentTeamMember(name: "文献调研员", rolePrompt: researcherRole, symbolIndex: 1),
            AgentTeamMember(name: "数据分析员", rolePrompt: analystRole, symbolIndex: 2),
            AgentTeamMember(name: "撰稿人", rolePrompt: writerRole, symbolIndex: 3)
        ]
    }
}

// MARK: - @提及解析

enum TeamMentionParser {
    struct Mention: Equatable {
        let memberID: UUID
        let name: String
        let range: Range<String.Index>
    }

    /// 解析 `@成员名`。按名字长度优先匹配，避免「@文献调研员」被截成「调研员」；
    /// @ 前紧跟字母/数字/._- 时视为邮箱或普通文本，不算提及。
    static func mentions(in text: String, team: AgentTeam) -> [Mention] {
        let candidates = team.members.sorted { $0.name.count > $1.name.count }
        guard !candidates.isEmpty else { return [] }
        var results: [Mention] = []
        var searchStart = text.startIndex

        while searchStart < text.endIndex,
              let atRange = text.range(of: "@", range: searchStart..<text.endIndex) {
            let previous = atRange.lowerBound == text.startIndex
                ? nil : text.index(before: atRange.lowerBound)
            let looksLikeEmail = previous.map { index in
                let ch = text[index]
                return ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-"
            } ?? false

            if !looksLikeEmail {
                let afterAt = atRange.upperBound
                for member in candidates where !member.name.isEmpty {
                    if let nameRange = text.range(
                        of: member.name,
                        options: [],
                        range: afterAt..<text.endIndex
                    ), nameRange.lowerBound == afterAt {
                        if !results.contains(where: { $0.memberID == member.id }) {
                            results.append(Mention(
                                memberID: member.id,
                                name: member.name,
                                range: atRange.lowerBound..<nameRange.upperBound
                            ))
                        }
                        searchStart = nameRange.upperBound
                        break
                    }
                }
                if searchStart <= atRange.lowerBound {
                    searchStart = atRange.upperBound
                }
            } else {
                searchStart = atRange.upperBound
            }
        }
        return results.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// 去掉 @ 标记本身，保留成员名与其余文本（用于交给模型的原始任务描述）。
    static func strippingMentionMarkers(_ text: String) -> String {
        text.replacingOccurrences(of: "@", with: "")
    }
}

// MARK: - 编排计划解析

struct TeamPlanStep: Equatable {
    let memberID: UUID
    let memberName: String
    let task: String
}

enum TeamPlanParser {
    static let maxSteps = 4

    /// 从召集人文本中提取计划。支持 ```json 围栏、前后说明文字。
    /// 任何一步指向未知成员或任务为空都视为无效计划（返回 nil，由调用方退化为直接回答）。
    static func parse(_ text: String, team: AgentTeam) -> [TeamPlanStep]? {
        guard let jsonText = extractJSONObject(from: text),
              let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let rawSteps = (object["steps"] as? [Any]) ?? (object["plan"] as? [Any])
        guard let rawSteps, !rawSteps.isEmpty else { return nil }

        var steps: [TeamPlanStep] = []
        for raw in rawSteps.prefix(maxSteps + 1) {
            guard let dict = raw as? [String: Any] else { return nil }
            let name = (dict["memberName"] as? String)
                ?? (dict["member"] as? String)
                ?? (dict["agent"] as? String)
            let task = (dict["task"] as? String)
                ?? (dict["instruction"] as? String)
                ?? (dict["description"] as? String)
            guard let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let trimmedTask = task?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmedName.isEmpty, !trimmedTask.isEmpty,
                  let member = team.member(named: trimmedName),
                  !member.isConvenor else {
                return nil
            }
            if !steps.contains(where: { $0.memberID == member.id && $0.task == trimmedTask }) {
                steps.append(TeamPlanStep(memberID: member.id, memberName: member.name, task: trimmedTask))
            }
            if steps.count > maxSteps { break }
        }
        guard !steps.isEmpty else { return nil }
        return Array(steps.prefix(maxSteps))
    }

    private static func extractJSONObject(from text: String) -> String? {
        if let fenced = text.range(of: "```json"),
           let end = text.range(of: "```", range: fenced.upperBound..<text.endIndex) {
            return String(text[fenced.upperBound..<end.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let first = text.firstIndex(of: "{"),
              let last = text.lastIndex(of: "}"),
              first < last else { return nil }
        return String(text[first...last])
    }

    static func plannerSystemPrompt(team: AgentTeam) -> String {
        let roster = team.members.map { member in
            "- \(member.name)\(member.isConvenor ? "（召集人，不要把任务分派给 TA）" : "")：\(member.rolePrompt)"
        }.joined(separator: "\n")
        return """
        你是研究团体的召集人，现在只负责制定分派计划，不直接执行任务。
        可用成员：
        \(roster)

        只输出一个 JSON 对象，不要输出额外解释，格式：
        {"steps":[{"member":"成员名","task":"交给该成员的具体任务"}]}

        规则：
        1. 最多 \(maxSteps) 步，每一步都必须指向上面列出的非召集人成员。
        2. task 要自包含、具体，写清要做什么以及需要什么产出。
        3. 只分派给与任务匹配的成员；简单问题可以输出 {"steps":[]}，由你直接回答。
        4. 不要编造成员，不要输出 JSON 以外的内容。
        """
    }

    static func memberInstruction(for step: TeamPlanStep, originalTask: String, stepIndex: Int, total: Int) -> String {
        """
        你正在以「\(step.memberName)」身份参与团队协作（第 \(stepIndex + 1)/\(total) 步）。
        用户的原始任务：\(originalTask)

        召集人分配给你的当前子任务：\(step.task)

        要求：只完成自己的子任务并给出可直接被召集人引用的结果；不要替其他成员发言，不要重复已有结论。
        此前其他成员的发言会以【成员名】标注在对话历史中；引用其结果时保持准确。
        """
    }

    static func mentionInstruction(members: [AgentTeamMember], originalTask: String) -> String {
        let names = members.map(\.name).joined(separator: "、")
        return """
        你正在以「\(names)」身份回应被 @ 的请求。
        用户的原始消息：\(originalTask)
        只从你的专业分工出发回答；不要替其他成员编造结果。
        """
    }

    static func convenorSummaryInstruction(originalTask: String) -> String {
        """
        所有计划内成员均已完成各自发言。请以召集人身份汇总他们的真实结果，回答用户的原始任务：
        \(originalTask)

        要求：保留有证据支撑的结论与分歧，明确指出未核实/未读取全文的部分；不要新增成员未曾提供的事实、数字或引用。
        """
    }
}
