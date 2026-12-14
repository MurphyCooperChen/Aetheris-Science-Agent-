import XCTest
@testable import ResearchOS

final class PaperLifecycleTests: XCTestCase {
    func testGateRequiresHumanAndBlocksFailAndUnknown() throws {
        var paper = ResearchPaper(title: "门测试")
        let gate = try XCTUnwrap(paper.gate(.g1))
        for check in gate.checks where check.id != gate.checks.last?.id {
            var passed = check
            passed.automaticResult = .pass
            passed.evidenceRefs = ["evidence://test"]
            try PaperLifecycleEngine.updateCheck(passed, gate: .g1, paper: &paper)
        }
        var failed = try XCTUnwrap(gate.checks.first)
        failed.automaticResult = .fail
        failed.detail = "无来源"
        try PaperLifecycleEngine.updateCheck(failed, gate: .g1, paper: &paper)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g1, comment: "", paper: &paper))
        XCTAssertEqual(paper.gates.first?.decision, .pending)

        failed.automaticResult = .pass
        failed.evidenceRefs = ["evidence://1"]
        try PaperLifecycleEngine.updateCheck(failed, gate: .g1, paper: &paper)
        var unknown = try XCTUnwrap(gate.checks.last)
        unknown.automaticResult = .unavailable
        unknown.evidenceRefs = []
        unknown.humanVerified = false
        try PaperLifecycleEngine.updateCheck(unknown, gate: .g1, paper: &paper)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g1, comment: "先通过", paper: &paper))

        unknown.evidenceRefs = ["manual://checked"]
        try PaperLifecycleEngine.updateCheck(unknown, gate: .g1, paper: &paper)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g1, comment: "", paper: &paper))
        try PaperLifecycleEngine.approve(gate: .g1, comment: "已人工核对来源与资源", paper: &paper)
        XCTAssertEqual(paper.gates.first?.decision, .approved)
        XCTAssertEqual(paper.stageRecord(.conception)?.status, .passed)
    }

    func testWarnRequiresHumanReasonAndCannotBeSilentlyApproved() throws {
        var paper = ResearchPaper(title: "警告门")
        let gate = try XCTUnwrap(paper.gate(.g1))
        for check in gate.checks {
            var resolved = check
            resolved.automaticResult = .pass
            resolved.evidenceRefs = ["test://evidence"]
            try PaperLifecycleEngine.updateCheck(resolved, gate: .g1, paper: &paper)
        }
        var warning = try XCTUnwrap(paper.gate(.g1)?.checks.first)
        warning.automaticResult = .warn
        try PaperLifecycleEngine.updateCheck(warning, gate: .g1, paper: &paper)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g1, comment: "", paper: &paper))
        XCTAssertEqual(paper.gate(.g1)?.decision, .pending)
        try PaperLifecycleEngine.approve(gate: .g1, comment: "已人工复核该警告并接受剩余风险", paper: &paper)
        XCTAssertEqual(paper.gate(.g1)?.decision, .approved)
    }

    func testCannotSkipStagesButCanReopenBackwards() throws {
        var paper = ResearchPaper(title: "阶段")
        XCTAssertThrowsError(try PaperLifecycleEngine.move(&paper, to: .execution, reason: "跳跃"))
        try PaperLifecycleEngine.move(&paper, to: .design, reason: "进入方案")
        try PaperLifecycleEngine.move(&paper, to: .conception, reason: "缺口需重估")
        XCTAssertEqual(paper.currentStage, .conception)
        XCTAssertEqual(paper.stageRecord(.design)?.status, .changesRequested)
        XCTAssertTrue(paper.auditEvents.contains { $0.kind == "stage_reopened" })
    }

    func testSubmissionAndEditorialStatusRequireConfirmation() throws {
        var paper = ResearchPaper(title: "投稿")
        let revision = UUID()
        PaperLifecycleEngine.registerSubmission(journalName: "测试期刊", revisionID: revision, packageArtifactID: nil, paper: &paper)
        let id = try XCTUnwrap(paper.submissions.first?.id)
        XCTAssertEqual(paper.submissions.first?.status, .ready)
        XCTAssertThrowsError(try PaperLifecycleEngine.registerEditorialDecision(
            submissionID: id, kind: .accepted, detail: "模拟", sourceArtifactID: nil, userConfirmed: false, paper: &paper
        ))
        try PaperLifecycleEngine.confirmSubmitted(submissionID: id, externalManuscriptID: "MS-1", paper: &paper)
        XCTAssertEqual(paper.submissions.first?.status, .submitted)
        try PaperLifecycleEngine.registerEditorialDecision(
            submissionID: id, kind: .revisionRequired, detail: "大修", sourceArtifactID: nil, userConfirmed: true, paper: &paper
        )
        XCTAssertEqual(paper.submissions.first?.status, .revisionRequired)
        XCTAssertNotNil(paper.submissions.first?.submittedAt)
    }

    func testReviewRoundRequiresEveryResponseToClose() throws {
        var paper = ResearchPaper(title: "返修")
        let revision = UUID()
        PaperLifecycleEngine.registerSubmission(journalName: "期刊", revisionID: revision, packageArtifactID: nil, paper: &paper)
        let submissionID = try XCTUnwrap(paper.submissions.first?.id)
        var round = ReviewRound(number: 1)
        let first = ReviewComment(originalText: "请补充对照实验")
        let second = ReviewComment(originalText: "请解释机制")
        round.comments = [first, second]
        var response = ResponseItem(commentID: first.id)
        response.responseFinal = "已补充"
        response.sectionLocators = ["Results §3.2"]
        response.authorStatus = .confirmed
        response.isClosed = true
        round.responses = [response]
        paper.submissions[0].rounds = [round]
        let roundID = round.id
        XCTAssertThrowsError(try PaperLifecycleEngine.closeReviewRound(submissionID: submissionID, roundID: roundID, paper: &paper))

        var secondResponse = ResponseItem(commentID: second.id)
        secondResponse.responseFinal = "机制解释见 Discussion"
        secondResponse.sectionLocators = ["Discussion §2"]
        secondResponse.authorStatus = .confirmed
        secondResponse.isClosed = true
        paper.submissions[0].rounds[0].responses.append(secondResponse)
        XCTAssertNoThrow(try PaperLifecycleEngine.closeReviewRound(submissionID: submissionID, roundID: roundID, paper: &paper))
    }
}
