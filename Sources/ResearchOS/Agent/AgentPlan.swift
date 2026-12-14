import Foundation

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
