import XCTest
import CryptoKit
@testable import ResearchOS

@MainActor
final class ResearchAnalysisServiceTests: XCTestCase {
    func testDatasetAnalysisRunsFixedScriptAndPreservesInput() async throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths, writeGate: store.writeGate)
        let service = ResearchAnalysisService(workspaceStore: store, executionStore: executions)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let input = paths.datasets.appendingPathComponent("analysis-fixture.csv")
        let csv = "name,value,group\nA,1,x\nB,2,x\nC,,y\nD,bad,y\nE,4,x\n"
        try csv.write(to: input, atomically: true, encoding: .utf8)
        let before = SHA256.hash(data: Data(csv.utf8)).map { String(format: "%02x", $0) }.joined()
        let dataset = ResearchDataset(
            name: "Fixture", fileName: input.lastPathComponent,
            headers: ["name", "value", "group"], rowCount: 5,
            preview: [], projectID: projectID
        )
        store.datasets.append(dataset)

        let prepared = try await service.prepareDatasetAnalysis(
            datasetID: dataset.id, context: AgentContext(projectID: projectID)
        )
        XCTAssertEqual(prepared.arguments, ["csv"])
        XCTAssertEqual(
            String(decoding: try XCTUnwrap(prepared.inputData), as: UTF8.self),
            csv
        )
        let process = try await service.run(prepared, timeout: 30)
        XCTAssertEqual(process.status, .succeeded, process.combinedLog)
        let result = try service.datasetAnalysisResult(from: process, prepared: prepared)
        XCTAssertEqual(result.rowCount, 5)
        XCTAssertEqual(result.columnCount, 3)
        XCTAssertNotNil(result.markdown)
        XCTAssertNotNil(result.jsonRelativePath)
        let after = try SHA256.hash(data: Data(contentsOf: input)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(before, after)
        let record = try XCTUnwrap(executions.record(id: prepared.record.id))
        XCTAssertEqual(record.status, .succeeded)
        XCTAssertFalse(record.artifacts.isEmpty)
    }

    func testApprovedInputSnapshotCannotBeChangedByLaterFileReplacement() async throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths, writeGate: store.writeGate)
        let service = ResearchAnalysisService(workspaceStore: store, executionStore: executions)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let input = paths.datasets.appendingPathComponent("snapshot.csv")
        let original = "x\n1\n2\n3\n"
        try original.write(to: input, atomically: true, encoding: .utf8)
        let dataset = ResearchDataset(
            name: "Snapshot", fileName: input.lastPathComponent,
            headers: ["x"], rowCount: 3, preview: [], projectID: projectID
        )
        store.datasets.append(dataset)
        let prepared = try await service.prepareDatasetAnalysis(
            datasetID: dataset.id, context: AgentContext(projectID: projectID)
        )
        try "x\n999\n".write(to: input, atomically: true, encoding: .utf8)

        let process = try await service.run(prepared, timeout: 30)
        XCTAssertEqual(process.status, .succeeded, process.combinedLog)
        let result = try service.datasetAnalysisResult(from: process, prepared: prepared)
        XCTAssertEqual(result.rowCount, 3)
        XCTAssertTrue(result.markdown?.contains("mean=2") == true)
        let saved = try String(contentsOf: try XCTUnwrap(executions.artifactURL(relativePath: result.jsonRelativePath ?? "")))
        XCTAssertFalse(saved.contains("999"))
    }

    func testReplacedExecutionDirectorySymlinkCannotWriteOutsideWorkspace() async throws {
        let root = try makeWorkspace()
        let outside = try makeWorkspace()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths, writeGate: store.writeGate)
        let service = ResearchAnalysisService(workspaceStore: store, executionStore: executions)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let input = paths.datasets.appendingPathComponent("symlink-output.csv")
        try "x\n1\n2\n".write(to: input, atomically: true, encoding: .utf8)
        let dataset = ResearchDataset(
            name: "Output Link", fileName: input.lastPathComponent,
            headers: ["x"], rowCount: 2, preview: [], projectID: projectID
        )
        store.datasets.append(dataset)
        let prepared = try await service.prepareDatasetAnalysis(
            datasetID: dataset.id, context: AgentContext(projectID: projectID)
        )
        let executionRoot = paths.artifacts.appendingPathComponent("Executions", isDirectory: true)
        try FileManager.default.createDirectory(at: executionRoot, withIntermediateDirectories: false)
        let outsideDirectory = outside.appendingPathComponent("outside-target", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: executionRoot.appendingPathComponent(prepared.record.id.uuidString),
            withDestinationURL: outsideDirectory
        )

        do {
            _ = try await service.run(prepared, timeout: 30)
            XCTFail("Expected anchored output directory rejection")
        } catch {}
        let contents = try FileManager.default.contentsOfDirectory(atPath: outsideDirectory.path)
        XCTAssertTrue(contents.isEmpty, "Unexpected external artifacts: \(contents)")
        XCTAssertEqual(executions.record(id: prepared.record.id)?.status, .failed)
    }

    func testUnauthorizedDatasetIsRejectedBeforeProcessPreparation() async throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths)
        let service = ResearchAnalysisService(workspaceStore: store, executionStore: executions)
        let otherProject = UUID()
        let dataset = ResearchDataset(
            name: "Other", fileName: "other.csv", headers: [], rowCount: 0,
            preview: [], projectID: otherProject
        )
        store.datasets.append(dataset)
        do {
            _ = try await service.prepareDatasetAnalysis(
                datasetID: dataset.id, context: AgentContext(projectID: UUID())
            )
            XCTFail("Expected authorization failure")
        } catch let error as ResearchToolError {
            guard case .notAuthorized = error else { return XCTFail("Wrong error: \(error)") }
        }
        XCTAssertTrue(executions.records.isEmpty)
    }

    func testMissingRDKitIsRejectedBeforeProcessStart() async throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths)
        let runtime = MissingRDKitExecutionRuntime()
        let service = ResearchAnalysisService(
            workspaceStore: store, executionStore: executions, runner: runtime
        )
        do {
            _ = try await service.prepareChemistry(smiles: "CCO")
            XCTFail("Expected missing RDKit error")
        } catch let error as ResearchExecutionError {
            guard case .pythonUnavailable = error else { return XCTFail("Wrong error: \(error)") }
        }
        XCTAssertEqual(runtime.runCount, 0)
        XCTAssertTrue(executions.records.isEmpty)
    }

    func testChemistryDescriptorsUseRealRDKitWhenAvailable() async throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths)
        let service = ResearchAnalysisService(workspaceStore: store, executionStore: executions)
        let runtime = await ResearchExecutionService().detectRuntime()
        try XCTSkipUnless(runtime.rdkitAvailable, "当前环境没有 RDKit")

        let prepared = try await service.prepareChemistry(smiles: "CCO")
        let process = try await service.run(prepared, timeout: 30)
        XCTAssertEqual(process.status, .succeeded, process.combinedLog)
        let result = try service.molecularResult(from: process)
        XCTAssertEqual(result.formula, "C2H6O")
        XCTAssertEqual(result.canonicalSMILES, "CCO")
        XCTAssertEqual(result.hydrogenBondDonors, 1)
        XCTAssertFalse(result.rdkitVersion.isEmpty)
    }

    func testInvalidSMILESFailsWithoutSuccessfulResult() async throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkspaceStore(storageDirectory: root)
        let paths = try WorkspacePaths(root: root)
        let executions = ResearchExecutionStore(root: root, paths: paths)
        let service = ResearchAnalysisService(workspaceStore: store, executionStore: executions)
        let runtime = await ResearchExecutionService().detectRuntime()
        try XCTSkipUnless(runtime.rdkitAvailable, "当前环境没有 RDKit")
        let prepared = try await service.prepareChemistry(smiles: "not-a-smiles")
        let process = try await service.run(prepared, timeout: 30)
        XCTAssertNotEqual(process.status, .succeeded)
        XCTAssertThrowsError(try service.molecularResult(from: process))
        XCTAssertEqual(executions.record(id: prepared.record.id)?.status, .failed)
    }

    private func makeWorkspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrewAnalysisTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

@MainActor
private final class MissingRDKitExecutionRuntime: ResearchExecutionOperations {
    private(set) var runCount = 0

    func detectRuntime() async -> PythonRuntime {
        PythonRuntime(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            pythonVersion: "3.9.6", rdkitVersion: nil,
            pythonAvailable: true, detectionMessage: "未检测到 RDKit"
        )
    }

    func scriptSHA256(for operation: ResearchScriptOperation) throws -> String {
        String(repeating: "a", count: 64)
    }

    func runFixed(
        operation: ResearchScriptOperation,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval,
        outputLimit: Int,
        standardInput: Data?
    ) async throws -> ResearchProcessResult {
        runCount += 1
        throw ResearchExecutionError.pythonUnavailable("不应启动")
    }
}
