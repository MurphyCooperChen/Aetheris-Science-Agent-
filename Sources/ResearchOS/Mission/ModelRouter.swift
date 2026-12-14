import Foundation

@MainActor
struct ModelRouter {
    let profiles: [ModelProfile]
    /// 用户在输入框明确选择的模型优先于成本自动路由。
    var preferredProfileID: UUID?
    var routingPolicy: ModelRoutingPolicy = .selectedProvider

    func profile(for task: MissionTask) -> ModelProfile? {
        if let forcedID = task.forcedProfileID,
           let forced = profiles.first(where: { $0.id == forcedID }) {
            return forced.isEnabled && routingPolicy.allows(forced) ? forced : nil
        }
        if let preferredProfileID,
           let preferred = profiles.first(where: { $0.id == preferredProfileID }) {
            return preferred.isEnabled && routingPolicy.allows(preferred) ? preferred : nil
        }
        let allowed = profiles.filter { $0.isEnabled && routingPolicy.allows($0) }
        let capable = allowed.filter { $0.supports(task.requiredCapability) }
        let candidates = capable.isEmpty ? allowed : capable
        return candidates.sorted { lhs, rhs in
            let lhsCost = lhs.estimatedInputCost ?? Double.greatestFiniteMagnitude
            let rhsCost = rhs.estimatedInputCost ?? Double.greatestFiniteMagnitude
            if lhsCost != rhsCost { return lhsCost < rhsCost }
            return lhs.createdAt < rhs.createdAt
        }.first
    }

    func client(for task: MissionTask) throws -> (profile: ModelProfile, client: any AgentModelClient) {
        guard let profile = profile(for: task) else { throw WorkflowExecutionError.noModel }
        let key: String
        if profile.provider == .aetherisCloud {
            key = ""
        } else {
            key = try KeychainStore.shared.read(for: profile.id) ?? ""
        }
        if key.isEmpty && profile.provider == .anthropic { throw AgentModelError.missingAPIKey }
        return (profile, AgentClientFactory.make(profile: profile, apiKey: key))
    }

    /// 调用前的硬预算检查。成本未知时只受调用次数约束。
    func assertCanSpend(_ usage: MissionUsage, budget: MissionBudget) throws {
        if usage.modelCalls >= budget.maxModelCalls {
            throw MissionError.budgetExceeded("已达到单次任务模型调用上限 \(budget.maxModelCalls) 次")
        }
        // 成本上限已取消；云端余额由服务端真实 usage 计费与拒绝策略控制。
    }
}

extension ModelProfile {
    var estimatedInputCost: Double? { inputCostPerMillion }

    func estimatedCost(inputCharacters: Int, outputCharacters: Int) -> (cost: Double, known: Bool) {
        guard let input = inputCostPerMillion, let output = outputCostPerMillion else { return (0, false) }
        // 粗估：3 字符 ≈ 1 token；仅用于预算护栏，不作为账单。
        let inputTokens = Double(inputCharacters) / 3.0
        let outputTokens = Double(outputCharacters) / 3.0
        return ((inputTokens / 1_000_000 * input) + (outputTokens / 1_000_000 * output), true)
    }
}

/// 采集每次模型调用的字符量与估算成本；线程约束为主 Actor。
@MainActor
final class MissionUsageCollector {
    private(set) var usage = MissionUsage()
    private let budget: MissionBudget

    init(budget: MissionBudget) { self.budget = budget }

    func beforeCall() throws {
        if usage.modelCalls >= budget.maxModelCalls {
            throw MissionError.budgetExceeded("已达到模型调用上限 \(budget.maxModelCalls) 次")
        }
        // 不再按本地估算成本停止；仅保留模型调用次数安全上限。
    }

    func record(profile: ModelProfile, inputCharacters: Int, outputCharacters: Int) {
        usage.modelCalls += 1
        usage.inputCharacters += inputCharacters
        usage.outputCharacters += outputCharacters
        let estimate = profile.estimatedCost(inputCharacters: inputCharacters, outputCharacters: outputCharacters)
        usage.estimatedCost += estimate.cost
        if !estimate.known { usage.unknownCostCalls += 1 }
    }
}
