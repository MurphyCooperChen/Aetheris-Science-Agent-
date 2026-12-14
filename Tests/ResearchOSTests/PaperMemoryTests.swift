import XCTest
@testable import ResearchOS

final class PaperMemoryTests: XCTestCase {
    func testOrdinaryChatHasNoPaperBlock() {
        XCTAssertNil(PaperMemory.contextBlock(for: nil))
    }

    func testPaperContextContainsStagePendingGateAndBoundary() throws {
        var paper = ResearchPaper(title: "钙钛矿稳定性")
        PaperTemplatePlanner.initialize(&paper)
        paper.currentStage = .design
        let block = try XCTUnwrap(PaperMemory.contextBlock(for: paper))
        XCTAssertTrue(block.contains("钙钛矿稳定性"))
        XCTAssertTrue(block.contains("方案与预验证"))
        XCTAssertTrue(block.contains("G2") || block.contains("预结果"))
        XCTAssertTrue(block.contains("不能替用户批准"))
    }

    @MainActor
    func testStoreWritesRelayMemoryAndReopenKeepsPaper() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PaperStore(storageDirectory: root)
        let paper = try XCTUnwrap(store.create(title: "记忆接力", researchType: .computation))
        let directory = try store.directory(for: paper)
        let url = directory.appendingPathComponent(PaperMemory.fileName)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("记忆接力"))
        XCTAssertTrue(text.contains("待处理质量门"))
        let reopened = PaperStore(storageDirectory: root)
        XCTAssertNotNil(reopened.paper(id: paper.id))
    }
}
