import XCTest
import SwiftUI
import AppKit
import PDFKit
@testable import ResearchOS

final class ResearchOSTests: XCTestCase {
    func testCSVQuotedFieldsAndStats() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("experiment.csv")
        let csv = "sample,value,note\nA,1.5,\"control, baseline\"\nB,2.5,\"repeated \"\"trial\"\"\"\nC,not-a-number,\n"
        try csv.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: directory) }

        let table = try CSVParser.parse(url: url)
        XCTAssertEqual(table.headers, ["sample", "value", "note"])
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertEqual(table.rows[0][2], "control, baseline")
        XCTAssertEqual(table.rows[1][2], "repeated \"trial\"")
        XCTAssertEqual(table.rows[2][1], "not-a-number")

        let summary = try XCTUnwrap(table.numericColumns.first)
        XCTAssertEqual(summary.name, "value")
        XCTAssertEqual(summary.count, 2)
        XCTAssertEqual(summary.mean, 2.0, accuracy: 0.0001)
        XCTAssertEqual(summary.minimum, 1.5)
        XCTAssertEqual(summary.maximum, 2.5)
    }

    func testTSVDelimiterAndPadding() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).tsv")
        try "name\tscore\tgroup\nalpha\t10\tA\nbeta\t20\tB\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let table = try CSVParser.parse(url: url)
        XCTAssertEqual(table.headers.count, 3)
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[1], ["beta", "20", "B"])
        XCTAssertEqual(table.numericColumns.first?.mean, 15)
    }

    func testWorkspaceSnapshotDateRoundTrip() throws {
        var project = ResearchProject(name: "测试课题", field: "测试", summary: "验证持久化")
        project.tasks.append(ResearchTask(title: "任务", isDone: true))
        let paper = Paper(
            title: "论文",
            authors: "作者",
            year: "2026",
            venue: "",
            doi: "10.0000/test",
            tags: ["测试"],
            status: .reading,
            notes: "笔记"
        )
        let snapshot = WorkspaceSnapshot(projects: [project], papers: [paper], settings: WorkspaceSettings())
        let data = try WorkspaceJSON.encoder.encode(snapshot)
        let decoded = try WorkspaceJSON.decoder.decode(WorkspaceSnapshot.self, from: data)

        XCTAssertEqual(decoded.projects.count, 1)
        XCTAssertEqual(decoded.projects[0].id, project.id)
        XCTAssertEqual(decoded.projects[0].name, project.name)
        XCTAssertEqual(decoded.projects[0].tasks, project.tasks)
        XCTAssertEqual(decoded.projects[0].createdAt.timeIntervalSince1970,
                       project.createdAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(decoded.papers.count, 1)
        XCTAssertEqual(decoded.papers[0].id, paper.id)
        XCTAssertEqual(decoded.papers[0].doi, paper.doi)
        XCTAssertEqual(decoded.papers[0].addedAt.timeIntervalSince1970,
                       paper.addedAt.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(decoded.settings.appearance, .system)

        var legacyProject = project
        legacyProject.createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        legacyProject.updatedAt = legacyProject.createdAt
        let legacySnapshot = WorkspaceSnapshot(projects: [legacyProject], papers: [])
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        let legacyData = try legacyEncoder.encode(legacySnapshot)
        let decodedLegacy = try WorkspaceJSON.decoder.decode(WorkspaceSnapshot.self, from: legacyData)
        XCTAssertEqual(decodedLegacy.projects[0].createdAt, legacyProject.createdAt)
    }

    @MainActor
    func testWorkspaceStorePersistsAcrossReload() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.projects.count, 2)
        let id = store.addProject(name: "持久化测试", field: "测试", summary: "重新加载后仍存在")
        store.addTask(title: "保存任务", to: id)
        store.toggleTask(store.projects.first(where: { $0.id == id })!.tasks[0].id, in: id)
        store.settings.workspaceName = "测试空间"
        store.save()

        let reloaded = WorkspaceStore(storageDirectory: directory)
        XCTAssertNil(reloaded.lastError)
        XCTAssertEqual(reloaded.projects.first?.name, "持久化测试")
        XCTAssertEqual(reloaded.projects.first?.tasks.first?.title, "保存任务")
        XCTAssertTrue(reloaded.projects.first?.tasks.first?.isDone ?? false)
        XCTAssertEqual(reloaded.settings.workspaceName, "测试空间")
    }

    @MainActor
    func testWindowFocusMinimizeRestoreAndMaximize() {
        let manager = WindowManager()
        manager.updateViewport(CGSize(width: 1440, height: 900))
        manager.open(.home)
        let id = try! XCTUnwrap(manager.windows.first?.id)
        let originalFrame = manager.windows[0].frame

        manager.minimize(id: id)
        XCTAssertTrue(manager.windows[0].minimized)
        XCTAssertNil(manager.focusedWindow)

        manager.restore(id: id)
        XCTAssertFalse(manager.windows[0].minimized)
        XCTAssertEqual(manager.focusedWindow?.id, id)

        manager.toggleMaximize(id: id)
        XCTAssertTrue(manager.windows[0].isMaximized)
        manager.toggleMaximize(id: id)
        XCTAssertFalse(manager.windows[0].isMaximized)
        XCTAssertEqual(manager.windows[0].frame, originalFrame)

        manager.open(.projects)
        XCTAssertEqual(manager.windows.count, 2)
        manager.close(id: id)
        XCTAssertEqual(manager.windows.count, 1)
    }
}
