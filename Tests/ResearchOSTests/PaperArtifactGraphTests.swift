import XCTest
@testable import ResearchOS

@MainActor
final class PaperArtifactGraphTests: XCTestCase {
    func testVersionsFreezeAndInvalidateOnlyDownstream() throws {
        var paper = ResearchPaper(title: "版本")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dataURL = root.appendingPathComponent("raw.csv")
        try Data("a,b\n1,2".utf8).write(to: dataURL)

        let raw = try PaperArtifactIndex.register(
            paper: &paper, title: "原始数据", role: .rawData, fileURL: dataURL,
            relativePath: "data/raw.csv", nodeID: "N08"
        )
        try PaperArtifactIndex.freeze(raw.id, paper: &paper)
        let clean = try PaperArtifactIndex.register(
            paper: &paper, title: "清洗数据", role: .cleanData, fileURL: dataURL,
            relativePath: "data/clean.csv", nodeID: "N09", dependencyIDs: [raw.id]
        )
        let figure = try PaperArtifactIndex.register(
            paper: &paper, title: "图1", role: .figure, fileURL: dataURL,
            relativePath: "figures/fig1.png", nodeID: "N11", dependencyIDs: [clean.id]
        )
        let storyline = try PaperArtifactIndex.register(
            paper: &paper, title: "故事线", role: .storyline, fileURL: dataURL,
            relativePath: "manuscript/story.md", nodeID: "N12"
        )
        let unrelated = try PaperArtifactIndex.register(
            paper: &paper, title: "检索", role: .bibliography, fileURL: dataURL,
            relativePath: "evidence/refs.json", nodeID: "N02"
        )

        let affected = PaperArtifactIndex.invalidateDownstream(
            from: [raw.id], reason: "原始采集补录", paper: &paper
        )
        XCTAssertEqual(affected, [clean.id, figure.id])
        XCTAssertEqual(paper.artifact(clean.id)?.needsRecheck, true)
        XCTAssertEqual(paper.artifact(figure.id)?.needsRecheck, true)
        XCTAssertEqual(paper.artifact(storyline.id)?.needsRecheck, false)
        XCTAssertEqual(paper.artifact(unrelated.id)?.needsRecheck, false)
        XCTAssertEqual(paper.artifact(raw.id)?.sha256, try PaperArtifactIndex.sha256(of: dataURL))

        let raw2 = try PaperArtifactIndex.register(
            paper: &paper, title: "原始数据补录", role: .rawData, fileURL: dataURL,
            relativePath: "data/raw-v2.csv", nodeID: "N08", parentIDs: [raw.id]
        )
        XCTAssertEqual(raw2.version, 2)
        XCTAssertEqual(raw2.parentVersionIDs, [raw.id])
        XCTAssertEqual(paper.artifact(raw.id)?.isFrozen, true)
    }

    func testReopenDesignStagePreservesGateHistoryAndMovesBackwards() throws {
        var paper = ResearchPaper(title: "回流")
        let plan = try PaperArtifactIndex.register(
            paper: &paper, title: "方案", role: .studyPlan, fileURL: nil,
            relativePath: "manuscript/plan.md", nodeID: "N05"
        )
        let draft = try PaperArtifactIndex.register(
            paper: &paper, title: "初稿", role: .manuscriptSection, fileURL: nil,
            relativePath: "manuscript/draft.md", nodeID: "N14", dependencyIDs: [plan.id]
        )
        paper.currentStage = .storyline
        try PaperArtifactIndex.reopen(
            stage: .design, reason: "预实验不支持，修改方案", sourceArtifactIDs: [plan.id], paper: &paper
        )
        XCTAssertEqual(paper.currentStage, .design)
        XCTAssertEqual(paper.stageRecord(.design)?.status, .changesRequested)
        XCTAssertEqual(paper.artifact(draft.id)?.needsRecheck, true)
        XCTAssertTrue(paper.auditEvents.contains { $0.kind == "stage_reopened_with_versions" })
    }
}
