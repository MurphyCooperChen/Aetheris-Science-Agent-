import Foundation

enum PaperTemplatePlanner {
    static func gateNodeIDs(_ gate: PaperGateID) -> [String] {
        switch gate {
        case .g1: ["N01", "N02", "N03", "N04"]
        case .g2: ["N05", "N06", "N07"]
        case .g3: ["N08", "N09", "N10", "N11", "N12"]
        case .g4: ["N16", "N17", "N18", "N19", "N20", "N21"]
        case .g5: ["N22", "N23", "N24", "N25", "N26", "N27"]
        case .g6: ["N28", "N29"]
        }
    }

    static func initialize(_ paper: inout ResearchPaper) {
        for stage in PaperStage.allCases {
            if !paper.stageRecords.contains(where: { $0.stage == stage }) {
                paper.stageRecords.append(PaperStageRecord(stage: stage))
            }
            guard let index = paper.stageRecords.firstIndex(where: { $0.stage == stage }) else { continue }
            for definition in PaperNodeCatalog.nodes(in: stage) {
                let relevance = PaperNodeCatalog.relevance(for: definition, researchType: paper.researchType)
                if paper.stageRecords[index].nodeProgress[definition.id] == nil {
                    paper.stageRecords[index].nodeProgress[definition.id] = PaperNodeProgress(
                        nodeID: definition.id,
                        relevance: relevance.0,
                        reason: relevance.1
                    )
                }
            }
        }
        for gate in PaperGateID.allCases {
            if !paper.gates.contains(where: { $0.gateID == gate }) {
                paper.gates.append(PaperGateRecord(gateID: gate))
            }
            guard let index = paper.gates.firstIndex(where: { $0.gateID == gate }) else { continue }
            let existingChecks = paper.gates[index].checks
            let standardChecks = gateNodeIDs(gate).flatMap { nodeID -> [GateCheck] in
                let definition = PaperNodeCatalog.definition(nodeID)
                return (definition?.exitChecks ?? []).enumerated().map { offset, title in
                    GateCheck(
                        nodeID: nodeID,
                        title: "\(nodeID) · \(title)",
                        result: .unavailable,
                        detail: "等待产物证据或人工核验（检查 \(offset + 1)）"
                    )
                }
            }
            for check in standardChecks where !existingChecks.contains(where: {
                $0.nodeID == check.nodeID && $0.title == check.title
            }) {
                paper.gates[index].checks.append(check)
            }
        }
    }

    static func relevanceSummary(_ paper: ResearchPaper) -> [String] {
        PaperStage.allCases.flatMap { stage in
            PaperNodeCatalog.nodes(in: stage).compactMap { definition in
                guard let progress = paper.stageRecord(stage)?.nodeProgress[definition.id],
                      progress.relevance != .included else { return nil }
                return "\(definition.id) \(definition.title)：\(progress.relevance)｜\(progress.relevanceReason)"
            }
        }
    }
}
