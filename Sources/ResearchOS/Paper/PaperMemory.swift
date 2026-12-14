import Foundation

enum PaperMemory {
    static let fileName = "PROJECT_MEMORY.md"

    static func contextBlock(for paper: ResearchPaper?) -> String? {
        guard let paper else { return nil }
        let pending = paper.gates.filter { $0.decision == .pending }.map(\.gateID.title)
        return """
        当前 SCI 论文项目：\(paper.title)
        研究类型：\(paper.researchType.title)；阶段：\(paper.currentStage.title)
        假说：\(paper.hypotheses.first?.statement ?? "待确认")
        待决质量门：\(pending.joined(separator: "、"))
        最新产物：\(paper.artifacts.suffix(8).map { "\($0.nodeID) \($0.title) v\($0.version)" }.joined(separator: "；"))
        下一步：\(nextAction(paper))
        你可以解释当前节点、证据和下一步，但不能替用户批准质量门、确认作者贡献或宣称外部投稿/审稿状态。
        """
    }

    static func render(_ paper: ResearchPaper) -> String {
        let pendingGates = paper.gates.filter { $0.decision == .pending }.map { "\($0.gateID.id) \($0.gateID.title)" }
        let openIssues = paper.reviewIssues.filter { $0.status == "open" }.count
        let activeResponses = paper.submissions.flatMap(\.rounds).flatMap { round in
            round.comments.filter { comment in
                !(round.responses.first { $0.commentID == comment.id }?.isClosed ?? false)
            }
        }.count
        let latestManuscript = paper.manuscripts.first?.revisions.max(by: { $0.version < $1.version })
        let artifacts = paper.artifacts.suffix(10).map { "- \($0.nodeID.isEmpty ? "未分节点" : $0.nodeID) · \($0.title) v\($0.version) · \($0.status) · \($0.needsRecheck ? "待复核" : "无需失效标记")" }
        let next = nextAction(paper)
        return """
        # Paper 项目接力记忆

        <!-- aetheris:paper:\(paper.id.uuidString) -->
        > 仅保存研究接力所需摘要，不含密钥、完整私有对话或未授权外部内容。由 Aetheris 在 Paper 状态变更时更新。

        ## 当前研究

        - 标题：\(paper.title)
        - 类型：\(paper.researchType.title)；领域：\(paper.field.isEmpty ? "未填写" : paper.field)
        - 阶段：\(paper.currentStage.phaseNumber). \(paper.currentStage.title)
        - 状态：\(paper.status.rawValue)
        - Mission 轮次：\(paper.missionIDs.count)；当前 Mission：\(paper.activeMissionID?.uuidString ?? "无")
        - 研究假说：\(paper.hypotheses.first?.statement ?? "待确认")
        - 最新稿件：\(latestManuscript.map { "v\($0.version) (\($0.label)) · \($0.sections.count) 节" } ?? "尚未建立正式 Manuscript")

        ## 待决事项

        - 待处理质量门：\(pendingGates.isEmpty ? "无" : pendingGates.joined(separator: "；"))
        - 未关闭内审问题：\(openIssues)
        - 未闭环审稿意见：\(activeResponses)
        - 下一步：\(next)

        ## 最近产物版本

        \(artifacts.isEmpty ? "暂无登记版本。" : artifacts.joined(separator: "\n"))

        ## 人工责任边界

        质量门、数据排除、作者贡献/投稿同意、编辑决定、审稿闭环、Proof 和 DOI 必须由用户或明确授权的真人确认。Agent 或 Mission 成功只产生候选产物，不自动改变外部投稿状态。
        """
    }

    static func nextAction(_ paper: ResearchPaper) -> String {
        if let gate = paper.gates.first(where: { $0.gateID.stage == paper.currentStage && $0.decision == .pending }) {
            return "核对 \(gate.gateID.id) 的检查项与证据，必要时人工核验；不能由 Agent 代批。"
        }
        if paper.currentStage == .submission {
            return "逐条补齐审稿回复、修改/证据定位与作者确认；外部状态以期刊原文为准。"
        }
        if paper.currentStage == .publication {
            return "逐项处理 Proof 差异，再登记经可靠来源确认的 DOI/卷期。"
        }
        return "从当前阶段选择一个节点启动 Mission，或直接在论文工作区登记/核验产物。"
    }
}
