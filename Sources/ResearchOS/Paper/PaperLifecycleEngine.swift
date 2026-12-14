import Foundation

enum PaperLifecycleError: LocalizedError, Equatable {
    case unknownGate
    case failedChecks([String])
    case unavailableChecks([String])
    case missingHumanReason
    case invalidStageTransition(PaperStage, PaperStage)
    case externalConfirmationRequired
    case missingReviewOriginalText
    case incompleteResponses([String])
    case missingProofResolution

    var errorDescription: String? {
        switch self {
        case .unknownGate: "找不到对应质量门。"
        case .failedChecks(let titles): "存在失败检查，不能通过：\(titles.joined(separator: "、"))"
        case .unavailableChecks(let titles): "关键检查尚未核验：\(titles.joined(separator: "、"))"
        case .missingHumanReason: "接受警告、不适用或未知项时必须填写人工理由。"
        case .invalidStageTransition(let from, let to): "不能从「\(from.title)」直接跳到「\(to.title)」。"
        case .externalConfirmationRequired: "该状态只能由用户确认的外部事实推进。"
        case .missingReviewOriginalText: "保存审稿状态前必须保留意见原文或可靠来源附件。"
        case .incompleteResponses(let ids): "仍有审稿意见未闭环：\(ids.joined(separator: "、"))"
        case .missingProofResolution: "仍有 Proof 差异未处理。"
        }
    }
}

/// Pure, non-model state transitions. Agents may propose checks, but only a
/// human decision method can approve a gate or record an external fact.
enum PaperLifecycleEngine {
    static let orderedStages = PaperStage.allCases

    static func canMove(from: PaperStage, to: PaperStage) -> Bool {
        guard let fromIndex = orderedStages.firstIndex(of: from),
              let toIndex = orderedStages.firstIndex(of: to) else { return false }
        if toIndex == fromIndex + 1 { return true }
        // Explicit reopen/redirect may move backwards. Forward skips require a
        // separate template applicability decision, not this general path.
        return toIndex < fromIndex
    }

    static func move(_ paper: inout ResearchPaper, to target: PaperStage, reason: String) throws {
        guard canMove(from: paper.currentStage, to: target) else {
            throw PaperLifecycleError.invalidStageTransition(paper.currentStage, target)
        }
        let old = paper.currentStage
        if let oldIndex = paper.stageRecords.firstIndex(where: { $0.stage == old }) {
            if target.rawValue < old.rawValue { paper.stageRecords[oldIndex].status = .changesRequested }
        }
        paper.currentStage = target
        if let targetIndex = paper.stageRecords.firstIndex(where: { $0.stage == target }),
           paper.stageRecords[targetIndex].status == .notStarted {
            paper.stageRecords[targetIndex].status = .inProgress
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: target.rawValue < old.rawValue ? "stage_reopened" : "stage_entered",
            title: target.rawValue < old.rawValue ? "回流到\(target.title)" : "进入\(target.title)",
            detail: reason
        ))
        paper.updatedAt = Date()
    }

    static func updateCheck(
        _ check: GateCheck,
        gate: PaperGateID,
        paper: inout ResearchPaper
    ) throws {
        guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }),
              let checkIndex = paper.gates[index].checks.firstIndex(where: { $0.id == check.id }) else {
            throw PaperLifecycleError.unknownGate
        }
        paper.gates[index].checks[checkIndex] = check
        paper.updatedAt = Date()
    }

    static func verifyManually(checkID: UUID, gate: PaperGateID, paper: inout ResearchPaper) throws {
        guard let gateIndex = paper.gates.firstIndex(where: { $0.gateID == gate }),
              let checkIndex = paper.gates[gateIndex].checks.firstIndex(where: { $0.id == checkID }) else {
            throw PaperLifecycleError.unknownGate
        }
        paper.gates[gateIndex].checks[checkIndex].humanVerified = true
        paper.gates[gateIndex].checks[checkIndex].evidenceRefs.append("manual://\(Date().timeIntervalSince1970)")
        paper.updatedAt = Date()
    }

    @discardableResult
    static func advanceAfterApproval(gate: PaperGateID, paper: inout ResearchPaper) throws -> PaperStage? {
        guard let index = orderedStages.firstIndex(of: gate.stage), index + 1 < orderedStages.count else { return nil }
        let next = orderedStages[index + 1]
        try move(&paper, to: next, reason: "质量门 \(gate.rawValue.uppercased()) 已批准，进入下一阶段")
        return next
    }

    static func requestChanges(
        gate: PaperGateID,
        comment: String,
        decidedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws {
        guard !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PaperLifecycleError.missingHumanReason
        }
        try decide(gate: gate, decision: .changesRequested, comment: comment, decidedBy: decidedBy, paper: &paper)
    }

    static func approve(
        gate: PaperGateID,
        comment: String,
        decidedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws {
        guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }) else {
            throw PaperLifecycleError.unknownGate
        }
        let record = paper.gates[index]
        let failures = record.checks.filter { $0.automaticResult == .fail }.map(\.title)
        guard failures.isEmpty else { throw PaperLifecycleError.failedChecks(failures) }

        let warnings = record.checks.filter { $0.automaticResult == .warn }.map(\.title)
        if !warnings.isEmpty && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PaperLifecycleError.missingHumanReason
        }

        let unresolved = record.checks.filter {
            $0.automaticResult == .unavailable && $0.evidenceRefs.isEmpty && !$0.humanVerified
        }
        if !unresolved.isEmpty {
            throw PaperLifecycleError.unavailableChecks(unresolved.map(\.title))
        }
        let needsReason = record.checks.contains {
            $0.automaticResult == .warn
                || $0.automaticResult == .unavailable
                || $0.automaticResult == .notApplicable
        }
        if needsReason && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PaperLifecycleError.missingHumanReason
        }
        try decide(gate: gate, decision: .approved, comment: comment, decidedBy: decidedBy, paper: &paper)
        if let stageIndex = paper.stageRecords.firstIndex(where: { $0.stage == gate.stage }) {
            paper.stageRecords[stageIndex].status = .passed
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "gate_approved",
            title: "\(gate.title)已由人工批准",
            detail: comment
        ))
    }

    private static func decide(
        gate: PaperGateID,
        decision: GateDecision,
        comment: String,
        decidedBy: String,
        paper: inout ResearchPaper
    ) throws {
        guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }) else {
            throw PaperLifecycleError.unknownGate
        }
        paper.gates[index].decision = decision
        paper.gates[index].decisionComment = comment
        paper.gates[index].decidedBy = decidedBy
        paper.gates[index].decidedAt = Date()
        paper.gates[index].version += 1
        paper.updatedAt = Date()
    }

    // MARK: External submission facts

    static func registerSubmission(
        journalName: String,
        revisionID: UUID,
        packageArtifactID: UUID?,
        paper: inout ResearchPaper
    ) {
        var submission = SubmissionRecord(journalName: journalName)
        submission.manuscriptRevisionID = revisionID
        submission.packageArtifactID = packageArtifactID
        submission.status = .ready
        paper.submissions.insert(submission, at: 0)
        paper.auditEvents.append(PaperAuditEvent(
            kind: "submission_package_ready", title: "已登记待投稿包：\(journalName)"
        ))
    }

    static func confirmSubmitted(
        submissionID: UUID,
        externalManuscriptID: String,
        date: Date = Date(),
        paper: inout ResearchPaper
    ) throws {
        guard let index = paper.submissions.firstIndex(where: { $0.id == submissionID }) else {
            throw PaperLifecycleError.externalConfirmationRequired
        }
        paper.submissions[index].status = .submitted
        paper.submissions[index].submittedAt = date
        paper.submissions[index].externalManuscriptID = externalManuscriptID
        paper.submissions[index].userConfirmedSubmission = true
        paper.currentStage = .submission
        paper.auditEvents.append(PaperAuditEvent(
            kind: "submitted_external_fact",
            title: "用户确认已投稿",
            detail: externalManuscriptID
        ))
    }

    static func registerEditorialDecision(
        submissionID: UUID,
        kind: SubmissionStatus,
        detail: String,
        sourceArtifactID: UUID?,
        userConfirmed: Bool,
        paper: inout ResearchPaper
    ) throws {
        guard userConfirmed else { throw PaperLifecycleError.externalConfirmationRequired }
        guard let index = paper.submissions.firstIndex(where: { $0.id == submissionID }) else {
            throw PaperLifecycleError.externalConfirmationRequired
        }
        let decision = SubmissionDecision(kind: kind.rawValue, userConfirmed: true)
        var stored = decision
        stored.detail = detail
        stored.sourceArtifactID = sourceArtifactID
        paper.submissions[index].decisions.append(stored)
        paper.submissions[index].status = kind
        if kind == .accepted {
            paper.currentStage = .publication
        } else if kind == .rejected {
            paper.status = .rejected
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "editorial_decision_confirmed", title: "已登记编辑决定：\(kind.rawValue)", detail: detail
        ))
    }

    // MARK: Review closure

    static func canCloseReviewRound(_ round: ReviewRound) -> [String] {
        round.comments.compactMap { comment in
            guard let response = round.responses.first(where: { $0.commentID == comment.id }) else {
                return String(comment.originalText.prefix(24))
            }
            let hasReply = !response.responseFinal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !response.responseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let hasLocator = !response.sectionLocators.isEmpty || !response.evidenceArtifactVersionIDs.isEmpty
            let confirmed = response.authorStatus == .confirmed || response.authorStatus == .cannotFulfillExplained
            let explainedCannotFulfill = response.disposition != .cannotFulfill
                || response.authorStatus == .cannotFulfillExplained
            return hasReply && hasLocator && confirmed && explainedCannotFulfill && response.isClosed
                ? nil : String(comment.originalText.prefix(24))
        }
    }

    static func closeReviewRound(submissionID: UUID, roundID: UUID, paper: inout ResearchPaper) throws {
        guard let submissionIndex = paper.submissions.firstIndex(where: { $0.id == submissionID }),
              let roundIndex = paper.submissions[submissionIndex].rounds.firstIndex(where: { $0.id == roundID }) else {
            throw PaperLifecycleError.incompleteResponses(["找不到审稿轮次"])
        }
        let missing = canCloseReviewRound(paper.submissions[submissionIndex].rounds[roundIndex])
        guard missing.isEmpty else { throw PaperLifecycleError.incompleteResponses(missing) }
        let gateIndex = paper.gates.firstIndex(where: { $0.gateID == .g5 })
        if let gateIndex {
            paper.gates[gateIndex].decision = .approved
            paper.gates[gateIndex].decidedBy = "本地用户"
            paper.gates[gateIndex].decidedAt = Date()
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "review_round_closed", title: "返修轮次已关闭", detail: "所有意见均有回复、定位与作者确认"
        ))
    }
}
