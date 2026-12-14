import XCTest
@testable import ResearchOS

@MainActor
final class PaperStoreTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    private func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-paper-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testPaperCreatePersistReopenAndAttachMission() throws {
        let root = makeRoot()
        let store = PaperStore(storageDirectory: root)
        let paper = try XCTUnwrap(store.create(title: "钙钛矿稳定性研究", researchType: .experiment, field: "材料"))
        XCTAssertEqual(paper.stageRecords.count, PaperStage.allCases.count)
        XCTAssertEqual(paper.gates.count, PaperGateID.allCases.count)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("papers.json").path))

        let missionID = UUID()
        XCTAssertNotNil(store.attachMission(missionID, to: paper.id))
        let reopened = PaperStore(storageDirectory: root)
        let loaded = try XCTUnwrap(reopened.paper(id: paper.id))
        XCTAssertEqual(loaded.title, "钙钛矿稳定性研究")
        XCTAssertEqual(loaded.missionIDs, [missionID])
        XCTAssertEqual(reopened.selectedPaperID, paper.id)
        XCTAssertNotNil(try reopened.directory(for: loaded))
    }

    func testCreateSwitchesSelectedPaperForWorkspace() throws {
        let root = makeRoot()
        let store = PaperStore(storageDirectory: root)
        let first = try XCTUnwrap(store.create(title: "第一篇", researchType: .experiment))
        XCTAssertEqual(store.selectedPaperID, first.id)
        let second = try XCTUnwrap(store.create(title: "第二篇", researchType: .theory))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(store.selectedPaperID, second.id, "新建论文后工作区应指向最新论文")
        XCTAssertEqual(store.paper(id: store.selectedPaperID)?.title, "第二篇")
    }

    func testMissingPaperFileDoesNotCreatePaperOrManuscript() {
        let root = makeRoot()
        let store = PaperStore(storageDirectory: root)
        XCTAssertTrue(store.papers.isEmpty)
        XCTAssertNil(store.selectedPaper)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("papers.json").path))
    }

    func testToleratesMissingFieldsUnknownEnumsAndOneCorruptArrayItem() throws {
        let root = makeRoot()
        let json = """
        {
          "version": 1,
          "selectedPaperID": null,
          "papers": [
            {"id":"\(UUID().uuidString)","title":"旧论文","currentStage":"unknown_stage","researchType":"future_type",
             "artifacts":[
               {"id":"\(UUID().uuidString)","paperID":"\(UUID().uuidString)","role":"future_role","version":2},
               {"id":"not-a-uuid","paperID":"bad"}
             ]},
            {"title":"缺少 id，必须跳过"}
          ]
        }
        """
        try json.write(to: root.appendingPathComponent("papers.json"), atomically: true, encoding: .utf8)
        let store = PaperStore(storageDirectory: root)
        XCTAssertEqual(store.papers.count, 1, store.lastError ?? "论文数组不应整体丢失")
        let paper = try XCTUnwrap(store.papers.first, store.lastError ?? "论文数组为空")
        XCTAssertEqual(paper.currentStage, .conception)
        XCTAssertEqual(paper.researchType, .experiment)
        XCTAssertEqual(paper.artifacts.count, 1)
        XCTAssertEqual(paper.artifacts.first?.role, .other)
        XCTAssertEqual(paper.artifacts.first?.version, 2)
    }

    func testWriteGateBlocksStaleWorkspaceWrites() throws {
        let root = makeRoot()
        let store = PaperStore(storageDirectory: root)
        let gate = WorkspaceWriteGate()
        store.writeGate = gate
        var paper = try XCTUnwrap(store.create(title: "切换前", researchType: .theory))
        gate.suspend()
        paper.title = "不应写入"
        XCTAssertThrowsError(try store.save())
    }
}
