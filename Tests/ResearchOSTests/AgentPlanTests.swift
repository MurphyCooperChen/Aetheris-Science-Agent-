import XCTest
@testable import ResearchOS

final class AgentPlanTests: XCTestCase {
    func testParsePlanResolvesDependenciesAndRisk() throws {
        let text = """
        ```json
        {"goal":"分析数据","steps":[
          {"id":"s1","title":"读取数据","instruction":"确认字段"},
          {"id":"s2","title":"运行统计","dependsOn":["s1"],"risk":"high","requiresApproval":true}
        ]}
        ```
        """
        let plan = try XCTUnwrap(AgentPlanEngine.parse(text, goal: "fallback"))
        XCTAssertEqual(plan.goal, "分析数据")
        XCTAssertEqual(plan.steps.count, 2)
        XCTAssertEqual(plan.steps[1].dependsOn, [plan.steps[0].id])
        XCTAssertEqual(plan.steps[1].risk, .high)
        XCTAssertTrue(plan.steps[1].requiresApproval)
        XCTAssertEqual(AgentPlanEngine.readySteps(in: plan).map(\.id), [plan.steps[0].id])
    }

    func testRejectsMissingDependencyCycleAndTooManySteps() throws {
        let missing = AgentPlan(goal: "x", steps: [
            AgentPlanStep(clientID: "a", title: "A", dependsOn: [UUID()])
        ])
        XCTAssertTrue(AgentPlanEngine.validate(missing).contains(.missingDependency))

        let aID = UUID(), bID = UUID()
        let cycle = AgentPlan(goal: "cycle", steps: [
            AgentPlanStep(id: aID, title: "A", dependsOn: [bID]),
            AgentPlanStep(id: bID, title: "B", dependsOn: [aID])
        ])
        XCTAssertTrue(AgentPlanEngine.validate(cycle).contains(.cycle))

        let many = AgentPlan(goal: "many", steps: (0...12).map { AgentPlanStep(title: "步骤 \($0)") })
        XCTAssertTrue(AgentPlanEngine.validate(many).contains(.tooManySteps))
    }

    func testModelUpdatePreservesStableIDsAndExecutionState() throws {
        let first = try XCTUnwrap(AgentPlanEngine.parse(
            #"{"goal":"g","steps":[{"id":"s1","title":"旧标题"}]}"#, goal: "g"
        ))
        var running = first
        AgentPlanEngine.mark(stepID: first.steps[0].id, status: .running, output: "读取中", plan: &running)
        let mappedNodeID = UUID()
        running.steps[0].canvasNodeID = mappedNodeID
        var incoming = try XCTUnwrap(AgentPlanEngine.parse(
            #"{"goal":"g","steps":[{"id":"s1","title":"新标题"},{"id":"s2","title":"下一步"}]}"#, goal: "g"
        ))
        incoming.revision = 1
        let merged = AgentPlanEngine.mergeModelUpdate(incoming, previous: running)
        XCTAssertEqual(merged.revision, 2)
        XCTAssertEqual(merged.steps[0].id, first.steps[0].id)
        XCTAssertEqual(merged.steps[0].status, .running)
        XCTAssertEqual(merged.steps[0].outputSummary, "读取中")
        XCTAssertEqual(merged.steps[0].canvasNodeID, mappedNodeID)
        XCTAssertNotEqual(merged.steps[1].id, first.steps[0].id)
    }

    func testModelUpdateRemapsDependenciesToStableIDs() throws {
        let previous = try XCTUnwrap(AgentPlanEngine.parse(
            #"{"goal":"g","steps":[{"id":"s1","title":"A"},{"id":"s2","title":"B","dependsOn":["s1"]}]}"#,
            goal: "g"
        ))
        let incoming = try XCTUnwrap(AgentPlanEngine.parse(
            #"{"goal":"g","steps":[{"id":"s1","title":"A"},{"id":"s2","title":"B","dependsOn":["s1"]}]}"#,
            goal: "g"
        ))
        let merged = AgentPlanEngine.mergeModelUpdate(incoming, previous: previous)
        XCTAssertEqual(merged.steps[1].dependsOn, [previous.steps[0].id])
        XCTAssertTrue(AgentPlanEngine.validate(merged).isEmpty)
    }

    func testHumanRevisionIncrementsRevisionAndPreservesProgress() throws {
        var plan = AgentPlan(goal: "g", steps: [AgentPlanStep(title: "保留")])
        let id = plan.steps[0].id
        AgentPlanEngine.mark(stepID: id, status: .completed, output: "done", plan: &plan)
        let mappedNodeID = UUID()
        plan.steps[0].canvasNodeID = mappedNodeID
        var edited = plan
        edited.steps[0].title = "人工修改"
        edited.steps.append(AgentPlanStep(title: "新增"))
        try AgentPlanEngine.revise(edited, plan: &plan)
        XCTAssertEqual(plan.revision, 2)
        XCTAssertEqual(plan.steps[0].id, id)
        XCTAssertEqual(plan.steps[0].status, .completed)
        XCTAssertEqual(plan.steps[0].outputSummary, "done")
        XCTAssertEqual(plan.steps[0].canvasNodeID, mappedNodeID)
        XCTAssertEqual(plan.steps[0].title, "人工修改")
    }

    func testBudgetCountsAndBlocksExcessCalls() throws {
        let budget = AgentResourceBudget(maxModelCalls: 1, maxToolCalls: 1, maxEstimatedInputCharacters: 10, maxWallClockSeconds: 10)
        var state = AgentRunBudgetState(budget: budget)
        XCTAssertNoThrow(try state.recordModel(inputCharacters: 5))
        XCTAssertThrowsError(try state.recordModel(inputCharacters: 5)) { error in
            XCTAssertEqual(error as? AgentBudgetExceeded, .modelCalls)
        }
        XCTAssertNoThrow(try state.recordTool())
        XCTAssertThrowsError(try state.recordTool()) { error in
            XCTAssertEqual(error as? AgentBudgetExceeded, .toolCalls)
        }
    }
}
