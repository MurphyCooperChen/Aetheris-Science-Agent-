import XCTest
@testable import ResearchOS

final class MissionFileBrowserTests: XCTestCase {
    func testLoadsNestedDirectoriesAndSearchFlattensFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("report"), withIntermediateDirectories: true)
        try "# Hello".write(to: root.appendingPathComponent("report/report.md"), atomically: true, encoding: .utf8)
        try "a,b".write(to: root.appendingPathComponent("data.csv"), atomically: true, encoding: .utf8)

        let snapshot = MissionFileBrowserLoader.load(root: root)
        XCTAssertNil(snapshot.errorMessage)
        XCTAssertEqual(snapshot.fileCount, 2)
        XCTAssertEqual(snapshot.nodes.first?.isDirectory, true)
        XCTAssertEqual(snapshot.flatten(query: "csv").map(\.name), ["data.csv"])
        let report = try XCTUnwrap(snapshot.flatten().first { $0.name == "report.md" })
        XCTAssertEqual(MissionFileBrowserLoader.url(for: report, root: root)?.lastPathComponent, "report.md")
    }

    func testMissingRootReturnsErrorMessage() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let snapshot = MissionFileBrowserLoader.load(root: root)
        XCTAssertNotNil(snapshot.errorMessage)
        XCTAssertTrue(snapshot.nodes.isEmpty)
    }

    func testSymlinkDirectoryOutsideRootIsNotTraversed() throws {
        let root = try makeRoot()
        let outside = try makeRoot()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try "secret".write(to: outside.appendingPathComponent("outside.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked-outside", isDirectory: true),
            withDestinationURL: outside
        )
        let snapshot = MissionFileBrowserLoader.load(root: root)
        XCTAssertFalse(snapshot.flatten().contains { $0.name == "outside.txt" })
        XCTAssertNil(MissionArtifactLibrary.secureURL(relativePath: "linked-outside/outside.txt", directory: root))
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MissionFileBrowser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
