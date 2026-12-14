import XCTest
@testable import ResearchOS

final class LegacyConnectionDataCleanerTests: XCTestCase {
    private var support: URL!

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-cleaner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: support)
    }

    func testPreviewOnlyListsAllowedControlPlaneDirectories() throws {
        let control = support.appendingPathComponent("Aetheris/control-plane", isDirectory: true)
        try FileManager.default.createDirectory(at: control, withIntermediateDirectories: true)
        try Data("secret-like test data".utf8).write(to: control.appendingPathComponent("server.log"))
        try Data("keep".utf8).write(to: support.appendingPathComponent("Aetheris/keep.txt"))
        try FileManager.default.createDirectory(
            at: support.appendingPathComponent("Other/control-plane", isDirectory: true),
            withIntermediateDirectories: true
        )

        let items = LegacyConnectionDataCleaner.preview(applicationSupportDirectory: support)
        XCTAssertEqual(items.map(\.directoryName), ["Aetheris"])
        XCTAssertEqual(items.first?.fileCount, 1)
        XCTAssertGreaterThan(items.first?.byteCount ?? 0, 0)
    }

    func testRemoveDeletesOnlyPreviewedLegacyDirectoryAndKeepsSiblingData() throws {
        let dataDirectory = support.appendingPathComponent("LabCrew", isDirectory: true)
        let control = dataDirectory.appendingPathComponent("control-plane", isDirectory: true)
        try FileManager.default.createDirectory(at: control, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: control.appendingPathComponent("state.json"))
        try Data("keep".utf8).write(to: dataDirectory.appendingPathComponent("workspace.json"))

        let item = try XCTUnwrap(LegacyConnectionDataCleaner.preview(applicationSupportDirectory: support).first)
        try LegacyConnectionDataCleaner.remove(item, applicationSupportDirectory: support)
        XCTAssertFalse(FileManager.default.fileExists(atPath: control.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataDirectory.appendingPathComponent("workspace.json").path))
        XCTAssertTrue(LegacyConnectionDataCleaner.preview(applicationSupportDirectory: support).isEmpty)
    }

    func testSymlinkToOutsideIsRejectedNotFollowed() throws {
        let dataDirectory = support.appendingPathComponent("Aetheris", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let outside = support.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let sentinel = outside.appendingPathComponent("sentinel.txt")
        try Data("keep".utf8).write(to: sentinel)
        try FileManager.default.createSymbolicLink(
            at: dataDirectory.appendingPathComponent("control-plane"),
            withDestinationURL: outside
        )

        let items = LegacyConnectionDataCleaner.preview(applicationSupportDirectory: support)
        XCTAssertTrue(items.isEmpty)
        let forged = LegacyConnectionDataItem(
            id: "Aetheris", directoryName: "Aetheris",
            url: dataDirectory.appendingPathComponent("control-plane"), fileCount: 0, byteCount: 0
        )
        XCTAssertThrowsError(try LegacyConnectionDataCleaner.remove(forged, applicationSupportDirectory: support))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sentinel.path))
    }

    func testForgedItemOutsideSupportIsRejected() throws {
        let url = support.deletingLastPathComponent().appendingPathComponent("control-plane")
        let item = LegacyConnectionDataItem(
            id: "Aetheris", directoryName: "Aetheris", url: url, fileCount: 0, byteCount: 0
        )
        XCTAssertThrowsError(try LegacyConnectionDataCleaner.remove(item, applicationSupportDirectory: support))
    }
}
