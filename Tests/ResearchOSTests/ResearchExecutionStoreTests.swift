import XCTest
@testable import ResearchOS

@MainActor
final class ResearchExecutionStoreTests: XCTestCase {
    func testExecutionRecordArtifactsAndReloadUseRelativePaths() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try WorkspacePaths(root: root)
        let gate = WorkspaceWriteGate()
        let store = ResearchExecutionStore(root: root, paths: paths, writeGate: gate)
        let record = try store.create(
            operation: .csvAnalysis,
            inputSummary: "data.csv",
            inputReference: "Datasets/data.csv",
            scriptSHA256: String(repeating: "a", count: 64),
            runtimeVersion: "Python 3.9.6"
        )
        XCTAssertEqual(record.status, .awaitingApproval)
        let directory = try store.directory(for: record.id)
        let resultURL = directory.appendingPathComponent("dataset-analysis.json")
        try Data("{\"ok\":true}".utf8).write(to: resultURL)
        let relative = try store.relativePath(for: resultURL)
        XCTAssertTrue(relative.hasPrefix("Artifacts/Executions/"))
        XCTAssertFalse(relative.hasPrefix("/"))

        let process = ResearchProcessResult(
            status: .succeeded, exitCode: 0, standardOutput: "ok", standardError: "",
            outputTruncated: false, duration: 0.2
        )
        try store.markRunning(id: record.id)
        try store.finish(id: record.id, result: process, artifacts: [relative])
        try store.finish(id: record.id, result: process, artifacts: [relative])

        let reloaded = ResearchExecutionStore(root: root, paths: paths, writeGate: gate)
        let saved = try XCTUnwrap(reloaded.record(id: record.id))
        XCTAssertEqual(saved.status, .succeeded)
        XCTAssertEqual(saved.artifacts, [relative])
        XCTAssertEqual(saved.scriptSHA256?.count, 64)
        XCTAssertEqual(try reloaded.artifactURL(relativePath: relative).lastPathComponent, "dataset-analysis.json")
        XCTAssertThrowsError(try reloaded.artifactURL(relativePath: "../workspace.json"))
        XCTAssertThrowsError(try reloaded.artifactURL(relativePath: "/etc/passwd"))
    }

    func testDeniedExecutionDoesNotCreateDirectoryOrArtifact() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try WorkspacePaths(root: root)
        let store = ResearchExecutionStore(root: root, paths: paths)
        let record = try store.create(operation: .chemistryDescriptors, inputSummary: "CCO")
        try store.deny(id: record.id, reason: "用户拒绝")
        XCTAssertEqual(store.record(id: record.id)?.status, .denied)
        XCTAssertTrue(store.record(id: record.id)?.artifacts.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.artifacts.appendingPathComponent("Executions").path
        ))
    }

    func testCancelledExecutionRejectsLateRunningSuccessAndArtifacts() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try WorkspacePaths(root: root)
        let store = ResearchExecutionStore(root: root, paths: paths)
        let record = try store.create(operation: .csvAnalysis, inputSummary: "data")
        let output = try store.outputDirectory(for: record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        try store.cancel(id: record.id)
        XCTAssertFalse(try store.markRunning(id: record.id))

        let success = ResearchProcessResult(
            status: .succeeded, exitCode: 0, standardOutput: "late", standardError: "",
            outputTruncated: false, duration: 1
        )
        try store.finish(id: record.id, result: success, artifacts: ["Artifacts/Executions/late.json"])
        try store.deny(id: record.id, reason: "late rejection")
        XCTAssertEqual(store.record(id: record.id)?.status, .cancelled)
        XCTAssertTrue(store.record(id: record.id)?.artifacts.isEmpty == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testWorkspaceRootReplacementBlocksLateWrites() throws {
        let root = try makeWorkspace()
        let displaced = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-old")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: displaced)
        }
        let paths = try WorkspacePaths(root: root)
        let gate = WorkspaceWriteGate()
        let store = ResearchExecutionStore(root: root, paths: paths, writeGate: gate)
        let record = try store.create(operation: .csvAnalysis, inputSummary: "data")

        try FileManager.default.moveItem(at: root, to: displaced)
        let replacement = try makeWorkspace(at: root)
        XCTAssertEqual(replacement.standardizedFileURL, root.standardizedFileURL)
        XCTAssertThrowsError(try store.markRunning(id: record.id))
        XCTAssertThrowsError(try store.directory(for: record.id))

        gate.suspend()
        XCTAssertThrowsError(try store.deny(id: record.id, reason: "late"))
    }

    private func makeWorkspace(at url: URL? = nil) throws -> URL {
        let root = url ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrewExecutionStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
