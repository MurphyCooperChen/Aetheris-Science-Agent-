import Foundation
import CryptoKit

enum PaperArtifactError: LocalizedError {
    case missingFile(URL)
    case frozenCannotOverwrite
    case unknownArtifact(UUID)

    var errorDescription: String? {
        switch self {
        case .missingFile(let url): "产物文件不存在：\(url.lastPathComponent)"
        case .frozenCannotOverwrite: "冻结版本不可覆盖；请创建新的 ArtifactVersion。"
        case .unknownArtifact(let id): "找不到产物版本 \(id.uuidString)"
        }
    }
}

@MainActor
enum PaperArtifactIndex {
    static func sha256(of url: URL) throws -> String {
        guard let stream = InputStream(url: url) else { throw PaperArtifactError.missingFile(url) }
        stream.open()
        defer { stream.close() }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw PaperArtifactError.missingFile(url) }
            if count > 0 {
                hasher.update(data: Data(bytes: buffer, count: count))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    static func register(
        paper: inout ResearchPaper,
        title: String,
        role: ArtifactRole,
        fileURL: URL?,
        relativePath: String,
        nodeID: String = "",
        missionID: UUID? = nil,
        workflowNodeID: UUID? = nil,
        sourceRunID: UUID? = nil,
        parentIDs: [UUID] = [],
        dependencyIDs: [UUID] = [],
        createdBy: String = "agent",
        freeze: Bool = false
    ) throws -> ArtifactVersion {
        let previous = paper.artifacts.filter { $0.role == role && $0.nodeID == nodeID }
        let version = (previous.map(\.version).max() ?? 0) + 1
        var artifact = ArtifactVersion(paperID: paper.id, title: title, role: role, relativePath: relativePath)
        artifact.nodeID = nodeID
        artifact.missionID = missionID
        artifact.workflowNodeID = workflowNodeID
        artifact.sourceRunID = sourceRunID
        artifact.parentVersionIDs = parentIDs.isEmpty ? previous.suffix(1).map(\.id) : parentIDs
        artifact.dependencyIDs = dependencyIDs
        artifact.createdBy = createdBy
        artifact.version = version
        artifact.status = .candidate
        artifact.isFrozen = freeze
        if let fileURL {
            artifact.sha256 = try sha256(of: fileURL)
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
            artifact.byteCount = values?.fileSize ?? 0
        }
        paper.artifacts.append(artifact)
        if let stageIndex = paper.stageRecords.firstIndex(where: { stage in
            PaperNodeCatalog.nodes(in: stage.stage).contains { $0.id == nodeID }
        }) {
            if !paper.stageRecords[stageIndex].artifactIDs.contains(artifact.id) {
                paper.stageRecords[stageIndex].artifactIDs.append(artifact.id)
            }
            if var progress = paper.stageRecords[stageIndex].nodeProgress[nodeID] {
                progress.artifactIDs.append(artifact.id)
                progress.status = .draftReady
                progress.updatedAt = Date()
                paper.stageRecords[stageIndex].nodeProgress[nodeID] = progress
            }
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "artifact_registered",
            title: "登记产物 v\(version)：\(title)",
            detail: "\(role) · \(artifact.sha256.prefix(12))",
            nodeID: nodeID,
            artifactIDs: [artifact.id]
        ))
        return artifact
    }

    static func freeze(_ artifactID: UUID, paper: inout ResearchPaper) throws {
        guard let index = paper.artifacts.firstIndex(where: { $0.id == artifactID }) else {
            throw PaperArtifactError.unknownArtifact(artifactID)
        }
        paper.artifacts[index].isFrozen = true
        paper.artifacts[index].status = .approved
        paper.auditEvents.append(PaperAuditEvent(
            kind: "artifact_frozen", title: "冻结版本：\(paper.artifacts[index].title)", artifactIDs: [artifactID]
        ))
    }

    /// Computes transitive dependents from explicit artifact dependencies and
    /// parent links. Only downstream artifacts are invalidated.
    static func invalidateDownstream(
        from sourceIDs: Set<UUID>,
        reason: String,
        paper: inout ResearchPaper
    ) -> Set<UUID> {
        guard !sourceIDs.isEmpty else { return [] }
        var affected = sourceIDs
        var changed = true
        while changed {
            changed = false
            for artifact in paper.artifacts where !affected.contains(artifact.id) {
                let dependencies = Set(artifact.dependencyIDs + artifact.parentVersionIDs)
                if !dependencies.isDisjoint(with: affected) {
                    affected.insert(artifact.id)
                    changed = true
                }
            }
        }
        let downstream = affected.subtracting(sourceIDs)
        for index in paper.artifacts.indices where downstream.contains(paper.artifacts[index].id) {
            if !paper.artifacts[index].isFrozen {
                paper.artifacts[index].needsRecheck = true
                if paper.artifacts[index].status == .approved {
                    paper.artifacts[index].status = .changesRequested
                }
            }
        }
        for index in paper.claims.indices where paper.claims[index].figureArtifactIDs.contains(where: downstream.contains) {
            paper.claims[index].needsRecheck = true
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "downstream_needs_recheck",
            title: "已标记 \(downstream.count) 个下游版本待复核",
            detail: reason,
            artifactIDs: Array(downstream)
        ))
        return downstream
    }

    static func reopen(
        stage: PaperStage,
        reason: String,
        sourceArtifactIDs: Set<UUID>,
        paper: inout ResearchPaper
    ) throws {
        let downstream = invalidateDownstream(from: sourceArtifactIDs, reason: reason, paper: &paper)
        if let index = paper.stageRecords.firstIndex(where: { $0.stage == stage }) {
            paper.stageRecords[index].status = .changesRequested
        }
        if let gate = PaperGateID.allCases.first(where: { $0.stage == stage }),
           let gateIndex = paper.gates.firstIndex(where: { $0.gateID == gate }) {
            paper.gates[gateIndex].decision = .changesRequested
            paper.gates[gateIndex].decisionComment = reason
            paper.gates[gateIndex].decidedAt = Date()
        }
        if paper.currentStage != stage {
            try PaperLifecycleEngine.move(&paper, to: stage, reason: reason)
        }
        paper.auditEvents.append(PaperAuditEvent(
            kind: "stage_reopened_with_versions",
            title: "重开\(stage.title)",
            detail: "\(reason)；\(downstream.count) 个下游版本待复核"
        ))
    }
}
