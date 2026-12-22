import Foundation

/// 把自然语言研究意图映射为可执行步骤。
/// 优先使用模型返回的 JSON；无可用模型、超时或解析失败时退回本地关键词规划，
/// 保证"说一句话生成步骤链"在离线状态也有真实、可编辑的结果。
@MainActor
enum WorkflowStepPlanner {
    struct Step: Equatable {
        var kind: String
        var title: String
        var note: String
    }

    enum PlannerError: LocalizedError {
        case emptyRequest

        var errorDescription: String? {
            switch self {
            case .emptyRequest: "先用一句话描述你想完成的研究。"
            }
        }
    }

    private static let allowedKinds: Set<String> = [
        "project_input", "text_input", "read_papers", "read_dataset",
        "literature_search", "agent_analysis", "dataset_analysis",
        "chemistry_descriptors", "condition", "checkpoint",
        "report_output", "note_approval"
    ]

    // MARK: - 本地兜底

    /// 纯函数关键词规划，便于测试。只选择注册表中真实存在的节点。
    static func localPlan(for request: String) -> [Step] {
        let text = request.lowercased()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        func contains(_ words: [String]) -> Bool {
            words.contains { text.contains($0) }
        }

        var steps: [Step] = [
            Step(kind: "project_input", title: "准备研究资料",
                 note: "汇总当前项目的论文、数据集与研究问题，作为后续步骤的输入。")
        ]

        if contains(["检索", "搜索", "调研", "文献", "review", "search", "literature"]) {
            if contains(["检索", "搜索", "查找", "crossref"]) {
                steps.append(Step(kind: "literature_search", title: "检索文献",
                                  note: "按研究问题在 Crossref 检索题录，保留可核实的来源。"))
            }
            steps.append(Step(kind: "read_papers", title: "读取论文",
                              note: "读取入选 PDF 的正文与页码引用，只记录能核实的内容。"))
        }

        if contains(["数据", "csv", "统计", "质量", "dataset", "分析"]) {
            steps.append(Step(kind: "read_dataset", title: "检查数据",
                              note: "核对字段、缺失值、重复行与数据类型，不修改原始数据。"))
            if contains(["统计", "分析", "指标", "图表", "dataset_analysis"]) {
                steps.append(Step(kind: "dataset_analysis", title: "统计与图表",
                                  note: "基于已确认的数据计算指标并生成图表，记录所用数据版本。"))
            }
        }

        if contains(["分子", "smiles", "化学", "描述符", "chemistry"]) {
            steps.append(Step(kind: "chemistry_descriptors", title: "计算分子描述符",
                              note: "对给定 SMILES 计算描述符，保留输入与结果文件。"))
        }

        if contains(["条件", "分支", "如果", "判断"]) {
            steps.append(Step(kind: "condition", title: "按条件分支",
                              note: "根据上游结果选择后续路径；条件不满足时走另一分支。"))
        }

        steps.append(Step(kind: "agent_analysis", title: "综合分析",
                          note: "比较证据、方法与局限，结论必须能追溯到上游资料；缺失证据要明确写出。"))

        if contains(["笔记", "记录", "notes"]) {
            steps.append(Step(kind: "note_approval", title: "写入研究笔记",
                              note: "把分析结论整理成笔记草稿，经你确认后再保存。"))
        }

        steps.append(Step(kind: "report_output", title: "生成报告",
                          note: "把分析、表格与引用整理成报告产物，供你核对与导出。"))
        return deduplicated(steps)
    }

    private static func deduplicated(_ steps: [Step]) -> [Step] {
        var seen = Set<String>()
        return steps.filter { step in
            // 同一 kind 只保留一次，避免"数据"等关键词重复命中造成冗余步骤。
            guard !seen.contains(step.kind) else { return false }
            seen.insert(step.kind)
            return true
        }
    }

    /// 节点没有自定义说明时，折叠步骤卡上显示的一句话。
    static func defaultNote(for kind: String) -> String {
        switch kind {
        case "project_input": "带入当前项目的论文、数据集与研究问题"
        case "text_input": "提供一段文字或研究要求"
        case "read_papers": "读取 PDF 正文与页码引用"
        case "read_dataset": "核对字段、缺失值与数据类型"
        case "literature_search": "检索可核实的公开文献题录"
        case "agent_analysis": "综合上游资料分析，保留证据出处"
        case "dataset_analysis": "计算统计指标并生成图表"
        case "chemistry_descriptors": "计算分子描述符"
        case "condition": "按条件选择后续路径"
        case "checkpoint": "暂停，由你核对或补充指导"
        case "report_output": "整理分析、表格与引用，生成报告"
        case "note_approval": "生成笔记草稿，确认后保存"
        case "mission_code": "执行研究代码并收集图表"
        case "mission_evidence": "汇总可追溯的证据矩阵"
        case "mission_archive": "打包代码与结果"
        case "mission_manifest": "汇总交付文件清单"
        case "mission_export": "生成完整交付包"
        default: "配置并执行这一步"
        }
    }

    // MARK: - 模型规划

    /// 有可用模型时请求 JSON 步骤数组；任何失败都由调用方退回 localPlan。
    static func modelPlan(for request: String, router: ModelRouter) async throws -> [Step] {
        let task = MissionTask(title: "规划研究步骤", kind: .plan, instruction: request)
        let selected = try await router.client(for: task)
        let prompt = """
        你是研究工作流规划器。把用户的研究意图拆成 3–6 个可执行步骤，按执行顺序返回 JSON。
        只允许以下 kind：\(allowedKinds.sorted().joined(separator: ", "))。
        每个步骤形如 {"kind":"agent_analysis","title":"一句话标题","note":"这一步具体做什么、产出什么"}。
        规则：第一步通常是 project_input；最后一步通常是 report_output；
        不要输出无法核实的结论；不要为了凑数增加步骤；只输出 JSON 数组，不要 Markdown 代码块。
        用户意图：\(request.prefix(2000))
        """
        let turn = try await selected.client.streamTurn(
            systemPrompt: "你只输出严格 JSON 数组。",
            messages: [ModelWireMessage(role: "user", content: prompt)],
            tools: [],
            onText: { _ in }
        )
        guard let steps = parseModelSteps(turn.text), !steps.isEmpty else {
            throw PlannerError.emptyRequest
        }
        return steps
    }

    static func parseModelSteps(_ text: String) -> [Step]? {
        guard let start = text.firstIndex(of: "["),
              let end = text.lastIndex(of: "]"),
              start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }

        let steps = array.compactMap { item -> Step? in
            guard let kind = item["kind"] as? String, allowedKinds.contains(kind) else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let note = (item["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Step(
                kind: kind,
                title: String((title?.isEmpty == false ? title! : kind).prefix(40)),
                note: String((note ?? "").prefix(300))
            )
        }
        return deduplicated(steps)
    }
}
