import Foundation

enum PaperExperimentError: LocalizedError, Equatable {
    case invalidExclusion
    case exclusionNotApproved
    case unknownExclusion
    case unknownRequest
    case missionNotLinked
    case missionNotComplete
    case noResults
    case alreadyRecorded
    case invalidFileLocation
    case publishedFrozen

    var errorDescription: String? {
        switch self {
        case .invalidExclusion: "排除/变换必须填写目标、原位置和具体理由。"
        case .exclusionNotApproved: "排除尚未经人工批准，当前有效数据集不变。"
        case .unknownExclusion: "找不到对应排除记录。"
        case .unknownRequest: "找不到补实验请求。"
        case .missionNotLinked: "请先把补实验请求关联到真实 Mission。"
        case .missionNotComplete: "Mission 尚未成功完成，不能回填实验结果。"
        case .noResults: "完成后的 Mission 尚无结果 Artifact 或结果摘要，不能登记为空结果。"
        case .alreadyRecorded: "该结果已经回填；如需更新，请登记新的结果 Artifact/版本。"
        case .invalidFileLocation: "文件不存在、是符号链接或不是普通文件。"
        case .publishedFrozen: "论文已发表并冻结，请在新分支登记后续实验。"
        }
    }
}

struct RawDataRegistration {
    var title: String
    var nodeID: String
    var relativePath: String
    var sourceNodeID: String
    var metadata: [String: String]
    var experimentRecord: String
    var parentArtifactID: UUID?
    var dependencyIDs: [UUID]
    var missionID: UUID?
    var sourceRunID: UUID?
    var createdBy: String
    var freezeOriginal: Bool
    var allowedRoot: URL?

    init(
        title: String,
        relativePath: String,
        nodeID: String = "N08",
        sourceNodeID: String = "",
        metadata: [String: String] = [:],
        experimentRecord: String = "",
        parentArtifactID: UUID? = nil,
        dependencyIDs: [UUID] = [],
        missionID: UUID? = nil,
        sourceRunID: UUID? = nil,
        createdBy: String = "local user",
        freezeOriginal: Bool = true,
        allowedRoot: URL? = nil
    ) {
        self.title = title
        self.relativePath = relativePath
        self.nodeID = nodeID
        self.sourceNodeID = sourceNodeID
        self.metadata = metadata
        self.experimentRecord = experimentRecord
        self.parentArtifactID = parentArtifactID
        self.dependencyIDs = dependencyIDs
        self.missionID = missionID
        self.sourceRunID = sourceRunID
        self.createdBy = createdBy
        self.freezeOriginal = freezeOriginal
        self.allowedRoot = allowedRoot
    }
}

@MainActor
enum PaperExperimentEngine {
    static let allowedTargetNodes = Set(["N08", "N09", "N10", "N11"])

    @discardableResult
    static func registerRawData(
        fileURL: URL?,
        registration: RawDataRegistration,
        paper: inout ResearchPaper
    ) throws -> ArtifactVersion {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard !registration.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !registration.relativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PaperExperimentError.invalidFileLocation
        }
        if let fileURL {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink == false else {
                throw PaperExperimentError.invalidFileLocation
            }
            if let root = registration.allowedRoot?.standardizedFileURL {
                let path = fileURL.standardizedFileURL.path
                guard path == root.path || path.hasPrefix(root.path + "/") else {
                    throw PaperExperimentError.invalidFileLocation
                }
            }
        }
        let parents = registration.parentArtifactID.map { [$0] } ?? []
        var artifact = try PaperArtifactIndex.register(
            paper: &paper,
            title: registration.title,
            role: .rawData,
            fileURL: fileURL,
            relativePath: registration.relativePath,
            nodeID: registration.nodeID,
            missionID: registration.missionID,
            sourceRunID: registration.sourceRunID,
            parentIDs: parents,
            dependencyIDs: registration.dependencyIDs,
            createdBy: registration.createdBy,
            freeze: registration.freezeOriginal
        )
        artifact.isOriginalReadOnly = true
        artifact.sourceNodeID = registration.sourceNodeID
        artifact.acquisitionMetadata = registration.metadata
        artifact.experimentRecord = registration.experimentRecord
        artifact.supersedesArtifactID = registration.parentArtifactID
        if registration.freezeOriginal { artifact.status = .approved }
        if let index = paper.artifacts.firstIndex(where: { $0.id == artifact.id }) {
            paper.artifacts[index] = artifact
        }
        if let parentID = registration.parentArtifactID,
           let parentIndex = paper.artifacts.firstIndex(where: { $0.id == parentID }) {
            paper.artifacts[parentIndex].isFrozen = true
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "raw_data_version_registered",
            title: "原始数据 v\(artifact.version) 只读留存",
            detail: "来源节点 \(registration.sourceNodeID.isEmpty ? registration.nodeID : registration.sourceNodeID)；\(registration.metadata.keys.sorted().joined(separator: ","))",
            nodeID: registration.nodeID,
            artifactIDs: [artifact.id]
        ))
        return artifact
    }

    static func proposeExclusion(
        target: String,
        originalLocator: String,
        reason: String,
        replacement: String = "",
        sourceArtifactIDs: [UUID] = [],
        proposedBy: String = "agent",
        paper: inout ResearchPaper
    ) throws -> DataExclusionRecord {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard !target.trimmed.isEmpty, !originalLocator.trimmed.isEmpty, !reason.trimmed.isEmpty else {
            throw PaperExperimentError.invalidExclusion
        }
        var item = DataExclusionRecord(target: target, reason: reason)
        item.originalLocator = originalLocator
        item.replacementOrTransformation = replacement
        item.sourceArtifactIDs = sourceArtifactIDs
        item.proposedBy = proposedBy
        item.status = "proposed"
        paper.exclusions.append(item)
        paper.auditEvents.append(PaperAuditEvent(
            kind: "data_exclusion_proposed", title: "登记排除/变换提议，尚未生效",
            detail: "\(target)；原位置：\(originalLocator)；理由：\(reason)", nodeID: "N09"
        ))
        return item
    }

    static func approveExclusion(
        exclusionID: UUID,
        reason: String,
        approvedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws -> Set<UUID> {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard !reason.trimmed.isEmpty, !approvedBy.trimmed.isEmpty else {
            throw PaperExperimentError.invalidExclusion
        }
        guard let index = paper.exclusions.firstIndex(where: { $0.id == exclusionID }) else {
            throw PaperExperimentError.unknownExclusion
        }
        let original = paper.exclusions[index]
        guard !original.target.trimmed.isEmpty, !original.originalLocator.trimmed.isEmpty else {
            throw PaperExperimentError.invalidExclusion
        }
        paper.exclusions[index].approvedByHuman = true
        paper.exclusions[index].approvedAt = Date()
        paper.exclusions[index].approvedBy = approvedBy
        paper.exclusions[index].reason = reason
        paper.exclusions[index].status = "approved"
        let sourceIDs = original.sourceArtifactIDs.isEmpty
            ? Set(paper.artifacts.filter { $0.role == .rawData || $0.role == .cleanData }.map(\.id))
            : Set(original.sourceArtifactIDs)
        let affected = PaperArtifactIndex.invalidateDownstream(
            from: sourceIDs,
            reason: "人工批准数据排除/变换：\(reason)",
            paper: &paper,
            invalidateSourceChecks: true
        )
        paper.exclusions[index].affectedArtifactIDs = Array(affected)
        paper.auditEvents.append(PaperAuditEvent(
            kind: "data_exclusion_approved", title: "人工批准数据排除并失效下游",
            detail: "\(original.target)；理由：\(reason)；核验人：\(approvedBy)",
            nodeID: "N09", artifactIDs: original.sourceArtifactIDs + affected
        ))
        return affected
    }

    /// Approval is the only path that makes an exclusion effective.
    static func effectiveExclusions(_ paper: ResearchPaper) -> [DataExclusionRecord] {
        paper.exclusions.filter { $0.approvedByHuman && $0.approvedAt != nil && $0.status == "approved" }
    }

    // MARK: Supplement requests

    @discardableResult
    static func createSupplementRequest(
        reason: String,
        linkedIssueIDs: [UUID] = [],
        linkedReviewCommentIDs: [UUID] = [],
        linkedSubmissionID: UUID? = nil,
        linkedRoundID: UUID? = nil,
        targetNodeIDs: [String] = ["N08"],
        existingDataArtifactIDs: [UUID] = [],
        paper: inout ResearchPaper
    ) throws -> SupplementExperimentRequest {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard !reason.trimmed.isEmpty else { throw PaperExperimentError.invalidExclusion }
        let nodes = targetNodeIDs.filter { allowedTargetNodes.contains($0) }
        guard !nodes.isEmpty else { throw PaperExperimentError.invalidExclusion }
        var request = SupplementExperimentRequest(reason: reason)
        request.linkedIssueIDs = linkedIssueIDs
        request.linkedReviewCommentIDs = linkedReviewCommentIDs
        request.linkedSubmissionID = linkedSubmissionID
        request.linkedRoundID = linkedRoundID
        request.targetNodeIDs = nodes
        request.targetNodeID = nodes.first ?? "N08"
        request.existingDataArtifactIDs = existingDataArtifactIDs
        paper.supplementRequests.append(request)
        paper.auditEvents.append(PaperAuditEvent(
            kind: "supplement_requested", title: "创建补实验/补计算请求",
            detail: reason, nodeID: request.targetNodeID, artifactIDs: existingDataArtifactIDs
        ))
        return request
    }

    static func attachMission(
        requestID: UUID,
        missionID: UUID,
        paper: inout ResearchPaper
    ) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard let index = paper.supplementRequests.firstIndex(where: { $0.id == requestID }) else {
            throw PaperExperimentError.unknownRequest
        }
        paper.supplementRequests[index].missionID = missionID
        paper.supplementRequests[index].missionCreatedAt = Date()
        paper.supplementRequests[index].status = "missionRunning"
        if !paper.missionIDs.contains(missionID) { paper.missionIDs.append(missionID) }
        paper.activeMissionID = missionID
        paper.auditEvents.append(PaperAuditEvent(
            kind: "supplement_mission_linked", title: "补实验请求已关联 Mission",
            detail: "请求 \(requestID.uuidString.prefix(8))；Mission \(missionID.uuidString.prefix(8))",
            nodeID: paper.supplementRequests[index].targetNodeID
        ))
    }

    /// Pure readiness check used by the UI before importing results.
    static func canRecordResults(request: SupplementExperimentRequest, mission: ResearchMission) -> Bool {
        request.missionID == mission.id && (mission.status == .succeeded)
            && (!mission.artifacts.isEmpty || mission.tasks.contains { !$0.outputSummary.isEmpty })
    }

    @discardableResult
    static func recordReadyResults(
        requestID: UUID,
        resultSummary: String,
        resultArtifactIDs: [UUID] = [],
        confirmedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws -> Set<UUID> {
        guard let request = paper.supplementRequests.first(where: { $0.id == requestID }) else {
            throw PaperExperimentError.unknownRequest
        }
        guard request.status == "resultsReady" else { throw PaperExperimentError.missionNotComplete }
        return try recordResults(
            requestID: requestID, mission: nil, resultSummary: resultSummary,
            resultArtifactIDs: resultArtifactIDs, confirmedBy: confirmedBy, paper: &paper
        )
    }

    @discardableResult
    static func recordResults(
        requestID: UUID,
        mission: ResearchMission?,
        resultSummary: String,
        resultArtifactIDs: [UUID] = [],
        confirmedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws -> Set<UUID> {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard let index = paper.supplementRequests.firstIndex(where: { $0.id == requestID }) else {
            throw PaperExperimentError.unknownRequest
        }
        guard paper.supplementRequests[index].status != "resultsRecorded" else {
            throw PaperExperimentError.alreadyRecorded
        }
        let summary = resultSummary.trimmed
        let validIDs = Set(resultArtifactIDs.filter { id in paper.artifacts.contains { $0.id == id } })
        guard !summary.isEmpty, !validIDs.isEmpty else { throw PaperExperimentError.noResults }
        if let mission = mission {
            PaperMissionBridge.sync(mission: mission, into: &paper)
            guard paper.supplementRequests[index].missionID == mission.id else {
                throw PaperExperimentError.missionNotLinked
            }
            guard mission.status == .succeeded else { throw PaperExperimentError.missionNotComplete }
            guard !mission.artifacts.isEmpty
                    || mission.tasks.contains(where: { $0.status == .succeeded && !$0.outputSummary.isEmpty })
                    || !validIDs.isEmpty else {
                throw PaperExperimentError.noResults
            }
        } else {
            guard paper.supplementRequests[index].status == "resultsReady" else {
                throw PaperExperimentError.missionNotComplete
            }
        }
        let sources = Set(paper.supplementRequests[index].existingDataArtifactIDs).union(validIDs)
        let affected = PaperArtifactIndex.invalidateDownstream(
            from: sources,
            reason: "补实验结果回填，需复核依赖产物、Claim 与章节：\(summary)",
            paper: &paper,
            invalidateSourceChecks: true
        )
        paper.supplementRequests[index].resultSummary = summary
        paper.supplementRequests[index].resultArtifactIDs = Array(Set(paper.supplementRequests[index].resultArtifactIDs).union(validIDs))
        paper.supplementRequests[index].affectedArtifactIDs = Array(affected)
        paper.supplementRequests[index].downstreamInvalidated = true
        paper.supplementRequests[index].resultRecordedAt = Date()
        paper.supplementRequests[index].status = "resultsRecorded"
        paper.supplementRequests[index].confirmedBy = confirmedBy
        PaperStructuredEvidenceEngine.prepareG3EvidenceOnly(&paper)
        paper.auditEvents.append(PaperAuditEvent(
            kind: "supplement_results_recorded", title: "补实验结果已回填，下游待人工复核",
            detail: summary, nodeID: paper.supplementRequests[index].targetNodeID,
            artifactIDs: Array(validIDs) + Array(affected)
        ))
        // Deliberately do not mutate review issue/comment/response status.
        return affected
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
