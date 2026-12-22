import XCTest
@testable import ResearchOS

final class WorkspaceFileBrowserTests: XCTestCase {
    private func item(_ id: String, title: String, category: WorkspaceFileCategory, project: String? = nil) -> WorkspaceFileItem {
        WorkspaceFileItem(
            id: id,
            title: title,
            subtitle: id,
            url: nil,
            allowedRoot: nil,
            exists: false,
            category: category,
            projectName: project
        )
    }

    func testFilterMatchesTitlePathAndProjectAndCategory() {
        let items = [
            item("1", title: "稳定性报告.pdf", category: .literature, project: "钙钛矿"),
            item("2", title: "raw.csv", category: .dataset, project: "电池"),
            item("3", title: "figure.png", category: .artifact, project: "钙钛矿")
        ]
        XCTAssertEqual(WorkspaceFileBrowserModel.filter(items, query: "钙钛矿", category: .all).map(\.id), ["1", "3"])
        XCTAssertEqual(WorkspaceFileBrowserModel.filter(items, query: "", category: .dataset).map(\.id), ["2"])
        XCTAssertEqual(WorkspaceFileBrowserModel.filter(items, query: "missing", category: .all), [])
        XCTAssertEqual(WorkspaceFileBrowserModel.filter(items, query: "  raw  ", category: .all).map(\.id), ["2"])
    }

    func testNeighborSelectionClampsAtEndsAndUsesVisibleList() {
        let ids = (0..<4).map { "id-\($0)" }
        let items = ids.map { id in item(id, title: id, category: .artifact) }
        XCTAssertEqual(WorkspaceFileBrowserModel.neighborID(in: items, currentID: nil, forward: true), "id-0")
        XCTAssertEqual(WorkspaceFileBrowserModel.neighborID(in: items, currentID: "id-1", forward: true), "id-2")
        XCTAssertEqual(WorkspaceFileBrowserModel.neighborID(in: items, currentID: "id-0", forward: false), "id-0")
        XCTAssertEqual(WorkspaceFileBrowserModel.neighborID(in: items, currentID: "id-3", forward: true), "id-3")
        XCTAssertNil(WorkspaceFileBrowserModel.neighborID(in: [], currentID: nil, forward: true))
    }

    func testPreviewRootIsNarrowResourceDirectory() {
        let root = URL(fileURLWithPath: "/tmp/workspace", isDirectory: true)
        let paper = root.appendingPathComponent("Papers/a.pdf")
        let hidden = root.appendingPathComponent(".labcrew/state.json")
        XCTAssertEqual(GlobalSearchModel.previewRoot(for: paper, workspaceRoot: root).lastPathComponent, "Papers")
        XCTAssertEqual(GlobalSearchModel.previewRoot(for: hidden, workspaceRoot: root).lastPathComponent, ".labcrew")
        let outside = URL(fileURLWithPath: "/tmp/outside.pdf")
        XCTAssertEqual(GlobalSearchModel.previewRoot(for: outside, workspaceRoot: root), outside.deletingLastPathComponent())
        XCTAssertTrue(GlobalSearchModel.isSensitiveFileName(".env"))
        XCTAssertTrue(GlobalSearchModel.isSensitiveFileName("credentials.json"))
        XCTAssertFalse(GlobalSearchModel.isSensitiveFileName("report.pdf"))
    }
}
