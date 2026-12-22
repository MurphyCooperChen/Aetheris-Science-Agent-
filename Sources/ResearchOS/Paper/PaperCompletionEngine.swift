import Foundation

enum PaperCompletionError: LocalizedError, Equatable {
    case invalidDOI(String)
    case invalidJournalSource
    case emptySubmissionPackage
    case submissionPackageExists
    case unknownSubmission
    case duplicatePackageFile(String)

    var errorDescription: String? {
        switch self {
        case .invalidDOI(let value): "DOI 格式无效或缺少注册机构前缀：\(value)"
        case .invalidJournalSource: "期刊规则必须登记有效的官方 HTTP(S) 来源 URL。"
        case .emptySubmissionPackage: "投稿包至少需要一个真实文件，不能生成空包。"
        case .submissionPackageExists: "该投稿已有冻结包目录；如需更换文件，请创建新的投稿/稿件版本。"
        case .unknownSubmission: "当前论文找不到对应投稿记录，已停止生成孤立投稿包。"
        case .duplicatePackageFile(let name): "投稿包中存在同名文件，无法确定版本：\(name)"
        }
    }
}

struct ClaimEvidenceDraft: Equatable {
    var sourceID: String
    var locator: String
    var stance: EvidenceStance
    var verifiedByHuman: Bool
    var sectionIDs: [UUID]
    var invalidSectionTokens: Int
}

enum ClaimFormParser {
    static func field(_ marker: String, in text: String, until endMarker: String?) -> String {
        guard let range = text.range(of: marker) else { return "" }
        var value = String(text[range.upperBound...])
        if let endMarker, let end = value.range(of: endMarker) {
            value = String(value[..<end.lowerBound])
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func evidence(_ text: String) -> ClaimEvidenceDraft {
        let source = field("来源 ID：", in: text, until: "定位：")
        let locator = field("定位：", in: text, until: "立场：")
        let stanceText = field("立场：", in: text, until: "章节 ID（多个用逗号）：").lowercased()
        let stance: EvidenceStance = stanceText.contains("contradict")
            ? .contradict
            : (stanceText.contains("neutral") ? .neutral : .support)
        let verified = field("人工核验：", in: text, until: nil) == "是"
        let sectionText = field("章节 ID（多个用逗号）：", in: text, until: "人工核验：")
        let tokens = sectionText.components(separatedBy: CharacterSet(charactersIn: "，,\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let ids = tokens.compactMap(UUID.init(uuidString:))
        return ClaimEvidenceDraft(
            sourceID: source, locator: locator, stance: stance,
            verifiedByHuman: verified, sectionIDs: ids,
            invalidSectionTokens: tokens.count - ids.count
        )
    }
}

struct PaperCompletionBlocker: Equatable, Identifiable {
    let id: String
    let nodeID: String
    let title: String
}

/// Structured N16–N29 checks. This engine proposes automatic results; it does
/// not approve gates, sign author statements, or confirm external facts.
enum PaperCompletionEngine {
    static func g4Blockers(_ paper: ResearchPaper) -> [PaperCompletionBlocker] {
        var blockers: [PaperCompletionBlocker] = []
        for issue in paper.reviewIssues where issue.status == "open" {
            blockers.append(.init(id: "issue-\(issue.id)", nodeID: "N16", title: "内审问题未关闭：\(issue.title)"))
        }
        if paper.authors.isEmpty {
            blockers.append(.init(id: "authors-empty", nodeID: "N20", title: "尚未登记作者与 CRediT 确认"))
        }
        for author in paper.authors where !author.contributionConfirmed || !author.conflictConfirmed || !author.submissionConsent {
            blockers.append(.init(id: "author-\(author.id)", nodeID: "N20", title: "作者确认不完整：\(author.name.isEmpty ? author.id.uuidString : author.name)"))
        }
        let requiredKinds = ["ethics", "dataAvailability"]
        for kind in requiredKinds {
            if let record = paper.complianceRecords.first(where: { $0.kind.lowercased() == kind.lowercased() }) {
                if !record.humanConfirmed && record.notApplicableReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blockers.append(.init(id: "compliance-\(record.id)", nodeID: "N20", title: "合规声明未确认：\(kind)"))
                }
            } else {
                blockers.append(.init(id: "compliance-missing-\(kind)", nodeID: "N20", title: "缺少 \(kind) 声明或有理由的不适用记录"))
            }
        }
        if paper.archives.isEmpty || !paper.archives.contains(where: \.humanConfirmed) {
            blockers.append(.init(id: "archive-missing", nodeID: "N21", title: "数据/代码归档与可用性声明尚未人工确认"))
        }
        return blockers
    }

    static func canApproveG4(_ paper: ResearchPaper) -> Bool {
        g4Blockers(paper).isEmpty
    }

    static func prepareG4Checks(paper: inout ResearchPaper) {
        let blockers = g4Blockers(paper)
        let blockedNodes = Set(blockers.map(\.nodeID))
        updateGate(.g4, paper: &paper) { check in
            if blockedNodes.contains(check.nodeID) {
                check.automaticResult = .fail
                check.detail = blockers.first(where: { $0.nodeID == check.nodeID })?.title ?? "结构化记录尚未完成"
            } else if check.nodeID == "N20" || check.nodeID == "N16" || check.nodeID == "N21" {
                check.automaticResult = .pass
                if !check.evidenceRefs.contains("structured://completion/g4") {
                    check.evidenceRefs.append("structured://completion/g4")
                }
                check.detail = "结构化记录检查通过；仍需人工批准整道门"
            }
        }
    }

    static func proofBlockers(_ paper: ResearchPaper) -> [PaperCompletionBlocker] {
        if paper.proofItems.isEmpty {
            return [.init(id: "proof-empty", nodeID: "N28", title: "尚未建立 Proof 差异核对清单")]
        }
        return paper.proofItems.compactMap { item in
            let resolved = item.resolvedAt != nil
                && !item.resolution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && item.status == "resolved"
            return resolved ? nil : .init(id: "proof-\(item.id)", nodeID: "N28", title: "Proof 项未处理：\(item.title)")
        }
    }

    static func canCompleteProof(_ paper: ResearchPaper) -> Bool {
        !paper.proofItems.isEmpty && proofBlockers(paper).isEmpty
    }

    static func prepareG6Checks(paper: inout ResearchPaper) {
        let blockers = proofBlockers(paper)
        updateGate(.g6, paper: &paper) { check in
            guard check.nodeID == "N28" else { return }
            if let blocker = blockers.first {
                check.automaticResult = .fail
                check.detail = blocker.title
            } else {
                check.automaticResult = .pass
                if !check.evidenceRefs.contains("structured://completion/g6") {
                    check.evidenceRefs.append("structured://completion/g6")
                }
                check.detail = "Proof 项均有处理结果；仍需人工批准 G6"
            }
        }
    }

    static func sanitizedJournalProfile(_ profile: JournalProfile) -> JournalProfile {
        var result = profile
        let hasSource = !profile.officialURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !profile.sourceURLs.isEmpty
        if !hasSource || profile.retrievedAt == nil {
            result.impactFactor = "unknown"
            result.acceptanceRate = "unknown"
            result.reviewTime = "unknown"
        }
        return result
    }

    /// Format validation only. It does not prove that a DOI is registered.
    static func normalizeAndValidateDOI(_ raw: String) throws -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://doi.org/", "http://doi.org/", "doi:"] {
            if value.lowercased().hasPrefix(prefix) {
                value.removeFirst(prefix.count)
                break
            }
        }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^10\.\d{4,9}/\S+$"#
        guard value.range(of: pattern, options: .regularExpression) != nil,
              !value.contains(" ") else {
            throw PaperCompletionError.invalidDOI(raw)
        }
        return value.lowercased()
    }

    static func makeTransfer(from original: ResearchPaper, newJournalName: String, reason: String) -> ResearchPaper {
        // Rejected-but-unpublished transfers may reuse the research history;
        // a published Paper may only branch through the post-publication path.
        if original.isReadOnlyPublished,
           let branch = try? PaperLifecycleEngine.makePostPublicationRevision(from: original, reason: reason) {
            return branch
        }
        var transfer = ResearchPaper(
            title: original.title,
            researchType: original.researchType,
            field: original.field
        )
        PaperTemplatePlanner.initialize(&transfer)
        transfer.workingTitle = original.workingTitle
        transfer.branchOfPaperID = original.id
        transfer.currentStage = .internalReview
        transfer.stageRecords = original.stageRecords
        transfer.gates = original.gates
        transfer.gaps = original.gaps
        transfer.hypotheses = original.hypotheses
        transfer.innovations = original.innovations
        transfer.studyPlans = original.studyPlans
        transfer.preflightRecords = original.preflightRecords
        transfer.reviewIssues = original.reviewIssues
        transfer.sourceLeads = original.sourceLeads
        transfer.literatureSearches = original.literatureSearches
        transfer.feasibilityRisks = original.feasibilityRisks
        transfer.candidateJournals = original.candidateJournals
        transfer.riskContingencies = original.riskContingencies
        transfer.exclusions = original.exclusions
        transfer.qualityControls = original.qualityControls
        transfer.statisticalResults = original.statisticalResults
        transfer.figureChecks = original.figureChecks
        transfer.storylines = original.storylines
        transfer.supplementRequests = original.supplementRequests
        transfer.languageDiffs = original.languageDiffs
        transfer.authors = original.authors
        transfer.complianceRecords = original.complianceRecords
        transfer.archives = original.archives
        transfer.artifacts = original.artifacts.map { artifact in
            var copied = artifact
            copied.sourcePaperID = artifact.sourcePaperID ?? original.id
            copied.paperID = transfer.id
            copied.needsRecheck = true
            return copied
        }
        transfer.manuscripts = original.manuscripts
        transfer.claims = original.claims
        transfer.bibliography = original.bibliography
        transfer.journalProfiles = original.journalProfiles
        transfer.proofItems = original.proofItems
        if let g4Index = transfer.gates.firstIndex(where: { $0.gateID == .g4 }) {
            transfer.gates[g4Index].decision = .pending
            transfer.gates[g4Index].decisionComment = ""
            transfer.gates[g4Index].decidedAt = nil
            transfer.gates[g4Index].version = 1
        }
        if let reviewIndex = transfer.stageRecords.firstIndex(where: { $0.stage == .internalReview }) {
            transfer.stageRecords[reviewIndex].status = .inProgress
        }
        transfer.auditEvents = [PaperAuditEvent(
            kind: "transfer_branch_created",
            title: "拒稿后转投分支",
            detail: "\(newJournalName)：\(reason)；原 Paper \(original.id.uuidString) 的投稿与审稿历史完整保留"
        )]
        transfer.submissions = []
        transfer.missionIDs = []
        transfer.activeMissionID = nil
        transfer.status = .active
        return transfer
    }

    // MARK: Journals and submission packages

    static func registerJournalProfile(
        _ profile: JournalProfile,
        sourceURL: String,
        retrievedAt: Date = Date(),
        paper: inout ResearchPaper
    ) throws -> JournalProfile {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard let url = URL(string: sourceURL), let scheme = url.scheme,
              let host = url.host, !host.isEmpty,
              ["https", "http"].contains(scheme.lowercased()) else {
            throw PaperCompletionError.invalidJournalSource
        }
        var profile = profile
        profile.officialURL = sourceURL
        if !profile.sourceURLs.contains(sourceURL) { profile.sourceURLs.append(sourceURL) }
        profile.retrievedAt = retrievedAt
        profile = sanitizedJournalProfile(profile)
        if let index = paper.journalProfiles.firstIndex(where: { $0.id == profile.id }) {
            paper.journalProfiles[index] = profile
        } else {
            paper.journalProfiles.append(profile)
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "journal_profile_registered",
            title: "登记期刊官方来源：\(profile.name)",
            detail: sourceURL
        ))
        return profile
    }

    /// Creates a real package directory from existing files, records every
    /// byte hash and freezes a manifest artifact. No empty package is treated
    /// as submission-ready.
    @MainActor
    static func buildSubmissionPackage(
        paper: ResearchPaper,
        paperStore: PaperStore,
        submissionID: UUID,
        fileURLs: [URL],
        journalName: String
    ) throws -> (paper: ResearchPaper, artifact: ArtifactVersion, directory: URL) {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard !fileURLs.isEmpty else { throw PaperCompletionError.emptySubmissionPackage }
        guard paper.submissions.contains(where: { $0.id == submissionID }) else {
            throw PaperCompletionError.unknownSubmission
        }
        var updated = paper
        let paperDirectory = try paperStore.directory(for: paper)
        let packageDirectory = paperDirectory
            .appendingPathComponent("submission", isDirectory: true)
            .appendingPathComponent(submissionID.uuidString, isDirectory: true)
        if FileManager.default.fileExists(atPath: packageDirectory.path) {
            throw PaperCompletionError.submissionPackageExists
        }
        try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: true)
        do {
            return try buildPackageContents(
                paper: &updated, submissionID: submissionID,
                fileURLs: fileURLs, journalName: journalName, packageDirectory: packageDirectory
            )
        } catch {
            try? FileManager.default.removeItem(at: packageDirectory)
            throw error
        }
    }

    @MainActor
    private static func buildPackageContents(
        paper updated: inout ResearchPaper,
        submissionID: UUID,
        fileURLs: [URL],
        journalName: String,
        packageDirectory: URL
    ) throws -> (paper: ResearchPaper, artifact: ArtifactVersion, directory: URL) {
        var manifest: [[String: Any]] = []
        var copiedRelativePaths: [String] = []
        for source in fileURLs {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw PaperArtifactError.missingFile(source)
            }
            guard source.lastPathComponent != "manifest.json" else {
                throw PaperCompletionError.duplicatePackageFile("manifest.json（保留的清单文件名）")
            }
            let destination = packageDirectory.appendingPathComponent(source.lastPathComponent)
            if FileManager.default.fileExists(atPath: destination.path) {
                throw PaperCompletionError.duplicatePackageFile(source.lastPathComponent)
            }
            try FileManager.default.copyItem(at: source, to: destination)
            let hash = try PaperArtifactIndex.sha256(of: destination)
            manifest.append([
                "name": source.lastPathComponent,
                "sha256": hash,
                "bytes": (try destination.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            ])
            copiedRelativePaths.append("submission/\(submissionID.uuidString)/\(source.lastPathComponent)")
        }
        let manifestData = try JSONSerialization.data(withJSONObject: [
            "paperID": updated.id.uuidString,
            "submissionID": submissionID.uuidString,
            "journal": journalName,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "files": manifest
        ], options: [.prettyPrinted, .sortedKeys])
        let manifestURL = packageDirectory.appendingPathComponent("manifest.json")
        try manifestData.write(to: manifestURL)
        let relative = "submission/\(submissionID.uuidString)/manifest.json"
        var artifact = try PaperArtifactIndex.register(
            paper: &updated,
            title: "投稿包 · \(journalName)",
            role: .submissionPackage,
            fileURL: manifestURL,
            relativePath: relative,
            nodeID: "N21",
            createdBy: "human",
            freeze: true
        )
        artifact.status = .approved
        if let index = updated.artifacts.firstIndex(where: { $0.id == artifact.id }) {
            updated.artifacts[index] = artifact
        }
        if let index = updated.submissions.firstIndex(where: { $0.id == submissionID }) {
            updated.submissions[index].packageArtifactID = artifact.id
            if updated.submissions[index].journalName.isEmpty {
                updated.submissions[index].journalName = journalName
            }
        }
        updated.auditEvents.append(PaperAuditEvent(
            kind: "submission_package_frozen",
            title: "冻结投稿包：\(journalName)",
            detail: "\(manifest.count) 个文件；\(copiedRelativePaths.joined(separator: ", "))",
            nodeID: "N21",
            artifactIDs: [artifact.id]
        ))
        return (updated, artifact, packageDirectory)
    }

    private static func updateGate(_ gate: PaperGateID, paper: inout ResearchPaper, update: (inout GateCheck) -> Void) {
        guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }) else { return }
        for checkIndex in paper.gates[index].checks.indices {
            update(&paper.gates[index].checks[checkIndex])
        }
    }
}
