import XCTest
@testable import ResearchOS

@MainActor
final class WorkflowStepPlannerTests: XCTestCase {
    func testLocalPlanForLiteratureReview() {
        let steps = WorkflowStepPlanner.localPlan(for: "检索近三年钙钛矿稳定性文献并写综述报告")
        let kinds = steps.map(\.kind)
        XCTAssertEqual(kinds.first, "project_input")
        XCTAssertTrue(kinds.contains("literature_search"))
        XCTAssertTrue(kinds.contains("read_papers"))
        XCTAssertTrue(kinds.contains("agent_analysis"))
        XCTAssertEqual(kinds.last, "report_output")
        XCTAssertEqual(Set(kinds).count, kinds.count, "同一类型不应重复")
        XCTAssertTrue(steps.allSatisfy { !$0.title.isEmpty && !$0.note.isEmpty })
    }

    func testLocalPlanForDataAnalysis() {
        let steps = WorkflowStepPlanner.localPlan(for: "分析 CSV 实验数据，做统计图表并生成报告")
        let kinds = steps.map(\.kind)
        XCTAssertTrue(kinds.contains("read_dataset"))
        XCTAssertTrue(kinds.contains("dataset_analysis"))
        XCTAssertFalse(kinds.contains("chemistry_descriptors"))
        XCTAssertEqual(kinds.last, "report_output")
    }

    func testEmptyRequestYieldsNoSteps() {
        XCTAssertTrue(WorkflowStepPlanner.localPlan(for: "   ").isEmpty)
    }

    func testModelJSONParsingRejectsUnknownKindsAndFences() throws {
        let text = """
        ```json
        [
          {"kind":"project_input","title":"准备资料","note":"带入项目数据"},
          {"kind":"not_a_real_node","title":"跳过","note":"x"},
          {"kind":"agent_analysis","title":"分析","note":"综合证据"}
        ]
        ```
        """
        let steps = try XCTUnwrap(WorkflowStepPlanner.parseModelSteps(text))
        XCTAssertEqual(steps.map(\.kind), ["project_input", "agent_analysis"])
        XCTAssertEqual(steps.first?.title, "准备资料")
    }

    func testMalformedModelJSONReturnsNil() {
        XCTAssertNil(WorkflowStepPlanner.parseModelSteps("not json at all"))
        XCTAssertEqual(WorkflowStepPlanner.parseModelSteps("[]"), [])
    }

    func testStepNoteSurvivesCodableRoundTripAndLegacyDefaultsNil() throws {
        let node = WorkflowNode(
            kind: "agent_analysis", title: "综合分析", x: 0, y: 0,
            stepNote: "比较三篇论文的方法与局限"
        )
        let data = try JSONEncoder().encode(node)
        let decoded = try JSONDecoder().decode(WorkflowNode.self, from: data)
        XCTAssertEqual(decoded.stepNote, "比较三篇论文的方法与局限")

        // 旧 JSON 没有 stepNote 键，必须容错为 nil，不能整图打不开。
        let legacy = """
        {"id":"\(UUID().uuidString)","kind":"agent_analysis","title":"旧节点","x":1,"y":2,
         "width":214,"isCollapsed":false,"parameters":{},"inputs":[],"outputs":[]}
        """
        let legacyNode = try JSONDecoder().decode(WorkflowNode.self, from: Data(legacy.utf8))
        XCTAssertNil(legacyNode.stepNote)
        XCTAssertEqual(legacyNode.title, "旧节点")
    }

    func testDefaultNotesCoverAllCoreKinds() {
        for kind in ["project_input", "read_papers", "read_dataset", "agent_analysis",
                     "report_output", "condition", "checkpoint"] {
            XCTAssertFalse(WorkflowStepPlanner.defaultNote(for: kind).isEmpty)
        }
    }
}
