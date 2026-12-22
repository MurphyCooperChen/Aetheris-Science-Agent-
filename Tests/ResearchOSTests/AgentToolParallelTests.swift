import XCTest
@testable import ResearchOS

final class AgentToolParallelTests: XCTestCase {
    func testThreeIndependentOperationsActuallyRunConcurrently() async {
        let counter = ConcurrencyCounter()
        let calls = (0..<3).map { ModelWireToolCall(id: "\($0)", name: "read_file", argumentsJSON: "{}") }
        let start = Date()
        let results = await AgentParallelToolRunner.run(calls, maxConcurrency: 3) { call in
            let active = await counter.enter()
            try? await Task.sleep(nanoseconds: 150_000_000)
            await counter.leave()
            return AgentToolBatchResult(callID: call.id, name: call.name, resultText: "ok", failed: false, duration: 0.15)
        }
        let elapsed = Date().timeIntervalSince(start)
        let peak = await counter.peak
        XCTAssertEqual(results.count, 3)
        XCTAssertGreaterThanOrEqual(peak, 2, "必须真正并发，而非形式上的 TaskGroup")
        XCTAssertLessThan(elapsed, 0.40, "串行至少约 0.45s；并发应显著更低")
    }

    func testEmptyBatchReturnsNoResults() async {
        let results = await AgentParallelToolRunner.run([]) { call in
            AgentToolBatchResult(callID: call.id, name: call.name, resultText: "", failed: false, duration: 0)
        }
        XCTAssertTrue(results.isEmpty)
    }
}

private actor ConcurrencyCounter {
    private var active = 0
    private(set) var peak = 0
    func enter() -> Int {
        active += 1
        peak = max(peak, active)
        return active
    }
    func leave() { active -= 1 }
}
