import Foundation

/// Dependency-aware scheduler for conversational plan steps.
///
/// It intentionally knows nothing about model providers or SwiftUI. Callers
/// supply the operation; independent ready steps may run concurrently up to
/// `maxConcurrency`. Approval-bound operations should use concurrency 1.
actor AgentDAGScheduler {
    enum SchedulingError: LocalizedError, Equatable {
        case invalidPlan([AgentPlanError])
        case cancelled

        var errorDescription: String? {
            switch self {
            case .invalidPlan(let errors): errors.map(\.localizedDescription).joined(separator: "；")
            case .cancelled: "DAG 调度已取消；未开始的步骤保持阻塞/待执行。"
            }
        }
    }

    private(set) var plan: AgentPlan
    let maxConcurrency: Int
    private var running: Set<UUID> = []
    private var completed: Set<UUID> = []
    private var failed: Set<UUID> = []
    private var cancelled = false

    init(plan: AgentPlan, maxConcurrency: Int = 3) throws {
        let errors = AgentPlanEngine.validate(plan)
        guard errors.isEmpty else { throw SchedulingError.invalidPlan(errors) }
        self.plan = plan
        self.maxConcurrency = max(1, min(8, maxConcurrency))
        for step in plan.steps where step.status == .completed || step.status == .skipped {
            completed.insert(step.id)
        }
        for step in plan.steps where step.status == .failed {
            failed.insert(step.id)
        }
    }

    struct Event: Equatable {
        var stepID: UUID
        var status: AgentPlanStepStatus
        var output: String?
    }

    /// Runs until all reachable work settles. Returns the final plan. Step
    /// failures do not throw away successful independent work; their transitive
    /// dependents become blocked and the failed step remains failed.
    func run(
        operation: @Sendable @escaping (AgentPlanStep) async throws -> String?
    ) async -> AgentPlan {
        await withTaskGroup(of: Event.self) { group in
            var iterator = makeReadyIterator()
            while true {
                if Task.isCancelled {
                    cancelled = true
                    group.cancelAll()
                }
                while !cancelled, running.count < maxConcurrency, let id = iterator.next() {
                    guard let step = plan.steps.first(where: { $0.id == id }) else { continue }
                    running.insert(id)
                    AgentPlanEngine.mark(stepID: id, status: .running, plan: &plan)
                    group.addTask {
                        do {
                            let output = try await operation(step)
                            return Event(stepID: id, status: .completed, output: output)
                        } catch is CancellationError {
                            return Event(stepID: id, status: .blocked, output: "已取消")
                        } catch {
                            return Event(stepID: id, status: .failed, output: error.localizedDescription)
                        }
                    }
                }
                guard !running.isEmpty else { break }
                guard let event = await group.next() else { break }
                running.remove(event.stepID)
                AgentPlanEngine.mark(stepID: event.stepID, status: event.status, output: event.output, plan: &plan)
                if event.status == .completed {
                    completed.insert(event.stepID)
                } else if event.status == .failed {
                    failed.insert(event.stepID)
                    blockDependents(of: event.stepID)
                }
                iterator = makeReadyIterator()
            }
            for await event in group {
                running.remove(event.stepID)
                AgentPlanEngine.mark(stepID: event.stepID, status: event.status, output: event.output, plan: &plan)
                if event.status == .failed {
                    failed.insert(event.stepID)
                    blockDependents(of: event.stepID)
                } else if event.status == .completed {
                    completed.insert(event.stepID)
                }
            }
        }
        if cancelled {
            for index in plan.steps.indices where plan.steps[index].status == .running || plan.steps[index].status == .ready {
                plan.steps[index].status = .pending
            }
        }
        return plan
    }

    /// IDs whose dependencies are satisfied and which have not run yet.
    func readyStepIDs() -> [UUID] {
        let done = completed
        let blocked = Set(plan.steps.filter { $0.status == .blocked }.map(\.id))
        return plan.steps.compactMap { step in
            guard !done.contains(step.id), !failed.contains(step.id), !blocked.contains(step.id),
                  !running.contains(step.id),
                  [.pending, .ready].contains(step.status),
                  step.dependsOn.allSatisfy({ done.contains($0) }) else { return nil }
            return step.id
        }
    }

    private func makeReadyIterator() -> IndexingIterator<[UUID]> {
        readyStepIDs().makeIterator()
    }

    private func blockDependents(of failedID: UUID) {
        var changed = true
        var blockedIDs = Set<UUID>()
        while changed {
            changed = false
            for index in plan.steps.indices where [.pending, .ready].contains(plan.steps[index].status) {
                let hasFailedDependency = plan.steps[index].dependsOn.contains { id in
                    failed.contains(id) || blockedIDs.contains(id)
                }
                guard hasFailedDependency else { continue }
                let id = plan.steps[index].id
                AgentPlanEngine.mark(stepID: id, status: .blocked, output: "上游步骤失败，未执行", plan: &plan)
                blockedIDs.insert(id)
                changed = true
            }
        }
    }
}

extension AgentPlanEngine {
    /// Runtime-side propagation for the existing conversational loop.
    static func blockDependents(of failedID: UUID, plan: inout AgentPlan) -> [UUID] {
        var blocked: [UUID] = []
        var blockedIDs = Set<UUID>([failedID])
        var changed = true
        while changed {
            changed = false
            for index in plan.steps.indices where [.pending, .ready].contains(plan.steps[index].status) {
                guard plan.steps[index].dependsOn.contains(where: { blockedIDs.contains($0) }) else { continue }
                let id = plan.steps[index].id
                mark(stepID: id, status: .blocked, output: "上游步骤失败或被拒绝", plan: &plan)
                blocked.append(id)
                blockedIDs.insert(id)
                changed = true
            }
        }
        return blocked
    }

    static func nextReadyStep(in plan: AgentPlan) -> AgentPlanStep? {
        readySteps(in: plan).first
    }
}
