import Foundation
import CryptoKit

// MARK: - Conversational plan

enum AgentPlanStepStatus: String, Codable, Equatable {
    case pending, ready, running, waitingApproval, completed, failed, skipped, blocked
}

enum AgentPlanRisk: String, Codable, Equatable {
    case low, medium, high
}

struct AgentPlanStep: Identifiable, Codable, Equatable {
    var id: UUID
    var clientID: String
    var title: String
    var instruction: String
    var dependsOn: [UUID]
    var status: AgentPlanStepStatus
    var risk: AgentPlanRisk
    var requiresApproval: Bool
    var toolCallIDs: [String]
    var outputSummary: String
    var updatedAt: Date
    /// 计划步骤落到画布后的节点 ID；旧会话缺省为 nil。
    var canvasNodeID: UUID?

    init(
        id: UUID = UUID(),
        clientID: String = "",
        title: String,
        instruction: String = "",
        dependsOn: [UUID] = [],
        risk: AgentPlanRisk = .low,
        requiresApproval: Bool = false
    ) {
        self.id = id
        self.clientID = clientID.isEmpty ? id.uuidString : clientID
        self.title = title
        self.instruction = instruction
        self.dependsOn = dependsOn
        self.status = .pending
        self.risk = risk
        self.requiresApproval = requiresApproval || risk == .high
        self.toolCallIDs = []
        self.outputSummary = ""
        self.updatedAt = Date()
        self.canvasNodeID = nil
    }
}

struct AgentPlan: Identifiable, Codable, Equatable {
    var id: UUID
    var goal: String
    var steps: [AgentPlanStep]
    var createdAt: Date
    var updatedAt: Date
    var revision: Int
    var source: String

    init(id: UUID = UUID(), goal: String = "", steps: [AgentPlanStep] = [], source: String = "model") {
        self.id = id
        self.goal = goal
        self.steps = steps
        self.createdAt = Date()
        self.updatedAt = createdAt
        self.revision = 1
        self.source = source
    }

    var openStepCount: Int {
        steps.filter { [.pending, .ready, .running, .waitingApproval, .failed, .blocked].contains($0.status) }.count
    }
}

struct AgentResourceBudget: Codable, Equatable {
    var maxModelCalls: Int
    var maxToolCalls: Int
    var maxEstimatedInputCharacters: Int
    var maxWallClockSeconds: TimeInterval

    static func forEffort(_ effort: ReasoningEffort?) -> AgentResourceBudget {
        switch effort {
        case .off, .light: return AgentResourceBudget(maxModelCalls: 12, maxToolCalls: 24, maxEstimatedInputCharacters: 360_000, maxWallClockSeconds: 900)
        case .medium: return AgentResourceBudget(maxModelCalls: 24, maxToolCalls: 48, maxEstimatedInputCharacters: 720_000, maxWallClockSeconds: 1_800)
        case .high: return AgentResourceBudget(maxModelCalls: 40, maxToolCalls: 80, maxEstimatedInputCharacters: 1_440_000, maxWallClockSeconds: 3_600)
        case .max, .highest, .ultra: return AgentResourceBudget(maxModelCalls: 60, maxToolCalls: 120, maxEstimatedInputCharacters: 2_400_000, maxWallClockSeconds: 5_400)
        case .none: return AgentResourceBudget(maxModelCalls: 24, maxToolCalls: 48, maxEstimatedInputCharacters: 720_000, maxWallClockSeconds: 1_800)
        }
    }
}

enum AgentPlanError: LocalizedError, Equatable {
    case empty, duplicateID, missingDependency, cycle, emptyTitle, tooManySteps

    var errorDescription: String? {
        switch self {
        case .empty: "计划至少需要一个步骤。"
        case .duplicateID: "计划步骤 ID 重复。"
        case .missingDependency: "计划依赖了不存在的步骤。"
        case .cycle: "计划依赖存在环路。"
        case .emptyTitle: "计划步骤标题不能为空。"
        case .tooManySteps: "普通对话计划最多 8 步；更复杂的任务请创建 Mission。"
        }
    }
}

enum AgentPlanEngine {
    static func validate(_ plan: AgentPlan) -> [AgentPlanError] {
        guard !plan.steps.isEmpty else { return [.empty] }
        guard plan.steps.count <= 8 else { return [.tooManySteps] }
        let ids = Set(plan.steps.map(\.id))
        guard ids.count == plan.steps.count else { return [.duplicateID] }
        var errors: [AgentPlanError] = []
        for step in plan.steps {
            if step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { errors.append(.emptyTitle) }
            if step.dependsOn.contains(where: { !ids.contains($0) || $0 == step.id }) { errors.append(.missingDependency) }
        }
        if hasCycle(plan.steps) { errors.append(.cycle) }
        return Array(Set(errors))
    }

    static func readySteps(in plan: AgentPlan) -> [AgentPlanStep] {
        let byID = Dictionary(uniqueKeysWithValues: plan.steps.map { ($0.id, $0) })
        return plan.steps.filter { step in
            guard step.status == .pending || step.status == .ready else { return false }
            return step.dependsOn.allSatisfy { byID[$0]?.status == .completed || byID[$0]?.status == .skipped }
        }
    }

    static func mark(stepID: UUID, status: AgentPlanStepStatus, output: String? = nil, plan: inout AgentPlan) {
        guard let index = plan.steps.firstIndex(where: { $0.id == stepID }) else { return }
        plan.steps[index].status = status
        if let output { plan.steps[index].outputSummary = String(output.prefix(1_000)) }
        plan.steps[index].updatedAt = Date()
        plan.updatedAt = Date()
    }

    static func mergeModelUpdate(_ incoming: AgentPlan, previous: AgentPlan?) -> AgentPlan {
        guard let previous else { return incoming }
        var merged = incoming
        merged.revision = previous.revision + 1
        let oldByClient = Dictionary(uniqueKeysWithValues: previous.steps.map { ($0.clientID, $0) })
        var idMapping: [UUID: UUID] = [:]
        for index in merged.steps.indices {
            if let old = oldByClient[merged.steps[index].clientID] {
                idMapping[merged.steps[index].id] = old.id
                merged.steps[index].id = old.id
                merged.steps[index].status = old.status
                merged.steps[index].toolCallIDs = old.toolCallIDs
                merged.steps[index].outputSummary = old.outputSummary
                merged.steps[index].canvasNodeID = old.canvasNodeID
            }
        }
        for index in merged.steps.indices {
            merged.steps[index].dependsOn = merged.steps[index].dependsOn.map { idMapping[$0] ?? $0 }
        }
        return merged
    }

    static func revise(_ edited: AgentPlan, plan: inout AgentPlan) throws {
        guard validate(edited).isEmpty else { throw validate(edited).first ?? .empty }
        let previous = Dictionary(uniqueKeysWithValues: plan.steps.map { ($0.id, $0) })
        var revised = edited
        revised.revision = plan.revision + 1
        revised.updatedAt = Date()
        for index in revised.steps.indices {
            if let old = previous[revised.steps[index].id] {
                revised.steps[index].status = old.status
                revised.steps[index].toolCallIDs = old.toolCallIDs
                revised.steps[index].outputSummary = old.outputSummary
                revised.steps[index].canvasNodeID = old.canvasNodeID
            }
        }
        plan = revised
    }

    /// Parses a small {"goal","steps":[...]} object. Client IDs are mapped to
    /// stable UUIDs and dependencies are resolved in a second pass.
    static func parse(_ text: String, goal: String) -> AgentPlan? {
        guard let json = extractJSON(text),
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawSteps = (object["steps"] as? [Any]) ?? (object["tasks"] as? [Any]) else { return nil }
        var steps: [AgentPlanStep] = []
        var ids: [String: UUID] = [:]
        for raw in rawSteps {
            guard let dict = raw as? [String: Any],
                  let title = (dict["title"] as? String) ?? (dict["name"] as? String),
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let clientID = (dict["id"] as? String) ?? "step-\(steps.count + 1)"
            let riskRaw = (dict["risk"] as? String)?.lowercased() ?? "low"
            let risk = AgentPlanRisk(rawValue: riskRaw) ?? (["high", "dangerous"].contains(riskRaw) ? .high : .medium)
            let approval = dict["requiresApproval"] as? Bool ?? false
            let step = AgentPlanStep(
                clientID: clientID,
                title: title,
                instruction: (dict["instruction"] as? String) ?? (dict["description"] as? String) ?? "",
                risk: risk,
                requiresApproval: approval
            )
            ids[clientID] = step.id
            steps.append(step)
        }
        for (index, raw) in rawSteps.enumerated() {
            guard let dict = raw as? [String: Any] else { return nil }
            let dependencies = (dict["dependsOn"] as? [Any]) ?? (dict["dependencies"] as? [Any]) ?? []
            var resolved: [UUID] = []
            for dependency in dependencies {
                guard let clientID = dependency as? String, let id = ids[clientID] else { return nil }
                resolved.append(id)
            }
            steps[index].dependsOn = resolved
        }
        let parsed = AgentPlan(goal: (object["goal"] as? String) ?? goal, steps: steps)
        return validate(parsed).isEmpty ? parsed : nil
    }

    static let plannerPrompt = """
    当任务需要三步以上工具操作时，先输出简短计划。只输出 JSON：
    {"goal":"...","steps":[{"id":"s1","title":"...","instruction":"...","dependsOn":[],"risk":"low|medium|high","requiresApproval":false}]}
    最多 8 步；依赖只能引用前面的 id；读写/执行命令/外发操作标为 high 或 requiresApproval=true。
    普通问答、解释、单次读取不要创建计划。计划不是审批，实际危险工具仍需用户逐次批准。
    """

    private static func hasCycle(_ steps: [AgentPlanStep]) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, $0) })
        var visiting = Set<UUID>(), visited = Set<UUID>()
        func visit(_ id: UUID) -> Bool {
            if visiting.contains(id) { return true }
            if visited.contains(id) { return false }
            visiting.insert(id)
            for dependency in byID[id]?.dependsOn ?? [] where visit(dependency) { return true }
            visiting.remove(id)
            visited.insert(id)
            return false
        }
        return steps.contains { visit($0.id) }
    }

    private static func extractJSON(_ text: String) -> String? {
        if let start = text.range(of: "```json"),
           let end = text.range(of: "```", range: start.upperBound..<text.endIndex) {
            return String(text[start.upperBound..<end.lowerBound])
        }
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first < last else { return nil }
        return String(text[first...last])
    }
}

// MARK: - Plan ↔ canvas bridge

/// Builds an additive canvas diff from an approved conversational plan.
/// Existing node layout and parameters are never rewritten by this bridge.
enum AgentPlanCanvasBridge {
    static let sourceStepParameter = "source_plan_step_id"
    static let planIDParameter = "source_plan_id"
    static let legacyPrefix = "plan-step-"

    struct BuildResult {
        var arguments: [String: Any]
        /// Step UUID string -> node UUID for both recovered and newly added nodes.
        var nodeIDsByStepID: [String: UUID]
        var newStepIDs: [UUID]
        var skippedMappedSteps: Int
        var unresolvedDependencies: [String]
    }

    static func stepToken(_ step: AgentPlanStep) -> String {
        "plan-step-\(step.id.uuidString)"
    }

    static func stepID(from planStepID: String, plan: AgentPlan) -> UUID? {
        if let uuid = UUID(uuidString: planStepID),
           plan.steps.contains(where: { $0.id == uuid }) { return uuid }
        if planStepID.hasPrefix(legacyPrefix) {
            let raw = String(planStepID.dropFirst(legacyPrefix.count))
            if let uuid = UUID(uuidString: raw),
               plan.steps.contains(where: { $0.id == uuid }) { return uuid }
            if let index = Int(raw), plan.steps.indices.contains(index) {
                return plan.steps[index].id
            }
        }
        if let index = Int(planStepID), plan.steps.indices.contains(index) {
            return plan.steps[index].id
        }
        return nil
    }

    @MainActor
    static func makeProposal(
        plan: AgentPlan,
        workflow: ResearchWorkflow,
        registry: WorkflowNodeRegistry = .shared,
        startX: Double = 80,
        startY: Double = 100
    ) throws -> BuildResult {
        guard let analysisDefinition = registry.definition(for: "agent_analysis") else {
            throw AgentCanvasError.unregisteredNodeType("agent_analysis")
        }
        var nodeIDs: [UUID: UUID] = [:]
        for step in plan.steps {
            if let mapped = step.canvasNodeID, workflow.node(mapped) != nil {
                nodeIDs[step.id] = mapped
            } else if step.canvasNodeID != nil {
                // The node was deleted; treat the stale mapping as absent so
                // this action can regenerate it instead of targeting thin air.
                nodeIDs.removeValue(forKey: step.id)
            }
        }
        // Recover mappings after an app restart even if the conversation's
        // optional canvasNodeID was not persisted by an older build.
        for node in workflow.nodes {
            guard let raw = node.parameters[sourceStepParameter]?.stringValue,
                  let stepID = UUID(uuidString: raw),
                  plan.steps.contains(where: { $0.id == stepID }) else { continue }
            nodeIDs[stepID] = node.id
        }

        var nodes: [[String: Any]] = []
        var proposedNodeValues: [UUID: WorkflowNode] = [:]
        var newStepIDs: [UUID] = []
        var skipped = 0
        for (index, step) in plan.steps.enumerated() {
            if nodeIDs[step.id] != nil {
                skipped += 1
                continue
            }
            let nodeID = deterministicUUID("\(workflow.id.uuidString)|\(plan.id.uuidString)|\(step.id.uuidString)")
            if let existing = workflow.node(nodeID) {
                guard existing.parameters[sourceStepParameter]?.stringValue == step.id.uuidString else {
                    throw AgentCanvasError.duplicateNodeID(nodeID.uuidString)
                }
                nodeIDs[step.id] = nodeID
                skipped += 1
                continue
            }
            let instruction = [step.instruction, "来源：对话计划第 \(index + 1) 步；执行前核对上游输入与项目上下文。"]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
            let originX = max(startX, (workflow.nodes.map { $0.x + $0.width }.max() ?? startX - 80) + 80)
            nodes.append([
                "id": nodeID.uuidString,
                "kind": "agent_analysis",
                "title": String(step.title.prefix(120)),
                "x": originX + Double((newStepIDs.count % 3) * 300),
                "y": startY + Double((newStepIDs.count / 3) * 230),
                "parameters": [
                    "instruction": instruction,
                    sourceStepParameter: step.id.uuidString,
                    planIDParameter: plan.id.uuidString
                ]
            ])
            proposedNodeValues[nodeID] = WorkflowNode(
                id: nodeID,
                kind: "agent_analysis",
                title: step.title,
                x: 0,
                y: 0,
                parameters: [
                    "instruction": .string(instruction),
                    sourceStepParameter: .string(step.id.uuidString),
                    planIDParameter: .string(plan.id.uuidString)
                ],
                inputs: analysisDefinition.inputs,
                outputs: analysisDefinition.outputs
            )
            nodeIDs[step.id] = nodeID
            newStepIDs.append(step.id)
        }

        let existingEdgeKeys = Set(workflow.edges.map { edge in
            edgeKey(source: edge.sourceNodeID, sourcePort: edge.sourcePortID,
                    target: edge.targetNodeID, targetPort: edge.targetPortID)
        })
        var edges: [[String: Any]] = []
        var edgeKeys = existingEdgeKeys
        var unresolved: [String] = []
        for step in plan.steps {
            guard let targetID = nodeIDs[step.id],
                  let target = graphNode(id: targetID, workflow: workflow, proposedNodes: proposedNodeValues) else { continue }
            for dependencyID in step.dependsOn {
                guard let sourceID = nodeIDs[dependencyID], sourceID != targetID,
                      let source = graphNode(id: sourceID, workflow: workflow, proposedNodes: proposedNodeValues) else { continue }
                // Any existing edge between the two nodes satisfies the plan
                // dependency; do not stack semantically duplicate cables.
                let alreadyConnected = workflow.edges.contains {
                    $0.sourceNodeID == sourceID && $0.targetNodeID == targetID
                } || edges.contains { raw in
                    raw["source_node_id"] as? String == sourceID.uuidString
                        && raw["target_node_id"] as? String == targetID.uuidString
                }
                if alreadyConnected { continue }
                guard let connection = compatibleConnection(from: source, to: target, workflow: workflow, plannedEdges: edges) else {
                    unresolved.append("\(source.title) → \(target.title)")
                    continue
                }
                let key = edgeKey(source: sourceID, sourcePort: connection.sourcePort,
                                  target: targetID, targetPort: connection.targetPort)
                guard !edgeKeys.contains(key) else { continue }
                edgeKeys.insert(key)
                edges.append([
                    "id": deterministicUUID("\(workflow.id.uuidString)|plan-edge|\(sourceID.uuidString)|\(source.outputs.first?.id ?? "")|\(targetID.uuidString)|\(connection.targetPort)").uuidString,
                    "source_node_id": sourceID.uuidString,
                    "source_port": connection.sourcePort,
                    "target_node_id": targetID.uuidString,
                    "target_port": connection.targetPort
                ])
            }
        }

        var arguments: [String: Any] = [:]
        if !nodes.isEmpty { arguments["nodes"] = nodes }
        if !edges.isEmpty { arguments["edges"] = edges }
        return BuildResult(
            arguments: arguments,
            nodeIDsByStepID: Dictionary(uniqueKeysWithValues: plan.steps.compactMap { step in
                nodeIDs[step.id].map { (step.id.uuidString, $0) }
            }),
            newStepIDs: newStepIDs,
            skippedMappedSteps: skipped,
            unresolvedDependencies: Array(Set(unresolved)).sorted()
        )
    }

    private static func graphNode(
        id: UUID,
        workflow: ResearchWorkflow,
        proposedNodes: [UUID: WorkflowNode]
    ) -> WorkflowNode? {
        workflow.node(id) ?? proposedNodes[id]
    }

    private static func compatibleConnection(
        from source: WorkflowNode,
        to target: WorkflowNode,
        workflow: ResearchWorkflow,
        plannedEdges: [[String: Any]]
    ) -> (sourcePort: String, targetPort: String)? {
        let preferredInputOrder = ["documents", "tables", "dataset", "report", "text", "paper_refs", "dataset_refs", "citations"]
        let inputs = target.inputs.enumerated().sorted { lhs, rhs in
            let lhsRank = preferredInputOrder.firstIndex(of: lhs.element.id) ?? preferredInputOrder.count
            let rhsRank = preferredInputOrder.firstIndex(of: rhs.element.id) ?? preferredInputOrder.count
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.element.isRequired != rhs.element.isRequired { return lhs.element.isRequired && !rhs.element.isRequired }
            return lhs.offset < rhs.offset
        }.map(\.element)
        for input in inputs {
            guard !input.id.isEmpty else { continue }
            let occupied = workflow.edges.contains { $0.targetNodeID == target.id && $0.targetPortID == input.id }
                || plannedEdges.contains {
                    $0["target_node_id"] as? String == target.id.uuidString
                        && $0["target_port"] as? String == input.id
                }
            if occupied && !input.allowsMultipleConnections { continue }
            for output in source.outputs where input.kind.accepts(output.kind) {
                if input.kind == .control || output.kind == .control { continue }
                return (output.id, input.id)
            }
        }
        return nil
    }

    private static func edgeKey(source: UUID, sourcePort: String, target: UUID, targetPort: String) -> String {
        "\(source.uuidString)|\(sourcePort)|\(target.uuidString)|\(targetPort)"
    }

    private static func deterministicUUID(_ text: String) -> UUID {
        let digest = SHA256.hash(data: Data(text.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        var formatted = ""
        for (index, character) in hex.enumerated() {
            if index == 8 || index == 12 || index == 16 || index == 20 { formatted.append("-") }
            formatted.append(character)
        }
        return UUID(uuidString: formatted) ?? UUID()
    }
}

// MARK: - Runtime budget accounting

struct AgentRunBudgetState: Equatable {
    let budget: AgentResourceBudget
    private(set) var modelCalls = 0
    private(set) var toolCalls = 0
    private(set) var estimatedInputCharacters = 0
    let startedAt = Date()

    mutating func recordModel(inputCharacters: Int) throws {
        modelCalls += 1
        estimatedInputCharacters += max(0, inputCharacters)
        guard modelCalls <= budget.maxModelCalls else { throw AgentBudgetExceeded.modelCalls }
        guard estimatedInputCharacters <= budget.maxEstimatedInputCharacters else { throw AgentBudgetExceeded.contextCharacters }
        guard Date().timeIntervalSince(startedAt) <= budget.maxWallClockSeconds else { throw AgentBudgetExceeded.wallClock }
    }

    mutating func recordTool() throws {
        toolCalls += 1
        guard toolCalls <= budget.maxToolCalls else { throw AgentBudgetExceeded.toolCalls }
    }
}

enum AgentBudgetExceeded: LocalizedError, Equatable {
    case modelCalls, toolCalls, contextCharacters, wallClock

    var errorDescription: String? {
        switch self {
        case .modelCalls: "已达到本轮模型调用预算；请根据已有结果继续追问或拆分任务。"
        case .toolCalls: "已达到本轮工具调用预算；请先检查已有结果，再决定是否继续。"
        case .contextCharacters: "已达到本轮上下文处理预算；请新建会话或缩小任务范围。"
        case .wallClock: "已达到本轮运行时间预算；已保留当前产物，可从会话继续。"
        }
    }
}
