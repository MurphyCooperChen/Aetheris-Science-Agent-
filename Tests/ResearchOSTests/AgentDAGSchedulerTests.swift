import XCTest
@testable import ResearchOS

final class AgentDAGSchedulerTests: XCTestCase {
    func testIndependentStepsRunConcurrentlyUpToLimit() async throws {
        var plan = AgentPlan(goal: "parallel")
        let a = AgentPlanStep(clientID: "a", title: "A")
        let b = AgentPlanStep(clientID: "b", title: "B")
        let c = AgentPlanStep(clientID: "c", title: "C")
        plan.steps = [a, b, c]
        let started = LockedCount()
        let maximum = LockedCount()
        let scheduler = try AgentDAGScheduler(plan: plan, maxConcurrency: 2)
        let result = await scheduler.run { _ in
            let current = started.increment()
            maximum.observe(current)
            try await Task.sleep(nanoseconds: 80_000_000)
            started.decrement()
            return "ok"
        }
        XCTAssertEqual(maximum.maximum, 2)
        XCTAssertTrue(result.steps.allSatisfy { $0.status == .completed })
    }

    func testDependencyWaitsForParentAndDownstreamRunsAfterSuccess() async throws {
        let a = AgentPlanStep(clientID: "a", title: "A")
        var b = AgentPlanStep(clientID: "b", title: "B")
        b.dependsOn = [a.id]
        var c = AgentPlanStep(clientID: "c", title: "C")
        c.dependsOn = [b.id]
        let plan = AgentPlan(goal: "chain", steps: [a, b, c])
        let order = LockedStrings()
        let scheduler = try AgentDAGScheduler(plan: plan, maxConcurrency: 3)
        let result = await scheduler.run { step in
            order.append(step.clientID)
            return nil
        }
        XCTAssertEqual(order.values, ["a", "b", "c"])
        XCTAssertTrue(result.steps.allSatisfy { $0.status == .completed })
    }

    func testFailureBlocksTransitiveDependentsButNotIndependentBranch() async throws {
        let a = AgentPlanStep(clientID: "a", title: "A")
        var b = AgentPlanStep(clientID: "b", title: "B")
        b.dependsOn = [a.id]
        var c = AgentPlanStep(clientID: "c", title: "C")
        c.dependsOn = [b.id]
        let independent = AgentPlanStep(clientID: "free", title: "独立")
        let plan = AgentPlan(goal: "failure", steps: [a, b, c, independent])
        let scheduler = try AgentDAGScheduler(plan: plan, maxConcurrency: 4)
        let result = await scheduler.run { step in
            if step.clientID == "a" { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"]) }
            return nil
        }
        XCTAssertEqual(result.steps.first { $0.clientID == "a" }?.status, .failed)
        XCTAssertEqual(result.steps.first { $0.clientID == "b" }?.status, .blocked)
        XCTAssertEqual(result.steps.first { $0.clientID == "c" }?.status, .blocked)
        XCTAssertEqual(result.steps.first { $0.clientID == "free" }?.status, .completed)
    }

    func testRejectsCycleAndMissingDependency() {
        let a = UUID(), b = UUID()
        let cycle = AgentPlan(goal: "cycle", steps: [
            AgentPlanStep(id: a, title: "A", dependsOn: [b]),
            AgentPlanStep(id: b, title: "B", dependsOn: [a])
        ])
        XCTAssertThrowsError(try AgentDAGScheduler(plan: cycle))
        var missing = AgentPlan(goal: "missing", steps: [AgentPlanStep(title: "A")])
        missing.steps[0].dependsOn = [UUID()]
        XCTAssertThrowsError(try AgentDAGScheduler(plan: missing))
    }

    func testRuntimeBlocksDependentsAndPreservesIndependentStep() {
        let a = AgentPlanStep(clientID: "a", title: "A")
        var b = AgentPlanStep(clientID: "b", title: "B", dependsOn: [a.id])
        var c = AgentPlanStep(clientID: "c", title: "C", dependsOn: [b.id])
        let free = AgentPlanStep(clientID: "free", title: "Free")
        var plan = AgentPlan(goal: "g", steps: [a, b, c, free])
        AgentPlanEngine.mark(stepID: a.id, status: .failed, plan: &plan)
        let blocked = AgentPlanEngine.blockDependents(of: a.id, plan: &plan)
        XCTAssertEqual(Set(blocked), [b.id, c.id])
        XCTAssertEqual(plan.steps.first { $0.id == b.id }?.status, .blocked)
        XCTAssertEqual(plan.steps.first { $0.id == c.id }?.status, .blocked)
        XCTAssertEqual(plan.steps.first { $0.id == free.id }?.status, .pending)
    }
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private(set) var maximum = 0

    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        maximum = max(maximum, value)
        return value
    }

    func decrement() {
        lock.lock(); value -= 1; lock.unlock()
    }

    func observe(_ value: Int) {
        lock.lock(); maximum = max(maximum, value); lock.unlock()
    }
}

private final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []
    var values: [String] { lock.lock(); defer { lock.unlock() }; return storage }
    func append(_ value: String) { lock.lock(); storage.append(value); lock.unlock() }
}
