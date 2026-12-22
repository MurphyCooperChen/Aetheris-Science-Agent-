import Foundation

struct PaperDecisionGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let nodeIDs: [String]
    let checks: [GateCheck]

    var hasFailure: Bool {
        checks.contains { $0.automaticResult == .fail || $0.effectiveResult == .fail }
    }

    var hasUnresolved: Bool {
        checks.contains { $0.effectiveResult == .unavailable && !$0.hasCurrentHumanDecision }
    }

    /// Key checks are always rendered. The remaining original checks are only
    /// folded visually; they are retained in `checks` and remain expandable.
    var prominentChecks: [GateCheck] {
        let key = checks.filter {
            $0.automaticResult == .fail || $0.effectiveResult == .fail
                || $0.effectiveResult == .warn
                || $0.notApplicableSourceNodeID != nil
        }
        if !key.isEmpty { return key }
        return Array(checks.prefix(1))
    }

    var foldedCheckCount: Int {
        max(0, checks.count - prominentChecks.count)
    }
}

/// Pure projection for the gate card. Decision groups are navigation and
/// disclosure only: no check is deleted, and failures are always prominent.
enum PaperGateDecisionEngine {
    static func groups(for gate: PaperGateID, paper: ResearchPaper) -> [PaperDecisionGroup] {
        let checks = paper.gate(gate)?.checks ?? []
        let nodeOrder = PaperTemplatePlanner.gateNodeIDs(gate)
        var nodeIDs = nodeOrder.filter { node in checks.contains { $0.nodeID == node } }
        for check in checks where !check.nodeID.isEmpty && !nodeIDs.contains(check.nodeID) {
            nodeIDs.append(check.nodeID)
        }
        if checks.contains(where: { $0.nodeID.isEmpty }) { nodeIDs.append("") }

        var groups = nodeIDs.map { nodeID in
            let nodeChecks = checks.filter { $0.nodeID == nodeID }
            let title = nodeID.isEmpty
                ? "其他检查"
                : [nodeID, PaperNodeCatalog.definition(nodeID)?.title].compactMap { $0 }.joined(separator: " · ")
            return PaperDecisionGroup(id: "node-\(nodeID.isEmpty ? "other" : nodeID)", title: title, nodeIDs: [nodeID], checks: nodeChecks)
        }.filter { !$0.checks.isEmpty }

        if groups.isEmpty {
            return [PaperDecisionGroup(id: "empty", title: "尚无检查", nodeIDs: [], checks: [])]
        }

        while groups.count > 5 {
            var bestIndex = 0
            var bestCount = Int.max
            for index in 0..<(groups.count - 1) {
                let count = groups[index].checks.count + groups[index + 1].checks.count
                if count < bestCount { bestCount = count; bestIndex = index }
            }
            let left = groups[bestIndex], right = groups[bestIndex + 1]
            groups[bestIndex] = PaperDecisionGroup(
                id: left.id + "+" + right.id,
                title: left.title + " / " + right.title,
                nodeIDs: left.nodeIDs + right.nodeIDs,
                checks: left.checks + right.checks
            )
            groups.remove(at: bestIndex + 1)
        }

        while groups.count < 3, let largest = groups.enumerated().max(by: { $0.element.checks.count < $1.element.checks.count }),
              largest.element.checks.count > 1 {
            let index = largest.offset
            let group = groups[index]
            let split = max(1, group.checks.count / 2)
            let first = Array(group.checks.prefix(split))
            let second = Array(group.checks.suffix(from: split))
            groups[index] = PaperDecisionGroup(
                id: group.id + "-a", title: group.title + "（一）",
                nodeIDs: group.nodeIDs, checks: first
            )
            groups.insert(PaperDecisionGroup(
                id: group.id + "-b", title: group.title + "（二）",
                nodeIDs: group.nodeIDs, checks: second
            ), at: index + 1)
        }
        return groups
    }

    static func blockers(for gate: PaperGateID, paper: ResearchPaper) -> [String] {
        (paper.gate(gate)?.checks ?? []).compactMap { check in
            if check.automaticResult == .fail || check.effectiveResult == .fail {
                return "失败：\(check.title)"
            }
            if check.effectiveResult == .unavailable
                && !check.hasCurrentHumanDecision
                && !check.evidenceRefs.contains(where: { !$0.hasPrefix("structured://") && !$0.hasPrefix("relevance://") }) {
                return "缺少证据：\(check.title)"
            }
            if check.effectiveResult == .warn
                && check.humanReason.isEmpty && (paper.gate(gate)?.decisionComment ?? "").isEmpty {
                return "警告需要理由：\(check.title)"
            }
            return nil
        }
    }
}

/// Maps objective structured records to automatic evidence. Scientific
/// sufficiency, author consent and gate approval still require a human.
enum PaperStructuredEvidenceEngine {
    private struct Evaluation {
        let passed: Bool
        let detail: String
        let reference: String
    }

    static func prepare(paper: inout ResearchPaper) {
        guard !paper.isReadOnlyPublished else { return }
        prepareG1(&paper)
        prepareG2(&paper)
        prepareG3(&paper)
        prepareG5(&paper)
    }

    static func prepareG5EvidenceOnly(_ paper: inout ResearchPaper) {
        guard !paper.isReadOnlyPublished else { return }
        prepareG5(&paper)
    }

    static func prepareG3EvidenceOnly(_ paper: inout ResearchPaper) {
        guard !paper.isReadOnlyPublished else { return }
        prepareG3(&paper)
    }

    private static func prepareG1(_ paper: inout ResearchPaper) {
        let snapshot = paper
        apply(.g1, node: "N01", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(!snapshot.gaps.contains { meaningful($0.statement) } ? false : snapshot.hypotheses.contains { meaningful($0.statement) },
                                  "研究问题/假说与缺口的结构化记录", "structured://g1/N01/problem")
            case 1:
                return evaluation(snapshot.gaps.contains { !$0.evidenceSourceIDs.isEmpty },
                                  "缺口已关联来源 ID", "structured://g1/N01/sources")
            default:
                return evaluation(!snapshot.feasibilityRisks.isEmpty || !snapshot.sourceLeads.isEmpty,
                                  "来源线索或初步风险已登记", "structured://g1/N01/risks")
            }
        }
        apply(.g1, node: "N02", paper: &paper) { index in
            switch index {
            case 0:
                let searches = snapshot.literatureSearches
                let complete = searches.contains {
                    meaningful($0.database) && meaningful($0.query) && $0.searchedAt.timeIntervalSince1970 > 0
                }
                return evaluation(complete, "检索数据库、检索式与时间记录", "structured://g1/N02/search")
            case 1:
                return evaluation(snapshot.gaps.contains { !$0.evidenceSourceIDs.isEmpty },
                                  "研究缺口与文献来源关联", "structured://g1/N02/gaps")
            default:
                return evaluation(snapshot.literatureSearches.contains { $0.includedCount > 0 }
                                  || snapshot.sourceLeads.contains { !$0.locator.isEmpty },
                                  "已纳入文献或可核验来源；人工抽检仍需单独判断", "structured://g1/N02/spot-check")
            }
        }
        apply(.g1, node: "N03", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(snapshot.innovations.contains { !$0.evidenceGapIDs.isEmpty },
                                  "创新点已关联证据缺口", "structured://g1/N03/evidence")
            case 1:
                return evaluation(snapshot.innovations.contains { !$0.validationPlan.isEmpty },
                                  "创新点已有验证计划", "structured://g1/N03/validation")
            default:
                return evaluation(snapshot.innovations.contains { meaningful($0.kind) },
                                  "创新类型/差异说明已登记；科学判断仍由人工完成", "structured://g1/N03/difference")
            }
        }
        apply(.g1, node: "N04", paper: &paper) { index in
            switch index {
            case 1:
                return evaluation(snapshot.candidateJournals.contains { !$0.name.isEmpty }
                                  || snapshot.journalProfiles.contains { !$0.officialURL.isEmpty && $0.retrievedAt != nil },
                                  "候选期刊或可核验官方来源", "structured://g1/N04/journals")
            case 2:
                return evaluation(snapshot.feasibilityRisks.contains { !$0.mitigation.isEmpty }
                                  || snapshot.riskContingencies.contains { !$0.alternativeMethod.isEmpty },
                                  "资源风险与缓解/备选方案", "structured://g1/N04/risks")
            default:
                return nil
            }
        }
    }

    private static func prepareG2(_ paper: inout ResearchPaper) {
        let snapshot = paper
        apply(.g2, node: "N05", paper: &paper) { index in
            guard let plan = snapshot.studyPlans.last else { return nil }
            switch index {
            case 0:
                return evaluation(meaningful(plan.controls) && meaningful(plan.primaryEndpoint) && meaningful(plan.variables),
                                  "对照、主要终点和变量已结构化记录", "structured://g2/N05/design")
            case 1:
                return evaluation(meaningful(plan.replicates) && meaningful(plan.statisticalPlan)
                                  && meaningful(plan.dataManagement),
                                  "重复、统计与数据管理方案已记录", "structured://g2/N05/analysis")
            case 2:
                return evaluation(meaningful(plan.safetyAndAccess) && plan.isFrozen && !plan.frozenBy.isEmpty,
                                  "安全/访问说明及人工冻结记录", "structured://g2/N05/frozen")
            default:
                return nil
            }
        }
        apply(.g2, node: "N06", paper: &paper) { index in
            guard let preflight = snapshot.preflightRecords.last else { return nil }
            switch index {
            case 0:
                return evaluation(meaningful(preflight.resultSummary) && !preflight.rawResultArtifactIDs.isEmpty,
                                  "预结果摘要与原始结果 Artifact 关联", "structured://g2/N06/results")
            case 2:
                let decided = preflight.humanDecision == .approved || preflight.humanDecision == .redirected
                return evaluation(decided && !preflight.decidedBy.isEmpty && preflight.decidedAt != nil
                                  && !preflight.decisionComment.isEmpty,
                                  "已有独立的人工继续/转向决定；不代替整门批准", "structured://g2/N06/human-decision")
            default:
                return nil
            }
        }
        apply(.g2, node: "N07", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(snapshot.feasibilityRisks.contains { !$0.mitigation.isEmpty && !$0.owner.isEmpty },
                                  "风险已有负责人和缓解措施", "structured://g2/N07/owners")
            case 1:
                return evaluation(snapshot.riskContingencies.contains { !$0.trigger.isEmpty && !$0.alternativeMethod.isEmpty },
                                  "风险触发条件与备选路线", "structured://g2/N07/contingencies")
            case 2:
                return evaluation(snapshot.studyPlans.last.map { meaningful($0.validationAndVerification) } ?? false,
                                  "补充验证与方案一致性说明", "structured://g2/N07/validation")
            default:
                return nil
            }
        }
    }

    private static func prepareG3(_ paper: inout ResearchPaper) {
        let snapshot = paper
        apply(.g3, node: "N08", paper: &paper) { index in
            let raw = snapshot.artifacts.filter { $0.role == .rawData }
            switch index {
            case 0:
                return evaluation(raw.contains { ($0.isFrozen || $0.isOriginalReadOnly) && !$0.sha256.isEmpty },
                                  "原始数据只读/冻结且有 SHA-256", "structured://g3/N08/read-only")
            case 1:
                return evaluation(raw.contains { hasAcquisitionMetadata($0) },
                                  "来源、设备/代码版本、参数与操作者元数据", "structured://g3/N08/metadata")
            case 2:
                return evaluation(snapshot.qualityControls.contains { $0.passed != nil && !$0.checks.isEmpty }
                                  || raw.contains { $0.byteCount > 0 },
                                  "完整性/质控记录或非空原始文件", "structured://g3/N08/integrity")
            default:
                return nil
            }
        }
        apply(.g3, node: "N09", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(snapshot.artifacts.contains { $0.role == .cleanData && !$0.dependencyIDs.isEmpty },
                                  "清洗数据保留输入依赖，可沿版本图追溯", "structured://g3/N09/lineage")
            case 1:
                let valid = snapshot.exclusions.allSatisfy {
                    !$0.target.isEmpty && !$0.originalLocator.isEmpty && !$0.reason.isEmpty
                        && $0.approvedByHuman && $0.approvedAt != nil
                }
                return evaluation(valid, "排除记录均有目标、原位置、理由和人工批准；无排除时 vacuously 通过",
                                  "structured://g3/N09/exclusions")
            case 2:
                return evaluation(snapshot.qualityControls.contains { $0.passed != nil && !$0.checks.isEmpty },
                                  "结构化质控结果", "structured://g3/N09/qc")
            default:
                return nil
            }
        }
        apply(.g3, node: "N10", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(snapshot.statisticalResults.contains {
                    meaningful($0.method) && meaningful($0.questionOrEndpoint)
                }, "统计方法与终点已登记", "structured://g3/N10/method")
            case 1:
                return evaluation(snapshot.statisticalResults.contains {
                    meaningful($0.effectSize) && meaningful($0.confidenceInterval) && meaningful($0.sampleSize)
                }, "效应量、区间与样本量完整", "structured://g3/N10/reporting")
            case 2:
                return evaluation(snapshot.statisticalResults.contains { meaningful($0.reproducibilityLocator) }
                                  || snapshot.artifacts.contains { $0.role == .analysis && !$0.sha256.isEmpty },
                                  "分析结果定位或可复现产物哈希", "structured://g3/N10/repro")
            default:
                return nil
            }
        }
        apply(.g3, node: "N11", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(snapshot.figureChecks.contains { $0.artifactID != nil && !$0.sourceLocator.isEmpty }
                                  || snapshot.artifacts.contains { $0.role == .figure && !$0.dependencyIDs.isEmpty },
                                  "图表已关联来源定位或数据依赖", "structured://g3/N11/lineage")
            case 1:
                let complete = snapshot.figureChecks.contains {
                    !$0.sampleSize.isEmpty && !$0.errorDefinition.isEmpty
                        && !$0.unitsAndAxes.isEmpty && !$0.statisticsAndSignificance.isEmpty
                }
                return evaluation(complete, "样本数、误差、单位与统计标注完整", "structured://g3/N11/labels")
            default:
                return nil
            }
        }
        apply(.g3, node: "N12", paper: &paper) { index in
            switch index {
            case 0:
                return evaluation(!snapshot.claims.isEmpty && snapshot.claims.allSatisfy { !$0.evidenceLinks.isEmpty },
                                  "主张均有证据链接", "structured://g3/N12/claims")
            case 1:
                return evaluation(snapshot.storylines.last.map {
                    meaningful($0.problem) && meaningful($0.gap) && meaningful($0.approach) && meaningful($0.evidence)
                } ?? false, "Storyline 问题、缺口、思路与证据完整", "structured://g3/N12/storyline")
            case 2:
                return evaluation(snapshot.storylines.last.map { meaningful($0.significanceAndLimits) } ?? false,
                                  "意义、局限和替代解释位置已记录", "structured://g3/N12/limits")
            default:
                return nil
            }
        }
    }

    private static func prepareG5(_ paper: inout ResearchPaper) {
        let snapshot = paper
        apply(.g5, node: "N22", paper: &paper) { index in
            guard let submission = snapshot.submissions.first else { return nil }
            switch index {
            case 0:
                let package = snapshot.artifacts.first { $0.id == submission.packageArtifactID }
                return evaluation(package?.isFrozen == true && !package!.sha256.isEmpty,
                                  "投稿包已冻结且有哈希清单", "structured://g5/N22/package")
            case 2:
                let truthful = !submission.userConfirmedSubmission || submission.submittedAt != nil
                return evaluation(truthful, "未确认投稿时仅保持准备状态", "structured://g5/N22/status")
            default:
                return nil
            }
        }
        apply(.g5, node: "N24", paper: &paper) { index in
            let rounds = snapshot.submissions.flatMap(\.rounds)
            switch index {
            case 0:
                return evaluation(!rounds.isEmpty && rounds.allSatisfy { round in
                    !round.comments.isEmpty && round.sourceArtifactID != nil
                        && round.comments.allSatisfy { meaningful($0.originalText) }
                }, "每轮有来源 Artifact 与完整意见原文", "structured://g5/N24/originals")
            case 1:
                return evaluation(!rounds.isEmpty && rounds.allSatisfy { !$0.comments.isEmpty },
                                  "意见已拆分为稳定评论 ID", "structured://g5/N24/comments")
            default:
                return nil
            }
        }
        apply(.g5, node: "N25", paper: &paper) { index in
            let rounds = snapshot.submissions.flatMap(\.rounds)
            switch index {
            case 0:
                return evaluation(!rounds.isEmpty && rounds.allSatisfy { round in
                    round.comments.allSatisfy { comment in
                        round.responses.contains { $0.commentID == comment.id && meaningful($0.responseDraft + $0.responseFinal) }
                    }
                }, "每条意见均有回复/处理方案", "structured://g5/N25/responses")
            case 1:
                let valid = rounds.allSatisfy { round in
                    round.responses.allSatisfy { response in
                        response.disposition != .cannotFulfill
                            || (response.authorStatus == .cannotFulfillExplained && meaningful(response.responseFinal))
                    }
                }
                return evaluation(valid, "无法满足的请求有明确解释", "structured://g5/N25/cannot-fulfill")
            default:
                return nil
            }
        }
        apply(.g5, node: "N26", paper: &paper) { index in
            switch index {
            case 0:
                let responses = snapshot.submissions.flatMap(\.rounds).flatMap(\.responses)
                return evaluation(!responses.isEmpty && responses.allSatisfy {
                    !$0.sectionLocators.isEmpty && !$0.evidenceArtifactVersionIDs.isEmpty && $0.revisionID != nil
                }, "回复关联章节、证据版本与稿件修订", "structured://g5/N26/traceability")
            default:
                return nil
            }
        }
        apply(.g5, node: "N27", paper: &paper) { index in
            switch index {
            case 0:
                let rounds = snapshot.submissions.flatMap(\.rounds)
                let closed = !rounds.isEmpty && rounds.allSatisfy {
                    PaperReviewEngine.missingClosure(for: $0).isEmpty
                }
                return evaluation(closed, "本轮回复满足作者确认、定位与关闭要求；G5 仍需单独批准",
                                  "structured://g5/N27/closed")
            case 1:
                let decisions = snapshot.submissions.flatMap(\.decisions)
                return evaluation(!decisions.isEmpty && decisions.allSatisfy(\.userConfirmed),
                                  "编辑决定均有用户确认", "structured://g5/N27/external")
            default:
                return nil
            }
        }
    }

    private static func apply(
        _ gate: PaperGateID,
        node: String,
        paper target: inout ResearchPaper,
        evaluator: (Int) -> Evaluation?
    ) {
        guard let gateIndex = target.gates.firstIndex(where: { $0.gateID == gate }) else { return }
        let indices = target.gates[gateIndex].checks.indices.filter {
            target.gates[gateIndex].checks[$0].nodeID == node
        }
        for (offset, checkIndex) in indices.enumerated() {
            guard target.gates[gateIndex].checks[checkIndex].notApplicableSourceNodeID == nil,
                  let result = evaluator(offset) else { continue }
            if result.passed {
                target.gates[gateIndex].checks[checkIndex].automaticResult = .pass
                target.gates[gateIndex].checks[checkIndex].evidenceInvalidatedAt = nil
            } else if target.gates[gateIndex].checks[checkIndex].automaticResult != .fail {
                // Never erase an existing hard failure merely because a
                // structured record is currently incomplete.
                target.gates[gateIndex].checks[checkIndex].automaticResult = .unavailable
            }
            target.gates[gateIndex].checks[checkIndex].detail = result.detail
            var refs = target.gates[gateIndex].checks[checkIndex].evidenceRefs
            if !refs.contains(result.reference) { refs.append(result.reference) }
            target.gates[gateIndex].checks[checkIndex].evidenceRefs = refs
        }
    }

    private static func evaluation(_ passed: Bool, _ detail: String, _ reference: String) -> Evaluation {
        Evaluation(passed: passed, detail: detail, reference: reference)
    }

    private static func meaningful(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func hasAcquisitionMetadata(_ artifact: ArtifactVersion) -> Bool {
        guard !artifact.acquisitionMetadata.isEmpty else { return false }
        let keys = Set(artifact.acquisitionMetadata.keys.map { $0.lowercased() })
        let hasSource = keys.contains { ["source", "来源", "instrument", "device", "codeVersion", "设备", "代码版本"].contains($0) }
        let hasParameters = keys.contains { ["parameters", "params", "参数"].contains($0) }
        let hasOperator = keys.contains { ["operator", "author", "操作者", "记录人"].contains($0) }
        return hasSource && hasParameters && hasOperator
    }
}
