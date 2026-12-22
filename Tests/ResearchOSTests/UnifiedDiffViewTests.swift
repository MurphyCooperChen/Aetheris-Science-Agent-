import XCTest
@testable import ResearchOS

final class UnifiedDiffViewTests: XCTestCase {
    func testParseStandardUnifiedDiffKeepsHunkAndLineNumbering() {
        let diff = """
        --- a/report.md
        +++ b/report.md
        @@ -1,4 +1,5 @@
         context one
        -removed line
        +added line
         context two
        @@ -20,3 +21,3 @@
         tail
        """
        let hunks = UnifiedDiffParser.parse(diff)
        XCTAssertEqual(hunks.count, 2)
        XCTAssertEqual(hunks[0].header, "@@ -1,4 +1,5 @@")
        XCTAssertEqual(hunks[0].lines.count, 4)

        let kinds = hunks[0].lines.map(\.kind)
        XCTAssertEqual(kinds, [.context, .removed, .added, .context])
        // 行号：旧行号走原文，新行号走新文。
        XCTAssertEqual(hunks[0].lines[0].oldNumber, 1)
        XCTAssertEqual(hunks[0].lines[0].newNumber, 1)
        XCTAssertEqual(hunks[0].lines[1].oldNumber, 2)
        XCTAssertNil(hunks[0].lines[1].newNumber)
        XCTAssertEqual(hunks[0].lines[2].newNumber, 2)
        XCTAssertNil(hunks[0].lines[2].oldNumber)
        // 第二个 hunk 起点来自头信息。
        XCTAssertEqual(hunks[1].lines[0].oldNumber, 20)
        XCTAssertEqual(hunks[1].lines[0].newNumber, 21)
    }

    func testParseBareAtAtHeaderFromUnifiedPatchApplier() {
        // UnifiedPatchApplier.diff 产出的裸 @@ 头没有行号范围，不能让解析器崩或丢行。
        let before = "alpha\nbeta"
        let after = "alpha\nbeta\ngamma"
        let diff = UnifiedPatchApplier.diff(path: "x.txt", before: before, after: after)
        let hunks = UnifiedDiffParser.parse(diff)
        XCTAssertEqual(hunks.count, 1)
        XCTAssertEqual(hunks[0].header, "@@")
        XCTAssertTrue(hunks[0].lines.contains { $0.kind == .added && $0.text == "gamma" })
        XCTAssertTrue(hunks[0].lines.contains { $0.kind == .context && $0.text == "alpha" })
        // 裸头没有行号，行号列必须为空而不是错误数字。
        XCTAssertTrue(hunks[0].lines.allSatisfy { $0.oldNumber == nil && $0.newNumber == nil })
    }

    func testFileHeadersAreSkippedNotRenderedAsContent() {
        let diff = """
        --- a/old.txt
        +++ b/new.txt
        @@ -1 +1 @@
        -a
        +b
        """
        let hunks = UnifiedDiffParser.parse(diff)
        XCTAssertEqual(hunks.count, 1)
        XCTAssertFalse(hunks[0].lines.contains { $0.text.hasPrefix("a/") && $0.kind == .context })
        XCTAssertEqual(hunks[0].lines.map(\.kind), [.removed, .added])
    }

    func testLineDiffMatchesCollectionDifferenceSemantics() {
        let previous = "one\ntwo\nthree"
        let current = "one\nTWO\nthree\nfour"
        let hunks = UnifiedDiffParser.lineDiff(previous: previous, current: current)
        XCTAssertEqual(hunks.count, 1)
        let lines = hunks[0].lines
        let added = lines.filter { $0.kind == .added }.map(\.text)
        let removed = lines.filter { $0.kind == .removed }.map(\.text)
        XCTAssertEqual(added, ["TWO", "four"])
        XCTAssertEqual(removed, ["two"])
        // 上下文行同时带新旧行号。
        let context = lines.first { $0.kind == .context }
        XCTAssertEqual(context?.oldNumber, 1)
        XCTAssertEqual(context?.newNumber, 1)
    }

    func testLineDiffOfIdenticalTextsIsEmpty() {
        XCTAssertTrue(UnifiedDiffParser.lineDiff(previous: "same\ntext", current: "same\ntext").isEmpty)
    }

    func testLineDiffCountsAgreeWithVersionComparisonSummary() {
        // 渲染序列的 ± 行数必须与 MissionArtifactVersioning.compare 的摘要一致，
        // 否则"差异摘要 +N/-N"与行级视图会给出矛盾数字。
        let previous = (0..<40).map { "line \($0)" }.joined(separator: "\n")
        var currentLines = (0..<40).map { "line \($0)" }
        currentLines.remove(at: 5)
        currentLines[10] = "line 10 edited"
        currentLines.append("appended")
        let current = currentLines.joined(separator: "\n")

        let hunks = UnifiedDiffParser.lineDiff(previous: previous, current: current)
        let added = hunks.flatMap(\.lines).filter { $0.kind == .added }.count
        let removed = hunks.flatMap(\.lines).filter { $0.kind == .removed }.count

        // 与 CollectionDifference 直接计算的计数对齐。
        let difference = current.components(separatedBy: "\n")
            .difference(from: previous.components(separatedBy: "\n"))
        let removedCount = difference.removals.filter {
            if case .remove = $0 { return true }
            return false
        }.count
        let insertedCount = difference.insertions.filter {
            if case .insert = $0 { return true }
            return false
        }.count
        XCTAssertEqual(added, insertedCount)
        XCTAssertEqual(removed, removedCount)
        XCTAssertEqual(added, 2)
        XCTAssertEqual(removed, 2)
    }

    func testEmptyDiffRendersNoHunks() {
        XCTAssertTrue(UnifiedDiffParser.parse("").isEmpty)
        XCTAssertTrue(UnifiedDiffParser.parse("（无文本差异）").isEmpty)
    }
}
