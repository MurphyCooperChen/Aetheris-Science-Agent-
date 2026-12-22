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
    case publishedPaperFrozen
    case invalidHumanDecision
    case invalidRelevanceReason
    case missingPublicationConfirmation
    case missingPublicationLocation
    case invalidPublicationIdentifier
    case unknownReviewRound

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
        case .publishedPaperFrozen: "该论文已发表并冻结；请开启发表后修订分支，不能直接修改正文或质量门。"
        case .invalidHumanDecision: "人工检查结论只能是通过、警告、失败或不适用；自动证据不能代替人工结论。"
        case .invalidRelevanceReason: "将节点标为不适用时必须填写具体理由；optional 不会自动免除出口检查。"
        case .missingPublicationConfirmation: "登记发表必须由用户确认期刊已正式发表。"
        case .missingPublicationLocation: "请填写期刊，以及 DOI 或正式归档 URL，并补充可获得的卷期/页码等出版定位。"
        case .invalidPublicationIdentifier: "DOI 或正式归档 URL 格式无效；格式校验不代表已核实注册。"
        case .unknownReviewRound: "找不到对应审稿轮次。"
        }
    }
}

/// Pure, non-model state transitions. Agents may propose checks, but only a
/// human decision method can approve a gate or record an external fact.
enum PaperLifecycleEngine {
    static let orderedStages = PaperStage.allCases

    static func ensureMutable(_ paper: ResearchPaper) throws {
        guard !paper.isReadOnlyPublished else { throw PaperLifecycleError.publishedPaperFrozen }
    }

    static func canMove(from: PaperStage, to: PaperStage) -> Bool {
        guard let fromIndex = orderedStages.firstIndex(of: from),
              let toIndex = orderedStages.firstIndex(of: to) else { return false }
        if toIndex == fromIndex + 1 { return true }
        // Explicit reopen/redirect may move backwards. Forward skips require a
        // separate template applicability decision, not this general path.
        return toIndex < fromIndex
    }

    static func move(_ paper: inout ResearchPaper, to target: PaperStage, reason: String) throws {
        try ensureMutable(paper)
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

    /// Replaces automatic evidence only. Callers that need a human decision
    /// must use decideCheck; this method deliberately clears stale signatures.
    static func updateCheck(
        _ check: GateCheck,
        gate: PaperGateID,
        paper: inout ResearchPaper
    ) throws {
        try ensureMutable(paper)
        guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }),
              let checkIndex = paper.gates[index].checks.firstIndex(where: { $0.id == check.id }) else {
            throw PaperLifecycleError.unknownGate
        }
        let existing = paper.gates[index].checks[checkIndex]
        var updated = check
        // This is the automatic-evidence entry point. Never accept human
        // signatures from a copied check (for example a Mission/Agent update);
        // those fields change only through decideCheck.
        updated.humanDecision = nil
        updated.humanVerified = false
        updated.humanReason = ""
        updated.humanDecidedAt = nil
        updated.decidedBy = ""
        updated.humanDecisionStaleAt = nil
        updated.humanDecisionStaleReason = ""
        if existing.hasCurrentHumanDecision || existing.humanDecision != nil {
            updated.humanDecisionStaleAt = Date()
            updated.humanDecisionStaleReason = "自动证据已更新，需人工重新核验"
        }
        paper.gates[index].checks[checkIndex] = updated
        if paper.gates[index].decision == .approved {
            paper.gates[index].decision = .pending
            paper.gates[index].decidedAt = nil
        }
        paper.updatedAt = Date()
    }

    static func decideCheck(
        checkID: UUID,
        gate: PaperGateID,
        decision: GateAutomaticResult,
        reason: String,
        decidedBy: String = "本地用户",
        date: Date = Date(),
        paper: inout ResearchPaper
    ) throws {
        try ensureMutable(paper)
        guard [.pass, .warn, .fail, .notApplicable].contains(decision) else {
            throw PaperLifecycleError.invalidHumanDecision
        }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if decision != .pass && trimmed.isEmpty { throw PaperLifecycleError.missingHumanReason }
        guard !decidedBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PaperLifecycleError.externalConfirmationRequired
        }
        guard let gateIndex = paper.gates.firstIndex(where: { $0.gateID == gate }),
              let checkIndex = paper.gates[gateIndex].checks.firstIndex(where: { $0.id == checkID }) else {
            throw PaperLifecycleError.unknownGate
        }
        var check = paper.gates[gateIndex].checks[checkIndex]
        check.humanDecision = decision
        check.humanReason = trimmed
        check.decidedBy = decidedBy
        check.humanDecidedAt = date
        check.humanDecisionStaleAt = nil
        check.humanDecisionStaleReason = ""
        check.humanVerified = decision == .pass
        if decision == .notApplicable {
            check.notApplicableReason = trimmed
            check.notApplicableSourceNodeID = check.nodeID
        }
        let reference = "manual://\(ISO8601DateFormatter().string(from: date))/\(decision.rawValue)"
        if !check.evidenceRefs.contains(reference) { check.evidenceRefs.append(reference) }
        paper.gates[gateIndex].checks[checkIndex] = check
        paper.gates[gateIndex].decision = .pending
        paper.gates[gateIndex].decidedAt = nil
        paper.updatedAt = date
        paper.auditEvents.append(PaperAuditEvent(
            kind: "gate_check_human_decision",
            title: "\(gate.id) 检查结论：\(decision.humanTitle)",
            detail: "\(check.title)；理由：\(trimmed.isEmpty ? "人工核对通过" : trimmed)；核验人：\(decidedBy)",
            nodeID: check.nodeID
        ))
    }

    /// Compatibility entry point for the original boolean action. It records
    /// an explicit human pass, never a Mission/Agent success.
    static func verifyManually(checkID: UUID, gate: PaperGateID, paper: inout ResearchPaper) throws {
        try decideCheck(
            checkID: checkID, gate: gate, decision: .pass,
            reason: "已人工核对该项证据", paper: &paper
        )
    }

    static func invalidateHumanChecks(
        nodeIDs: Set<String>,
        reason: String,
        paper: inout ResearchPaper,
        excluding checkIDs: Set<UUID> = []
    ) {
        guard !nodeIDs.isEmpty else { return }
        for gateIndex in paper.gates.indices {
            for checkIndex in paper.gates[gateIndex].checks.indices
            where nodeIDs.contains(paper.gates[gateIndex].checks[checkIndex].nodeID)
                && !checkIDs.contains(paper.gates[gateIndex].checks[checkIndex].id) {
                var check = paper.gates[gateIndex].checks[checkIndex]
                guard check.hasCurrentHumanDecision || check.humanDecision != nil else { continue }
                check.humanDecisionStaleAt = Date()
                check.humanDecisionStaleReason = reason
                check.humanVerified = false
                paper.gates[gateIndex].checks[checkIndex] = check
                if paper.gates[gateIndex].decision == .approved {
                    paper.gates[gateIndex].decision = .pending
                    paper.gates[gateIndex].decidedAt = nil
                }
            }
        }
    }

    /// Applies a node relevance decision to every exit check of that node.
    /// N/A requires a reason; optional intentionally has no automatic effect.
    static func setRelevance(
        nodeID: String,
        relevance: PaperNodeRelevance,
        reason: String,
        decidedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws {
        try ensureMutable(paper)
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if relevance == .notApplicable && trimmed.count < 4 {
            throw PaperLifecycleError.invalidRelevanceReason
        }
        var matchedStage: PaperStage?
        for stageIndex in paper.stageRecords.indices {
            guard var progress = paper.stageRecords[stageIndex].nodeProgress[nodeID] else { continue }
            progress.relevance = relevance
            progress.relevanceReason = trimmed
            progress.status = relevance == .notApplicable ? .notApplicable : .notStarted
            progress.updatedAt = Date()
            paper.stageRecords[stageIndex].nodeProgress[nodeID] = progress
            matchedStage = paper.stageRecords[stageIndex].stage
        }
        guard matchedStage != nil else { throw PaperLifecycleError.unknownGate }

        for gateIndex in paper.gates.indices {
            for checkIndex in paper.gates[gateIndex].checks.indices
            where paper.gates[gateIndex].checks[checkIndex].nodeID == nodeID {
                var check = paper.gates[gateIndex].checks[checkIndex]
                check.humanDecision = nil
                check.humanVerified = false
                check.humanReason = ""
                check.humanDecidedAt = nil
                check.decidedBy = ""
                check.humanDecisionStaleAt = nil
                check.humanDecisionStaleReason = ""
                check.relevancePropagatedAt = nil
                check.notApplicableSourceNodeID = nil
                check.notApplicableReason = ""
                if relevance == .notApplicable {
                    check.automaticResult = .notApplicable
                    check.notApplicableSourceNodeID = nodeID
                    check.notApplicableReason = trimmed
                    check.relevancePropagatedAt = Date()
                    check.detail = "节点 \(nodeID) 经人工判定不适用：\(trimmed)"
                    if !check.evidenceRefs.contains("relevance://\(nodeID)/not-applicable") {
                        check.evidenceRefs.append("relevance://\(nodeID)/not-applicable")
                    }
                } else if check.automaticResult == .notApplicable {
                    check.automaticResult = .unavailable
                    check.detail = "节点已恢复\(relevance == .optional ? "可选" : "必需")，需重新核验；旧批准不继承"
                }
                paper.gates[gateIndex].checks[checkIndex] = check
            }
            if paper.gates[gateIndex].checks.contains(where: { $0.nodeID == nodeID })
                && paper.gates[gateIndex].decision == .approved {
                paper.gates[gateIndex].decision = .pending
                paper.gates[gateIndex].decidedAt = nil
            }
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "node_relevance_changed",
            title: "\(nodeID) → \(relevance.rawValue)",
            detail: "\(trimmed)；操作人：\(decidedBy)",
            nodeID: nodeID
        ))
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
        try ensureMutable(paper)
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
        try ensureMutable(paper)
        guard !decidedBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PaperLifecycleError.externalConfirmationRequired
        }
        guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }) else {
            throw PaperLifecycleError.unknownGate
        }
        let record = paper.gates[index]
        let failures = record.checks.filter { $0.effectiveResult == .fail }.map(\.title)
        guard failures.isEmpty else { throw PaperLifecycleError.failedChecks(failures) }

        let unresolved = record.checks.filter { check in
            guard check.effectiveResult == .unavailable && !check.hasCurrentHumanDecision else { return false }
            // A structured:// reference may document why a record is still
            // incomplete; it is not evidence that the check was verified.
            return !check.evidenceRefs.contains { ref in
                !ref.hasPrefix("structured://") && !ref.hasPrefix("relevance://")
            }
        }
        if !unresolved.isEmpty {
            throw PaperLifecycleError.unavailableChecks(unresolved.map(\.title))
        }

        let gateReason = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutReason = record.checks.filter { check in
            switch check.effectiveResult {
            case .warn, .notApplicable, .unavailable:
                if check.humanDecisionStaleAt == nil
                    && !check.humanReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
                if check.relevancePropagatedAt != nil,
                   let source = check.notApplicableSourceNodeID,
                   let progress = paper.stageRecords.compactMap({ $0.nodeProgress[source] }).first,
                   progress.relevance == .notApplicable,
                   !progress.relevanceReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return false
                }
                if check.hasCurrentHumanDecision { return false }
                return gateReason.isEmpty
            case .pass, .fail:
                return false
            }
        }
        if !withoutReason.isEmpty { throw PaperLifecycleError.missingHumanReason }

        // A valid node-level N/A reason propagates to its exit checks. An
        // optional node never receives this automatic exemption.
        let invalidRelevance = record.checks.filter { check in
            guard check.effectiveResult == .notApplicable,
                  check.relevancePropagatedAt != nil,
                  let source = check.notApplicableSourceNodeID else { return false }
            guard let progress = paper.stageRecords.compactMap({ $0.nodeProgress[source] }).first else {
                return true
            }
            return progress.relevance != .notApplicable
                || progress.relevanceReason.trimmingCharacters(in: .whitespacesAndNewlines).count < 4
        }
        if !invalidRelevance.isEmpty { throw PaperLifecycleError.invalidRelevanceReason }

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
        try ensureMutable(paper)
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
        guard !paper.isReadOnlyPublished else { return }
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
        try ensureMutable(paper)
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
        try ensureMutable(paper)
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

    /// Closure only prepares G5 evidence. The sole gate approval path remains
    /// approve(gate:.g5), including its warnings/reasons and audit.
    static func closeReviewRound(submissionID: UUID, roundID: UUID, paper: inout ResearchPaper) throws {
        try ensureMutable(paper)
        guard let submissionIndex = paper.submissions.firstIndex(where: { $0.id == submissionID }),
              let roundIndex = paper.submissions[submissionIndex].rounds.firstIndex(where: { $0.id == roundID }) else {
            throw PaperLifecycleError.unknownReviewRound
        }
        let missing = canCloseReviewRound(paper.submissions[submissionIndex].rounds[roundIndex])
        guard missing.isEmpty else { throw PaperLifecycleError.incompleteResponses(missing) }
        paper.submissions[submissionIndex].rounds[roundIndex].decision = "closed"
        PaperStructuredEvidenceEngine.prepareG5EvidenceOnly(&paper)
        let decision = paper.gate(.g5)?.decision ?? .pending
        paper.auditEvents.append(PaperAuditEvent(
            kind: "review_round_closed",
            title: "返修意见材料已齐备，G5 仍待人工批准",
            detail: "所有意见均有回复、定位与作者确认；G5 当前状态：\(decision.rawValue)，未由关闭轮次自动批准"
        ))
    }

    // MARK: Publication terminal state

    struct PublicationRegistration {
        var doi: String
        var url: String
        var journalName: String
        var volume: String
        var issue: String
        var pages: String
        var articleNumber: String
        var confirmedByUser: Bool
        var archivedArtifactIDs: [UUID]

        init(
            doi: String = "",
            url: String = "",
            journalName: String,
            volume: String = "",
            issue: String = "",
            pages: String = "",
            articleNumber: String = "",
            confirmedByUser: Bool = false,
            archivedArtifactIDs: [UUID] = []
        ) {
            self.doi = doi
            self.url = url
            self.journalName = journalName
            self.volume = volume
            self.issue = issue
            self.pages = pages
            self.articleNumber = articleNumber
            self.confirmedByUser = confirmedByUser
            self.archivedArtifactIDs = archivedArtifactIDs
        }

        var hasBibliographicLocation: Bool {
            [volume, issue, pages, articleNumber].contains {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    @discardableResult
    static func registerPublished(
        _ registration: PublicationRegistration,
        date: Date = Date(),
        paper: inout ResearchPaper
    ) throws -> PublicationRecord {
        if paper.isReadOnlyPublished { throw PaperLifecycleError.publishedPaperFrozen }
        guard registration.confirmedByUser else { throw PaperLifecycleError.missingPublicationConfirmation }
        let journal = registration.journalName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !journal.isEmpty else { throw PaperLifecycleError.missingPublicationLocation }
        let rawDOI = registration.doi.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawURL = registration.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawDOI.isEmpty || !rawURL.isEmpty else { throw PaperLifecycleError.missingPublicationLocation }
        guard registration.hasBibliographicLocation else { throw PaperLifecycleError.missingPublicationLocation }
        let normalizedDOI = rawDOI.isEmpty ? "" : try PaperCompletionEngine.normalizeAndValidateDOI(rawDOI)
        if !rawURL.isEmpty {
            guard let url = URL(string: rawURL), let scheme = url.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else {
                throw PaperLifecycleError.invalidPublicationIdentifier
            }
        }
        let knownIDs = Set(paper.artifacts.map(\.id))
        let archiveIDs = Array(Set(registration.archivedArtifactIDs).filter { knownIDs.contains($0) })
        guard !archiveIDs.isEmpty else { throw PaperLifecycleError.missingPublicationLocation }

        var publication = PublicationRecord(title: paper.title, doi: normalizedDOI)
        publication.journalName = journal
        publication.volume = registration.volume
        publication.issue = registration.issue
        publication.pages = [registration.pages, registration.articleNumber]
            .filter { !$0.isEmpty }.joined(separator: " / 文章号 ")
        publication.url = rawURL
        publication.confirmedByUser = true
        publication.publicationDate = date
        publication.updatedAt = date
        if let index = paper.publications.firstIndex(where: {
            (!normalizedDOI.isEmpty && $0.doi.lowercased() == normalizedDOI)
                || (!rawURL.isEmpty && $0.url == rawURL && $0.journalName == journal)
        }) {
            publication.id = paper.publications[index].id
            paper.publications[index] = publication
        } else {
            paper.publications.append(publication)
        }

        for artifactID in archiveIDs {
            if let index = paper.artifacts.firstIndex(where: { $0.id == artifactID }) {
                paper.artifacts[index].isFrozen = true
                if paper.artifacts[index].status != .approved { paper.artifacts[index].status = .approved }
            }
        }
        let revisionIndex = try? PaperManuscriptEngine.currentRevisionIndex(paper: paper)
        if let revisionIndex, !paper.manuscripts[0].revisions[revisionIndex].isFrozen {
            paper.manuscripts[0].revisions[revisionIndex].isFrozen = true
            if let artifactID = paper.manuscripts[0].revisions[revisionIndex].artifactVersionID,
               let index = paper.artifacts.firstIndex(where: { $0.id == artifactID }) {
                paper.artifacts[index].isFrozen = true
                paper.artifacts[index].status = .approved
                if !archiveIDs.contains(artifactID) { paper.publicationArtifactIDs.append(artifactID) }
            }
        }
        paper.publicationArtifactIDs = Array(Set(paper.publicationArtifactIDs + archiveIDs))
        paper.status = .published
        paper.isPublicationFrozen = true
        paper.publishedAt = date
        paper.currentStage = .publication
        if let stageIndex = paper.stageRecords.firstIndex(where: { $0.stage == .publication }) {
            paper.stageRecords[stageIndex].status = .passed
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "paper_published_frozen",
            title: "用户确认正式发表，稿件与归档版本已冻结",
            detail: "\(journal)；DOI 仅通过格式校验，不代表已验证注册；归档 \(archiveIDs.count) 项",
            artifactIDs: paper.publicationArtifactIDs
        ))
        paper.updatedAt = date
        return publication
    }

    /// Creates a separate active Paper branch. The original aggregate and all
    /// frozen publication records are left untouched.
    static func makePostPublicationRevision(
        from original: ResearchPaper,
        reason: String,
        title: String? = nil
    ) throws -> ResearchPaper {
        guard original.isReadOnlyPublished else { throw PaperLifecycleError.missingPublicationConfirmation }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PaperLifecycleError.missingHumanReason
        }
        var branch = ResearchPaper(
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? title!.trimmingCharacters(in: .whitespacesAndNewlines) : original.title,
            researchType: original.researchType,
            field: original.field
        )
        branch.workingTitle = branch.title
        branch.branchOfPaperID = original.id
        branch.status = .active
        branch.currentStage = .storyline
        branch.missionIDs = []
        branch.activeMissionID = nil
        branch.publications = []
        branch.submissions = []
        branch.proofItems = []
        branch.isPublicationFrozen = false
        branch.publishedAt = nil
        branch.publicationArtifactIDs = []
        branch.artifacts = original.artifacts.map { artifact in
            var copy = artifact
            copy.sourcePaperID = artifact.sourcePaperID ?? original.id
            copy.paperID = branch.id
            copy.isFrozen = false
            copy.needsRecheck = true
            copy.status = .candidate
            return copy
        }
        branch.manuscripts = original.manuscripts.map { manuscript in
            var copy = manuscript
            copy.id = UUID()
            copy.currentRevisionID = nil
            copy.revisions = manuscript.revisions.map { revision in
                var copied = revision
                copied.isFrozen = false
                copied.artifactVersionID = nil
                copied.sections = revision.sections.map { section in
                    var value = section
                    value.needsRecheck = true
                    value.recheckReason = "发表后修订分支：\(reason)"
                    value.recheckedAt = nil
                    return value
                }
                return copied
            }
            if let last = copy.revisions.max(by: { $0.version < $1.version }) {
                let parent = last.id
                var draft = last
                draft.id = UUID()
                draft.version = (copy.revisions.map(\.version).max() ?? 0) + 1
                draft.parentRevisionID = parent
                draft.changeSummary = "开启发表后修订：\(reason)"
                draft.createdAt = Date()
                draft.isFrozen = false
                draft.artifactVersionID = nil
                copy.revisions.append(draft)
                copy.currentRevisionID = draft.id
            }
            return copy
        }
        branch.claims = original.claims.map { claim in
            var copy = claim
            copy.needsRecheck = true
            return copy
        }
        branch.bibliography = original.bibliography
        branch.exclusions = original.exclusions
        branch.supplementRequests = []
        branch.reviewIssues = []
        branch.auditEvents = [PaperAuditEvent(
            kind: "post_publication_branch_created",
            title: "从已发表 Paper 创建新修订分支",
            detail: "原 Paper \(original.id.uuidString) 保持冻结；原因：\(reason)"
        )]
        for gate in PaperGateID.allCases {
            if let index = branch.gates.firstIndex(where: { $0.gateID == gate }) {
                branch.gates[index].decision = .pending
                branch.gates[index].decisionComment = ""
                branch.gates[index].decidedAt = nil
                branch.gates[index].decidedBy = ""
                branch.gates[index].version = 1
                for checkIndex in branch.gates[index].checks.indices {
                    branch.gates[index].checks[checkIndex].humanDecision = nil
                    branch.gates[index].checks[checkIndex].humanVerified = false
                    branch.gates[index].checks[checkIndex].humanReason = ""
                    branch.gates[index].checks[checkIndex].humanDecidedAt = nil
                    branch.gates[index].checks[checkIndex].decidedBy = ""
                    branch.gates[index].checks[checkIndex].humanDecisionStaleAt = nil
                }
            }
        }
        if let index = branch.stageRecords.firstIndex(where: { $0.stage == .storyline }) {
            branch.stageRecords[index].status = .inProgress
        }
        return branch
    }
}
