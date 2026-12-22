import Foundation

// MARK: - Run audit events

struct WorkflowRunEvent: Identifiable, Codable, Equatable {
    var id: UUID
    var date: Date
    var kind: String
    var runID: UUID
    var parentRunID: UUID?
    var nodeIDs: [UUID]
    var relativePaths: [String]
    var detail: String

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        kind: String,
        runID: UUID,
        parentRunID: UUID? = nil,
        nodeIDs: [UUID] = [],
        relativePaths: [String] = [],
        detail: String
    ) {
        self.id = id
        self.date = date
        self.kind = kind
        self.runID = runID
        self.parentRunID = parentRunID
        self.nodeIDs = nodeIDs
        self.relativePaths = relativePaths
        self.detail = detail
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try container.decodeIfPresent(Date.self, forKey: .date) ?? Date(timeIntervalSince1970: 0)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "unknown"
        runID = try container.decode(UUID.self, forKey: .runID)
        parentRunID = try container.decodeIfPresent(UUID.self, forKey: .parentRunID)
        nodeIDs = try container.decodeIfPresent([UUID].self, forKey: .nodeIDs) ?? []
        relativePaths = try container.decodeIfPresent([String].self, forKey: .relativePaths) ?? []
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
    }
}

// MARK: - Execution plan: semantic edges + explicit group boundaries

enum WorkflowExecutionPlanError: LocalizedError, Equatable {
    case cycle

    var errorDescription: String? {
        switch self {
        case .cycle: "分组串行边界与现有连线形成环路；请调整分组顺序或移除冲突连线"
        }
    }
}

struct WorkflowExecutionPlan: Equatable {
    let workflow: ResearchWorkflow
    /// Data dependencies plus synthetic ordering dependencies. The latter are
    /// never presented as ports or edges and never fabricate input values.
    let dependencies: [UUID: Set<UUID>]
    let constraintsByNode: [UUID: [String]]
    let levels: [[UUID]]

    static func compile(workflow: ResearchWorkflow) throws -> WorkflowExecutionPlan {
        let validNodeIDs = Set(workflow.nodes.map(\.id))
        var dependencies: [UUID: Set<UUID>] = [:]
        for nodeID in validNodeIDs { dependencies[nodeID] = [] }
        for edge in workflow.edges where validNodeIDs.contains(edge.sourceNodeID) && validNodeIDs.contains(edge.targetNodeID) {
            dependencies[edge.targetNodeID, default: []].insert(edge.sourceNodeID)
        }

        for group in workflow.groups where group.executionBoundary == .serial {
            let ordered = group.nodeIDs.filter { validNodeIDs.contains($0) }.uniqued()
            for pair in zip(ordered, ordered.dropFirst()) {
                dependencies[pair.1, default: []].insert(pair.0)
            }
        }

        var constraints: [UUID: [String]] = [:]
        for annotation in workflow.annotations where annotation.isExecutionConstraint {
            let text = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var targets = Set(annotation.targetNodeIDs.filter { validNodeIDs.contains($0) })
            for groupID in annotation.targetGroupIDs {
                guard let group = workflow.groups.first(where: { $0.id == groupID }) else { continue }
                targets.formUnion(group.nodeIDs.filter { validNodeIDs.contains($0) })
            }
            // Deliberately do not infer targets from geometry. A newly enabled
            // note without an association has no execution effect.
            for nodeID in targets {
                constraints[nodeID, default: []].append(text)
            }
        }
        for nodeID in constraints.keys {
            constraints[nodeID]?.sort()
            constraints[nodeID] = constraints[nodeID]?.uniqued()
        }

        let orderedIDs = workflow.nodes.map(\.id)
        var indegree = dependencies.mapValues(\.count)
        var adjacency: [UUID: [UUID]] = [:]
        for (target, sources) in dependencies {
            for source in sources {
                adjacency[source, default: []].append(target)
            }
        }
        var current = orderedIDs.filter { indegree[$0] == 0 }
        var levels: [[UUID]] = []
        var processed = 0
        while !current.isEmpty {
            levels.append(current)
            processed += current.count
            let currentSet = Set(current)
            var next: [UUID] = []
            for source in current {
                for target in adjacency[source] ?? [] {
                    indegree[target, default: 0] -= 1
                    if indegree[target] == 0, !currentSet.contains(target) {
                        next.append(target)
                    }
                }
            }
            let nextSet = Set(next)
            current = orderedIDs.filter { nextSet.contains($0) }
        }
        guard processed == orderedIDs.count else { throw WorkflowExecutionPlanError.cycle }
        return WorkflowExecutionPlan(
            workflow: workflow,
            dependencies: dependencies,
            constraintsByNode: constraints,
            levels: levels
        )
    }

    func predecessors(of nodeID: UUID) -> [UUID] {
        Array(dependencies[nodeID] ?? []).sorted { $0.uuidString < $1.uuidString }
    }

    func constraints(for nodeID: UUID) -> [String] {
        constraintsByNode[nodeID] ?? []
    }

    var constraintSummary: String {
        let lines = constraintsByNode.keys.sorted { $0.uuidString < $1.uuidString }.compactMap { nodeID -> String? in
            guard let node = workflow.node(nodeID), let rules = constraintsByNode[nodeID], !rules.isEmpty else { return nil }
            return "\(node.title)：\(rules.joined(separator: "；"))"
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Rerun impact plans

enum WorkflowRerunScope: String, Codable, Equatable {
    case nodeOnly
    case downstream
    case failedAndDownstream
}

struct WorkflowRerunPlan: Identifiable, Equatable {
    let id: UUID
    let targetNodeID: UUID
    var targetNodeIDs: [UUID]
    let scope: WorkflowRerunScope
    /// Nodes explicitly selected for re-execution. Upstream dependencies are
    /// not included; unchanged successful outputs may be reused.
    let affectedNodeIDs: [UUID]
    let downstreamNodeIDs: [UUID]
    let unrelatedNodeIDs: [UUID]

    init?(workflow: ResearchWorkflow, targetNodeID: UUID, scope: WorkflowRerunScope, affectedOverride: [UUID]? = nil) {
        self.init(workflow: workflow, targetNodeIDs: [targetNodeID], scope: scope, affectedOverride: affectedOverride)
    }

    init?(workflow: ResearchWorkflow, targetNodeIDs: [UUID], scope: WorkflowRerunScope, affectedOverride: [UUID]? = nil) {
        let roots = targetNodeIDs.uniqued().filter { workflow.node($0) != nil }
        guard let firstTarget = roots.first else { return nil }
        let plan = try? WorkflowExecutionPlan.compile(workflow: workflow)
        let dependencies = plan?.dependencies ?? workflow.edges.reduce(into: [UUID: Set<UUID>]()) { result, edge in
            result[edge.targetNodeID, default: []].insert(edge.sourceNodeID)
        }
        let validIDs = Set(workflow.nodes.map(\.id))
        var descendants: Set<UUID> = []
        var queue = roots
        while let current = queue.popLast() {
            for (nodeID, sources) in dependencies where sources.contains(current) {
                if descendants.insert(nodeID).inserted { queue.append(nodeID) }
            }
        }
        roots.forEach { descendants.remove($0) }
        let affected: Set<UUID>
        switch scope {
        case .nodeOnly:
            affected = Set(roots)
        case .downstream, .failedAndDownstream:
            affected = descendants.union(roots)
        }
        id = UUID()
        targetNodeID = firstTarget
        self.targetNodeIDs = roots
        self.scope = scope
        downstreamNodeIDs = workflow.nodes.map(\.id).filter { descendants.contains($0) }
        let finalAffected = affectedOverride.map { Set($0).intersection(validIDs) } ?? affected
        affectedNodeIDs = workflow.nodes.map(\.id).filter { finalAffected.contains($0) && validIDs.contains($0) }
        unrelatedNodeIDs = workflow.nodes.map(\.id).filter { !finalAffected.contains($0) }
    }

    func confirmationMessage(workflow: ResearchWorkflow) -> String {
        let titles = affectedNodeIDs.compactMap { workflow.node($0)?.title }
        let visible = titles.prefix(12).joined(separator: "、")
        let remainder = titles.count > 12 ? " 等 \(titles.count) 个节点" : ""
        let action = scope == .nodeOnly ? "只重跑此节点" : "重跑此节点及传递下游"
        return "\(action)：\(visible)\(remainder)。未受影响分支不会重新执行；上游成功输出仅在版本与输入校验一致时复用，失效上游会重新计算。"
    }
}

// MARK: - Resume eligibility

enum WorkflowResumeError: LocalizedError, Equatable {
    case runActive
    case notResumable(String)
    case missingRun(UUID)

    var errorDescription: String? {
        switch self {
        case .runActive: "已有工作流正在运行，请先停止或等待结束"
        case .notResumable(let reason): reason
        case .missingRun(let id): "找不到运行记录：\(id.uuidString.prefix(8))"
        }
    }
}

struct WorkflowResumeAssessment: Equatable {
    var canResume: Bool
    var reason: String?
    var completedNodeIDs: [UUID]
    var reusableNodeIDs: [UUID]

    static func assess(run: WorkflowRun) -> WorkflowResumeAssessment {
        switch run.status {
        case .queued, .running:
            return denied("运行仍在进行，不能从旧进程创建并行续跑")
        case .succeeded:
            return denied("本次运行已经成功，无需继续")
        case .failed, .cancelled, .interrupted:
            break
        }
        let validNodeIDs = Set(run.workflowSnapshot.nodes.map(\.id))
        guard !validNodeIDs.isEmpty else {
            return denied("旧运行缺少完整图快照，无法安全续跑")
        }
        let completed = run.nodeStates.filter { $0.status == .succeeded && validNodeIDs.contains($0.nodeID) }
        let reusable = completed.filter { $0.cacheKey != nil && !$0.outputs.isEmpty }
        guard !reusable.isEmpty else {
            return denied("没有可验证的已完成节点输出；请重新运行，而不是伪装为断点续跑")
        }
        let hasInvalidTerminal = run.nodeStates.contains { state in
            guard validNodeIDs.contains(state.nodeID) else { return false }
            return state.status == .running || state.status == .awaitingApproval || state.status == .awaitingCheckpoint
        }
        if hasInvalidTerminal {
            return denied("旧运行仍有未终结的等待状态，不能恢复原审批或进程；请先中断后重试")
        }
        return WorkflowResumeAssessment(
            canResume: true,
            reason: "创建新运行并复用校验通过的已完成输出；未完成的检查点会重新请求确认",
            completedNodeIDs: completed.map(\.nodeID),
            reusableNodeIDs: reusable.map(\.nodeID)
        )
    }

    private static func denied(_ reason: String) -> WorkflowResumeAssessment {
        WorkflowResumeAssessment(canResume: false, reason: reason, completedNodeIDs: [], reusableNodeIDs: [])
    }
}

// MARK: - Read-only run projection

struct WorkflowRunArtifactProjection: Identifiable, Equatable {
    var id: UUID { file.id }
    let nodeID: UUID
    let portID: String
    let file: WorkflowFileRef
}

struct WorkflowNodeTimelineItem: Identifiable, Equatable {
    var id: UUID { nodeID }
    let nodeID: UUID
    let title: String
    let status: WorkflowNodeStatus
    let detail: String
    let startedAt: Date?
    let finishedAt: Date?
    let duration: TimeInterval?
    let outputSummary: String?
    let logSummary: String?
    let error: String?
    let cacheHit: Bool
    let artifacts: [WorkflowRunArtifactProjection]
    let isHistorical: Bool
}

struct WorkflowRunTimelineTick: Identifiable, Equatable {
    let id: Int
    let offset: Double
    let date: Date?
}

struct WorkflowRunTimelineProjection: Identifiable, Equatable {
    let id: UUID
    let runID: UUID
    let parentRunID: UUID?
    let rootRunID: UUID?
    let status: WorkflowRunStatus
    let startedAt: Date?
    let finishedAt: Date?
    let duration: TimeInterval?
    let completedCount: Int
    let totalCount: Int
    let cacheHitCount: Int
    let nodes: [WorkflowNodeTimelineItem]
    let ticks: [WorkflowRunTimelineTick]
    let timingIsComplete: Bool
    let reason: String?

    var statusText: String {
        switch status {
        case .queued: "等待中"
        case .running: "运行中"
        case .succeeded: "已完成"
        case .failed: "失败"
        case .cancelled: "已停止"
        case .interrupted: "已中断"
        }
    }

    var durationText: String {
        guard let duration else { return "时间未知" }
        if duration < 1 { return "<1 秒" }
        if duration < 60 { return "\(Int(duration.rounded())) 秒" }
        let minutes = Int(duration) / 60
        let seconds = Int(duration) % 60
        return "\(minutes) 分 \(seconds) 秒"
    }

    var progressText: String {
        "完成 \(completedCount)/\(totalCount) · 缓存 \(cacheHitCount)"
    }

    static func project(run: WorkflowRun, referenceDate: Date = Date()) -> WorkflowRunTimelineProjection {
        let snapshotNodes = run.workflowSnapshot.nodes
        let statesByID = Dictionary(run.nodeStates.map { ($0.nodeID, $0) }, uniquingKeysWith: { first, _ in first })
        let nodes = snapshotNodes.map { node -> WorkflowNodeTimelineItem in
            let state = statesByID[node.id]
            let output = primaryOutput(in: state?.outputs ?? [:])
            var artifacts: [WorkflowRunArtifactProjection] = []
            for (portID, value) in (state?.outputs ?? [:]).sorted(by: { $0.key < $1.key }) {
                if case .fileRefs(let files) = value.payload {
                    artifacts.append(contentsOf: files.map {
                        WorkflowRunArtifactProjection(nodeID: node.id, portID: portID, file: $0)
                    })
                }
            }
            let logSummary = state?.log.last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            let end = state?.finishedAt ?? (state?.status == .running ? referenceDate : nil)
            let duration = elapsed(from: state?.startedAt, to: end)
            return WorkflowNodeTimelineItem(
                nodeID: node.id,
                title: node.title,
                status: state?.status ?? .idle,
                detail: state?.detail ?? "旧运行缺少节点状态",
                startedAt: state?.startedAt,
                finishedAt: state?.finishedAt,
                duration: duration,
                outputSummary: output?.value.summary,
                logSummary: logSummary ?? state?.error,
                error: state?.error,
                cacheHit: state?.cacheHit ?? false,
                artifacts: artifacts,
                isHistorical: true
            )
        }
        let missingStates = run.nodeStates.filter { state in !snapshotNodes.contains { $0.id == state.nodeID } }
        let extra = missingStates.map { state -> WorkflowNodeTimelineItem in
            let output = primaryOutput(in: state.outputs)
            return WorkflowNodeTimelineItem(
                nodeID: state.nodeID,
                title: "已删除节点",
                status: state.status,
                detail: state.detail,
                startedAt: state.startedAt,
                finishedAt: state.finishedAt,
                duration: elapsed(from: state.startedAt, to: state.finishedAt),
                outputSummary: output?.value.summary,
                logSummary: state.log.last ?? state.error,
                error: state.error,
                cacheHit: state.cacheHit,
                artifacts: [],
                isHistorical: true
            )
        }
        let startIsValid = run.startedAt.timeIntervalSince1970 > 0
        let start = startIsValid ? run.startedAt : nil
        let end = run.finishedAt ?? (run.status == .running ? referenceDate : nil)
        let duration = elapsed(from: start, to: end)
        let completed = run.nodeStates.filter { $0.status == .succeeded }.count
        let tickCount = 5
        let ticks = (0...tickCount).map { index in
            let fraction = Double(index) / Double(tickCount)
            let date = start.flatMap { start in duration.map { start.addingTimeInterval($0 * fraction) } }
            return WorkflowRunTimelineTick(id: index, offset: fraction, date: date)
        }
        return WorkflowRunTimelineProjection(
            id: run.id,
            runID: run.id,
            parentRunID: run.parentRunID,
            rootRunID: run.rootRunID,
            status: run.status,
            startedAt: start,
            finishedAt: run.finishedAt,
            duration: duration,
            completedCount: completed,
            totalCount: snapshotNodes.count,
            cacheHitCount: run.nodeStates.filter(\.cacheHit).count,
            nodes: nodes + extra,
            ticks: ticks,
            timingIsComplete: start != nil && duration != nil,
            reason: run.reason ?? run.error
        )
    }

    static func primaryArtifact(nodeID: UUID, outputs: [String: WorkflowValue]) -> WorkflowRunArtifactProjection? {
        let candidates = outputs.sorted { $0.key < $1.key }.flatMap { portID, value in
            guard case .fileRefs(let files) = value.payload else { return [] as [WorkflowRunArtifactProjection] }
            return files.map { WorkflowRunArtifactProjection(nodeID: nodeID, portID: portID, file: $0) }
        }
        return candidates.first { ["pdf", "md", "markdown", "html"].contains($0.file.fileName.lowercased().split(separator: ".").last.map(String.init)) }
            ?? candidates.first
    }

    static func primaryOutput(in outputs: [String: WorkflowValue]) -> (portID: String, value: WorkflowValue)? {
        guard !outputs.isEmpty else { return nil }
        let priority = ["report", "text", "markdown", "table", "file", "quality", "guidance", "manifest"]
        for port in priority {
            if let value = outputs[port] { return (port, value) }
        }
        return outputs.sorted { $0.key < $1.key }.first.map { ($0.key, $0.value) }
    }

    private static func elapsed(from start: Date?, to end: Date?) -> TimeInterval? {
        guard let start, let end, end.timeIntervalSince1970 > 0,
              start.timeIntervalSince1970 > 0 else { return nil }
        return max(0, end.timeIntervalSince(start))
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
