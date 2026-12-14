import XCTest
import PDFKit
import AppKit
@testable import ResearchOS

@MainActor
final class WorkspaceManagerTests: XCTestCase {
    func testWorkspaceCreatesDirectoriesAndRejectsEscapingPaths() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let paths = try WorkspacePaths(root: root)
        for directory in [paths.papers, paths.datasets, paths.runs, paths.artifacts, paths.exports, paths.metadata] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        }
        XCTAssertThrowsError(try paths.resolveResource("../workspace.json", in: paths.papers))
        XCTAssertThrowsError(try paths.resolveResource("/etc/passwd", in: paths.papers))
        XCTAssertThrowsError(try paths.resolveResource("Datasets/other.csv", in: paths.papers))
        XCTAssertThrowsError(try paths.resolveResource("Papers/../workspace.json", in: paths.papers))

        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString).txt")
        try Data("secret".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let link = paths.papers.appendingPathComponent("link.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try paths.resolveResource("link.pdf", in: paths.papers))
    }

    func testResourceRootSymlinkCannotRedirectReadsImportsOrDeletes() throws {
        let sandbox = temporaryDirectory()
        let root = sandbox.appendingPathComponent("Workspace", isDirectory: true)
        let outside = sandbox.appendingPathComponent("OutsidePapers", isDirectory: true)
        let source = sandbox.appendingPathComponent("source.pdf")
        defer { remove(sandbox) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("external".utf8).write(to: outside.appendingPathComponent("external.pdf"))
        try Data("new".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Papers"), withDestinationURL: outside)

        XCTAssertThrowsError(try WorkspacePaths(root: root))
        let paths = try WorkspacePaths(root: root, createDirectories: false)
        XCTAssertThrowsError(try paths.resolveResource("external.pdf", in: paths.papers))

        let store = WorkspaceStore(storageDirectory: root)
        let linkedPaper = Paper(title: "外链", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: "external.pdf")
        store.papers = [linkedPaper]
        XCTAssertThrowsError(try store.importPaper(from: source, projectID: nil))
        XCTAssertThrowsError(try store.deletePaper(id: linkedPaper.id))
        XCTAssertEqual(store.papers.count, 1)
        XCTAssertThrowsError(try store.saveOrThrow())
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("external.pdf").path))
        let externalFilesBefore = try FileManager.default.contentsOfDirectory(atPath: outside.path)
        XCTAssertEqual(externalFilesBefore, ["external.pdf"])
    }

    func testRuntimeRootReplacementCannotRedirectImportOrCrossTypeDelete() throws {
        let sandbox = temporaryDirectory()
        let root = sandbox.appendingPathComponent("Workspace", isDirectory: true)
        let outside = sandbox.appendingPathComponent("Outside", isDirectory: true)
        let source = sandbox.appendingPathComponent("runtime.pdf")
        defer { remove(sandbox) }
        let store = WorkspaceStore(storageDirectory: root)
        let destination = try XCTUnwrap(store.projects.first?.id)
        _ = destination
        try Data("new".utf8).write(to: source)
        let papers = root.appendingPathComponent("Papers", isDirectory: true)
        try FileManager.default.removeItem(at: papers)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: papers, withDestinationURL: outside)

        XCTAssertThrowsError(try store.importPaper(from: source, projectID: nil))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)

        let datasets = root.appendingPathComponent("Datasets", isDirectory: true)
        let other = sandbox.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("shared".utf8).write(to: other.appendingPathComponent("shared.pdf"))
        try FileManager.default.removeItem(at: datasets)
        try FileManager.default.createSymbolicLink(at: datasets, withDestinationURL: other)
        let paper = Paper(title: "跨类型", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: "Datasets/shared.pdf")
        store.papers = [paper]
        XCTAssertThrowsError(try store.deletePaper(id: paper.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.appendingPathComponent("shared.pdf").path))
    }

    func testReplacingWholeWorkspaceRootInvalidatesSessionIdentity() throws {
        let sandbox = temporaryDirectory()
        let root = sandbox.appendingPathComponent("Workspace", isDirectory: true)
        let replacement = sandbox.appendingPathComponent("Replacement", isDirectory: true)
        let source = sandbox.appendingPathComponent("root.pdf")
        defer { remove(sandbox) }
        let store = WorkspaceStore(storageDirectory: root)
        try Data("new".utf8).write(to: source)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: replacement)

        XCTAssertThrowsError(try store.importPaper(from: source, projectID: nil)) { error in
            XCTAssertEqual(error as? WorkspaceStoreError, .inactive)
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: replacement.path).isEmpty)

        let agent = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        XCTAssertThrowsError(try agent.saveProfiles())
        XCTAssertThrowsError(try workflows.saveOrThrow())
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: replacement.path).isEmpty)
    }

    func testImportsUseRelativePathsAndSurviveSourceRemoval() throws {
        let root = temporaryDirectory()
        let sourceDirectory = temporaryDirectory()
        defer { remove(root); remove(sourceDirectory) }
        let store = WorkspaceStore(storageDirectory: root)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let source = sourceDirectory.appendingPathComponent("paper.pdf")
        try makePDF(text: "Workspace relative path test").write(to: source)
        let paper = try store.importPaper(from: source, projectID: projectID)
        XCTAssertTrue(paper.fileName?.hasPrefix("Papers/") == true)
        let copied = try XCTUnwrap(store.paperFileURL(paper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))
        try FileManager.default.removeItem(at: source)

        let reloaded = WorkspaceStore(storageDirectory: root)
        let persisted = try XCTUnwrap(reloaded.papers.first)
        XCTAssertEqual(persisted.fileName, paper.fileName)
        XCTAssertNotNil(reloaded.paperFileURL(persisted))
        XCTAssertEqual(PDFDocument(url: try XCTUnwrap(reloaded.paperFileURL(persisted)))?.string?.contains("Workspace relative"), true)
    }

    func testLegacyMigrationCopiesDataAndVerifiesCounts() throws {
        let sandbox = temporaryDirectory()
        let legacy = sandbox.appendingPathComponent("Legacy", isDirectory: true)
        let appSupport = sandbox.appendingPathComponent("AppSupport", isDirectory: true)
        let destination = sandbox.appendingPathComponent("NewWorkspace", isDirectory: true)
        defer { remove(sandbox) }
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("Papers"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        let oldStore = WorkspaceStore(storageDirectory: legacy)
        let projectID = try XCTUnwrap(oldStore.projects.first?.id)
        let source = sandbox.appendingPathComponent("legacy.pdf")
        try makePDF(text: "Migration").write(to: source)
        _ = try oldStore.importPaper(from: source, projectID: projectID)
        let agent = AgentStore(storageDirectory: legacy)
        _ = try XCTUnwrap(agent.createConversation(projectID: projectID, title: "旧对话"))
        let workflows = WorkflowStore(storageDirectory: legacy)
        _ = try XCTUnwrap(workflows.createWorkflow(name: "旧工作流", projectID: projectID))

        let manager = WorkspaceManager(applicationSupportDirectory: appSupport, legacySupportDirectory: legacy)
        let preview = try manager.migrationPreview(destination: destination)
        XCTAssertEqual(preview.paperCount, 1)
        XCTAssertEqual(preview.conversationCount, 1)
        XCTAssertEqual(preview.workflowCount, 1)
        XCTAssertGreaterThan(preview.fileCount, 0)
        _ = try manager.migrateLegacy(preview: preview)

        let migratedStore = WorkspaceStore(storageDirectory: destination)
        let migratedAgent = AgentStore(storageDirectory: destination)
        let migratedWorkflows = WorkflowStore(storageDirectory: destination)
        XCTAssertEqual(migratedStore.papers.count, 1)
        XCTAssertEqual(migratedAgent.snapshot.conversations.count, 1)
        XCTAssertEqual(migratedWorkflows.snapshot.workflows.count, 1)
        let paper = try XCTUnwrap(migratedStore.papers.first)
        XCTAssertNotNil(migratedStore.paperFileURL(paper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("workspace.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.appendingPathComponent(".labcrew/migration.json").path))
        let files = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "json" {
            let data = try Data(contentsOf: file)
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("apiKey"))
        }
    }

    func testMigrationVerifiesNestedFilesAndNormalizesLegacyResourcePaths() throws {
        let sandbox = temporaryDirectory()
        let legacy = sandbox.appendingPathComponent("Legacy", isDirectory: true)
        let appSupport = sandbox.appendingPathComponent("AppSupport", isDirectory: true)
        let destination = sandbox.appendingPathComponent("Destination", isDirectory: true)
        defer { remove(sandbox) }
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("Papers/nested", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        let project = ResearchProject(name: "旧课题", field: "化学", summary: "")
        let projectID = project.id
        let bareID = UUID()
        let prefixedID = UUID()
        let snapshot = WorkspaceSnapshot(
            projects: [project],
            papers: [
                Paper(id: bareID, title: "裸文件名", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: "bare.pdf", projectID: projectID),
                Paper(id: prefixedID, title: "带前缀", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: "Papers/prefixed.pdf", projectID: projectID)
            ],
            datasets: [],
            settings: WorkspaceSettings()
        )
        let data = try WorkspaceJSON.encoder.encode(snapshot)
        try data.write(to: legacy.appendingPathComponent("workspace.json"))
        try Data("bare".utf8).write(to: legacy.appendingPathComponent("Papers/bare.pdf"))
        try Data("prefixed".utf8).write(to: legacy.appendingPathComponent("Papers/prefixed.pdf"))
        try Data("nested".utf8).write(to: legacy.appendingPathComponent("Papers/nested/extra.txt"))

        // Files outside the supported snapshots/resource directories are not
        // part of migration and must not inflate preview counts or bytes.
        let ignoredData = Data(repeating: 0x7f, count: 4096)
        try ignoredData.write(to: legacy.appendingPathComponent("cache.db"))
        try ignoredData.write(to: appSupport.appendingPathComponent("recent-workspaces.json"))

        let manager = WorkspaceManager(applicationSupportDirectory: appSupport, legacySupportDirectory: legacy)
        let preview = try manager.migrationPreview(destination: destination)
        XCTAssertEqual(preview.fileCount, 4) // workspace.json + 3 nested resources
        XCTAssertEqual(preview.estimatedBytes, try migrationBytes(in: legacy, names: ["workspace.json", "Papers"]))
        let root = try manager.migrateLegacy(preview: preview)
        let migrated = WorkspaceStore(storageDirectory: root)

        for paper in migrated.papers {
            XCTAssertTrue(paper.fileName?.hasPrefix("Papers/") == true)
            XCTAssertNotNil(migrated.paperFileURL(paper), paper.title)
        }
        XCTAssertEqual(migrated.papers.first { $0.id == bareID }?.fileName, "Papers/bare.pdf")
        XCTAssertEqual(migrated.papers.first { $0.id == prefixedID }?.fileName, "Papers/prefixed.pdf")
        let manifestURL = root.appendingPathComponent(".labcrew/migration.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
        XCTAssertEqual(manifest?["verifiedFiles"] as? Int, 4) // workspace.json + 3 resources
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Papers/Papers").path))
    }

    func testMigrationSkipsResourceSymlinksAndRejectsSnapshotSymlink() throws {
        let sandbox = temporaryDirectory()
        let legacy = sandbox.appendingPathComponent("Legacy", isDirectory: true)
        let appSupport = sandbox.appendingPathComponent("AppSupport", isDirectory: true)
        let destination = sandbox.appendingPathComponent("Destination", isDirectory: true)
        let outside = sandbox.appendingPathComponent("Outside", isDirectory: true)
        defer { remove(sandbox) }
        try FileManager.default.createDirectory(at: legacy.appendingPathComponent("Papers/nested", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        let project = ResearchProject(name: "链接测试", field: "化学", summary: "")
        let snapshot = WorkspaceSnapshot(projects: [project], papers: [], datasets: [], settings: WorkspaceSettings())
        try WorkspaceJSON.encoder.encode(snapshot).write(to: legacy.appendingPathComponent("workspace.json"))
        try Data("regular".utf8).write(to: legacy.appendingPathComponent("Papers/regular.txt"))
        try Data("nested".utf8).write(to: legacy.appendingPathComponent("Papers/nested/extra.txt"))
        try Data("external".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        try FileManager.default.createSymbolicLink(
            at: legacy.appendingPathComponent("Papers/linked.txt"),
            withDestinationURL: outside.appendingPathComponent("secret.txt")
        )
        try FileManager.default.createSymbolicLink(
            at: legacy.appendingPathComponent("Papers/linked-dir", isDirectory: true),
            withDestinationURL: outside
        )

        let manager = WorkspaceManager(applicationSupportDirectory: appSupport, legacySupportDirectory: legacy)
        let preview = try manager.migrationPreview(destination: destination)
        XCTAssertEqual(preview.fileCount, 3) // workspace.json + two regular files
        let root = try manager.migrateLegacy(preview: preview)
        let copiedPapers = root.appendingPathComponent("Papers", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedPapers.appendingPathComponent("regular.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedPapers.appendingPathComponent("nested/extra.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copiedPapers.appendingPathComponent("linked.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copiedPapers.appendingPathComponent("linked-dir").path))
        let manifest = try Data(contentsOf: root.appendingPathComponent(".labcrew/migration.json"))
        let object = try JSONSerialization.jsonObject(with: manifest) as? [String: Any]
        XCTAssertEqual(object?["verifiedFiles"] as? Int, preview.fileCount)

        let linkedSnapshotLegacy = sandbox.appendingPathComponent("LinkedSnapshot", isDirectory: true)
        let linkedDestination = sandbox.appendingPathComponent("LinkedDestination", isDirectory: true)
        try FileManager.default.createDirectory(at: linkedSnapshotLegacy, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: outside.appendingPathComponent("linked-workspace.json"))
        try FileManager.default.createSymbolicLink(
            at: linkedSnapshotLegacy.appendingPathComponent("workspace.json"),
            withDestinationURL: outside.appendingPathComponent("linked-workspace.json")
        )
        let linkedManager = WorkspaceManager(applicationSupportDirectory: appSupport, legacySupportDirectory: linkedSnapshotLegacy)
        XCTAssertThrowsError(try linkedManager.migrationPreview(destination: linkedDestination))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("linked-workspace.json").path))
    }

    func testMigrationRejectsCorruptJSONWithoutDeletingSource() throws {
        let sandbox = temporaryDirectory()
        let legacy = sandbox.appendingPathComponent("Legacy", isDirectory: true)
        let appSupport = sandbox.appendingPathComponent("AppSupport", isDirectory: true)
        let destination = sandbox.appendingPathComponent("Destination", isDirectory: true)
        defer { remove(sandbox) }
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try Data("{ broken".utf8).write(to: legacy.appendingPathComponent("workspace.json"))
        let manager = WorkspaceManager(applicationSupportDirectory: appSupport, legacySupportDirectory: legacy)

        XCTAssertThrowsError(try manager.migrationPreview(destination: destination))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("workspace.json").path))
    }

    func testCorruptWorkspaceJSONIsQuarantined() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        try Data("{ broken".utf8).write(to: root.appendingPathComponent("workspace.json"))
        let store = WorkspaceStore(storageDirectory: root)
        XCTAssertNotNil(store.lastError)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("workspace-corrupt-") })
    }

    private func migrationBytes(in root: URL, names: [String]) throws -> Int64 {
        var bytes: Int64 = 0
        for name in names {
            let url = root.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if !isDirectory.boolValue {
                bytes += Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            } else if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
                for case let file as URL in enumerator {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
                }
            }
        }
        return bytes
    }

    private func makePDF(text: String) -> Data {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        view.string = text
        let printOperation = NSPrintOperation(view: view)
        printOperation.showsPrintPanel = false
        printOperation.showsProgressPanel = false
        let printInfo = NSPrintInfo.shared
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString + ".pdf")
        printOperation.printInfo = printInfo
        printOperation.run()
        let url = printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] as? URL
        return (try? Data(contentsOf: try XCTUnwrap(url))) ?? Data()
    }
}
