import XCTest
@testable import ResearchOS

@MainActor
final class LiteratureImportTests: XCTestCase {
    private var root: URL!
    private var store: WorkspaceStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lit-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = WorkspaceStore(storageDirectory: root)
    }

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testImportLiteratureDeduplicatesByDOIAndTitle() throws {
        let items = [
            LiteratureReference(
                title: "Perovskite solar cells",
                authors: "Zhang et al.",
                year: "2020",
                doi: "10.1000/abc",
                venue: "Nature"
            ),
            // Exact duplicate (same DOI) inside one batch.
            LiteratureReference(
                title: "Perovskite solar cells",
                authors: "Zhang et al.",
                year: "2020",
                doi: "10.1000/ABC",
                venue: "Nature"
            ),
            LiteratureReference(
                title: "Mixed halide films!",
                authors: "Li",
                year: "2021",
                doi: "",
                venue: "Joule"
            ),
        ]

        let first = try store.importLiterature(items, projectID: nil)
        XCTAssertEqual(first.added, 2)
        XCTAssertEqual(first.skipped, 1)

        // Punctuation-insensitive title + year match dedupes across batches.
        let second = try store.importLiterature([
            LiteratureReference(title: "Mixed halide films", authors: "Li", year: "2021", venue: "Joule"),
        ], projectID: nil)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.skipped, 1)

        let reloaded = WorkspaceStore(storageDirectory: root)
        XCTAssertEqual(reloaded.papers.count, 2)
        XCTAssertEqual(reloaded.papers.first?.tags, ["Crossref"])
        XCTAssertTrue(reloaded.papers.contains { $0.doi.lowercased() == "10.1000/abc" })
    }

    func testTextInputNodeIsRegistered() {
        XCTAssertNotNil(WorkflowNodeRegistry.shared.definition(for: "text_input"))
        XCTAssertNotNil(ResearchNodes.makeExecutor(kind: "text_input"))
    }
}
