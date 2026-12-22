import XCTest
@testable import ResearchOS

final class AgentToolCatalogTests: XCTestCase {
    func testOnlyPureReadQueriesAreParallel() {
        for name in ["read_file", "list_dir", "glob", "grep", "read_paper", "canvas_describe"] {
            let metadata = AgentToolCatalog.metadata(for: name)
            XCTAssertTrue(metadata.isReadOnly, name)
            XCTAssertTrue(metadata.canRunInParallel, name)
        }
        for name in ["write_file", "apply_patch", "delete_file", "exec_command", "search_literature", "browser_snapshot", "spawn_subagent", "unknown_future_tool"] {
            XCTAssertFalse(AgentToolCatalog.canRunInParallel(name), name)
        }
    }

    func testObservationClipKeepsMarkerAndOriginalSize() {
        let text = String(repeating: "A", count: 5_000) + "NEEDLE" + String(repeating: "B", count: 5_000)
        let result = AgentObservationBudget.clip(text, limit: 2_000, toolName: "grep")
        XCTAssertTrue(result.wasTruncated)
        XCTAssertEqual(result.originalCharacters, text.count)
        XCTAssertLessThanOrEqual(result.text.count, 2_000)
        XCTAssertTrue(result.text.contains("grep"))
        XCTAssertTrue(result.text.contains("已截断"))
        XCTAssertTrue(result.text.hasPrefix(String(repeating: "A", count: 100)))
        XCTAssertTrue(result.text.hasSuffix(String(repeating: "B", count: 100)))

        let untouched = AgentObservationBudget.clip("short", limit: 2_000, toolName: "read_file")
        XCTAssertFalse(untouched.wasTruncated)
        XCTAssertEqual(untouched.text, "short")
    }

    func testEmptyAndOutOfRangeStatesAreDistinct() {
        let empty = AgentObservationBudget.emptyState("没有匹配")
        let outOfRange = AgentObservationBudget.outOfRange(kind: "起始行", requested: 99, total: 3, unit: "行")
        XCTAssertTrue(empty.contains("空结果"))
        XCTAssertTrue(outOfRange.contains("超出范围"))
        XCTAssertFalse(outOfRange.contains("没有匹配"))
    }

    func testRunEventNewTrajectoryFieldsDecodeFromLegacyJSON() throws {
        let legacy = """
        {"id":"\(UUID().uuidString)","sequence":1,"date":0,"kind":"tool_completed","title":"读取","detail":"ok","status":"success","truncated":false}
        """
        let event = try JSONDecoder().decode(AgentRunEvent.self, from: Data(legacy.utf8))
        XCTAssertNil(event.toolName)
        XCTAssertNil(event.planIndex)
        XCTAssertNil(event.errorKind)
        XCTAssertNil(event.inputTokens)
        XCTAssertNil(event.concurrencyGroup)

        var mutable = event
        mutable.toolName = "read_file"
        mutable.planIndex = 2
        mutable.errorKind = "invalid_arguments"
        mutable.inputTokens = 100
        mutable.outputTokens = 20
        mutable.concurrencyGroup = "read-batch-1"
        let encoded = try JSONEncoder().encode(mutable)
        let decoded = try JSONDecoder().decode(AgentRunEvent.self, from: encoded)
        XCTAssertEqual(decoded, mutable)
    }
}
