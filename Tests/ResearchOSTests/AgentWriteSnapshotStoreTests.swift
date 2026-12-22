import XCTest
import CryptoKit
@testable import ResearchOS

@MainActor
final class AgentWriteSnapshotStoreTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-snapshot-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    func testCreateAndRestoreRoundTrip() throws {
        let original = "before\n"
        let updated = "after\n"
        try Data(original.utf8).write(to: temporaryDirectory.appendingPathComponent("note.md"))
        let store = AgentWriteSnapshotStore(supportDirectory: temporaryDirectory)
        let change = makeChange(path: "note.md", before: original, after: updated)

        let snapshot = try store.createSnapshot(for: change, toolCallID: "call-1")
        XCTAssertEqual(snapshot.beforeSHA256, Self.sha256(original))
        XCTAssertEqual(snapshot.afterSHA256, Self.sha256(updated))
        XCTAssertEqual(store.snapshots().count, 1)

        try Data(updated.utf8).write(to: temporaryDirectory.appendingPathComponent("note.md"))
        try store.restore(snapshot)
        XCTAssertEqual(try String(contentsOf: temporaryDirectory.appendingPathComponent("note.md")), original)
    }

    func testRestoreRejectsExternalModification() throws {
        let original = "before\n"
        let updated = "after\n"
        let target = temporaryDirectory.appendingPathComponent("note.md")
        try Data(original.utf8).write(to: target)
        let store = AgentWriteSnapshotStore(supportDirectory: temporaryDirectory)
        let snapshot = try store.createSnapshot(
            for: makeChange(path: "note.md", before: original, after: updated), toolCallID: nil
        )
        try Data("external edit\n".utf8).write(to: target)

        XCTAssertThrowsError(try store.restore(snapshot)) { error in
            XCTAssertEqual(error as? AgentWriteSnapshotError, .hashMismatch)
        }
        XCTAssertEqual(try String(contentsOf: target), "external edit\n")
    }

    func testCreateRejectsMismatchedBeforeAndOversizedOrBinaryFiles() throws {
        let target = temporaryDirectory.appendingPathComponent("note.md")
        try Data("actual\n".utf8).write(to: target)
        let store = AgentWriteSnapshotStore(supportDirectory: temporaryDirectory)
        let mismatch = makeChange(path: "note.md", before: "different\n", after: "after\n")
        XCTAssertThrowsError(try store.createSnapshot(for: mismatch, toolCallID: nil)) {
            XCTAssertEqual($0 as? AgentWriteSnapshotError, .hashMismatch)
        }

        let large = Data(repeating: 0x61, count: AgentWriteSnapshotStore.maximumFileBytes + 1)
        try large.write(to: target)
        let largeChange = makeChange(path: "note.md", before: String(decoding: large, as: UTF8.self), after: "")
        XCTAssertThrowsError(try store.createSnapshot(for: largeChange, toolCallID: nil)) {
            XCTAssertEqual($0 as? AgentWriteSnapshotError, .fileTooLarge)
        }

        try Data([0xFF, 0xFE, 0x80, 0x81]).write(to: target)
        let binary = AgentFileChange(
            relativePath: "note.md", operation: .update, before: "", after: "",
            unifiedDiff: "", beforeSHA256: nil, afterSHA256: nil
        )
        XCTAssertThrowsError(try store.createSnapshot(for: binary, toolCallID: nil)) {
            XCTAssertEqual($0 as? AgentWriteSnapshotError, .notText)
        }
    }

    func testPrunesOldestSnapshotsBeyondCountLimit() throws {
        let target = temporaryDirectory.appendingPathComponent("note.md")
        let store = AgentWriteSnapshotStore(supportDirectory: temporaryDirectory)
        for index in 0...AgentWriteSnapshotStore.maximumSnapshotCount {
            let original = "before-\(index)\n"
            try Data(original.utf8).write(to: target)
            _ = try store.createSnapshot(
                for: makeChange(path: "note.md", before: original, after: "after-\(index)\n"),
                toolCallID: "call-\(index)"
            )
        }
        let records = store.snapshots()
        XCTAssertEqual(records.count, AgentWriteSnapshotStore.maximumSnapshotCount)
        XCTAssertEqual(records.first?.toolCallID, "call-50")
        XCTAssertFalse(records.contains { $0.toolCallID == "call-0" })
    }

    func testSnapshotPathCannotEscapeWorkspace() throws {
        let store = AgentWriteSnapshotStore(supportDirectory: temporaryDirectory)
        let change = makeChange(path: "../outside.md", before: "", after: "x")
        XCTAssertThrowsError(try store.createSnapshot(for: change, toolCallID: nil)) {
            XCTAssertEqual($0 as? AgentWriteSnapshotError, .invalidPath)
        }
    }

    private func makeChange(path: String, before: String, after: String) -> AgentFileChange {
        AgentFileChange(
            relativePath: path,
            operation: .update,
            before: before,
            after: after,
            unifiedDiff: "",
            beforeSHA256: Self.sha256(before),
            afterSHA256: Self.sha256(after)
        )
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
