import Foundation

@MainActor
enum PaperMissionBridge {
    static func role(for artifact: MissionArtifact, task: MissionTask?) -> ArtifactRole {
        if let relative = Optional(artifact.relativePath.lowercased()) {
            if relative.hasPrefix("data/") || relative.contains("raw") { return .rawData }
            if relative.hasPrefix("figures/") || ["png", "jpg", "jpeg", "svg"].contains(artifact.kind.lowercased()) { return .figure }
            if relative.contains("evidence") { return .bibliography }
            if relative.contains("response") { return .response }
            if relative.contains("submission") { return .submissionPackage }
        }
        switch task?.kind {
        case .dataAnalysis, .fitModel, .makeFigure, .code: return .analysis
        case .literatureSearch, .evidenceSynthesis: return .bibliography
        case .writing, .report, .website, .slides, .latex: return .manuscriptSection
        default: return .other
        }
    }

    static func nodeID(for task: MissionTask?) -> String {
        guard let task else { return "N14" }
        switch task.kind {
        case .plan, .generic: return "N01"
        case .literatureSearch: return "N02"
        case .evidenceSynthesis: return "N16"
        case .dataAnalysis: return "N09"
        case .fitModel, .code: return "N10"
        case .makeFigure: return "N11"
        case .writing: return "N14"
        case .report, .latex: return "N19"
        case .website, .slides: return "N22"
        }
    }

    /// Imports only newly seen Mission artifacts. Mission success never
    /// approves a gate; versions remain candidates for human review.
    static func sync(mission: ResearchMission, into paper: inout ResearchPaper) -> Int {
        guard !paper.isReadOnlyPublished else { return 0 }
        let tasks = Dictionary(uniqueKeysWithValues: mission.tasks.map { ($0.id, $0) })
        var imported = 0
        for artifact in mission.artifacts {
            if paper.artifacts.contains(where: {
                $0.missionID == mission.id && $0.relativePath == artifact.relativePath
            }) { continue }
            let task = artifact.taskID.flatMap { tasks[$0] }
            let nodeID = nodeID(for: task)
            let version = (paper.artifacts.filter { $0.missionID == mission.id && $0.relativePath == artifact.relativePath }.map(\.version).max() ?? 0) + 1
            let role = role(for: artifact, task: task)
            var item = ArtifactVersion(
                paperID: paper.id,
                title: artifact.name,
                role: role,
                relativePath: artifact.relativePath
            )
            item.nodeID = nodeID
            item.missionID = mission.id
            item.version = version
            item.sha256 = artifact.sha256 ?? ""
            item.byteCount = artifact.size ?? 0
            item.status = .candidate
            item.createdBy = "mission"
            paper.artifacts.append(item)
            imported += 1
            if let stageIndex = paper.stageRecords.firstIndex(where: { record in
                PaperNodeCatalog.nodes(in: record.stage).contains { $0.id == nodeID }
            }) {
                if !paper.stageRecords[stageIndex].artifactIDs.contains(item.id) {
                    paper.stageRecords[stageIndex].artifactIDs.append(item.id)
                }
                if var progress = paper.stageRecords[stageIndex].nodeProgress[nodeID] {
                    progress.artifactIDs.append(item.id)
                    progress.status = .draftReady
                    progress.updatedAt = Date()
                    paper.stageRecords[stageIndex].nodeProgress[nodeID] = progress
                }
            }
        }
        for index in paper.supplementRequests.indices
        where paper.supplementRequests[index].missionID == mission.id
            && mission.status == .succeeded
            && paper.supplementRequests[index].status != "resultsRecorded" {
            paper.supplementRequests[index].status = "resultsReady"
        }
        if imported > 0 {
            paper.auditEvents.append(PaperAuditEvent(
                kind: "mission_artifacts_imported",
                title: "从 Mission 登记 \(imported) 个候选产物",
                detail: "Mission \(mission.id.uuidString.prefix(8))；需人工核验，不自动通过质量门",
                artifactIDs: paper.artifacts.suffix(imported).map(\.id)
            ))
        }
        return imported
    }
}
