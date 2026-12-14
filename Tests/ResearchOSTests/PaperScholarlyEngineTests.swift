import XCTest
@testable import ResearchOS

final class PaperScholarlyEngineTests: XCTestCase {
    func testManualDOIValidationNormalizesWithoutClaimingExistence() throws {
        XCTAssertEqual(
            try PaperCompletionEngine.normalizeAndValidateDOI(" https://doi.org/10.1234/ABC-XYZ "),
            "10.1234/abc-xyz"
        )
        XCTAssertEqual(
            try PaperCompletionEngine.normalizeAndValidateDOI("doi:10.1000/example"),
            "10.1000/example"
        )
        for invalid in ["", "10.1234", "https://example.com/10.1234/x", "10.1234/x\nDELETE", String(repeating: "a", count: 2_049)] {
            XCTAssertThrowsError(try PaperCompletionEngine.normalizeAndValidateDOI(invalid), invalid)
        }
    }

    func testVerifiedCitationHasNoIssuesAndMatchesCaseInsensitively() {
        let paper = makePaper(citationKeys: ["Smith2024"])
        let entry = makeEntry(key: "smith2024", doi: "10.1234/real-example", verified: true)

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [entry])

        XCTAssertTrue(issues.isEmpty, "已核实且被引用的文献不应产生问题：\(issues)")
    }

    func testMissingCitationKeyIsReported() {
        let paper = makePaper(citationKeys: ["Missing2025"])

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [])

        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, PaperBibliographyEngine.missingSource)
        XCTAssertEqual(issues.first?.citationKey, "Missing2025")
    }

    func testUnreferencedBibliographyEntryIsOrphan() {
        let paper = makePaper()
        let entry = makeEntry(key: "unused2024", doi: "10.1234/unused", verified: true)

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [entry])

        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, PaperBibliographyEngine.orphanCitation)
        XCTAssertEqual(issues.first?.citationKey, "unused2024")
    }

    func testUnverifiedCitationDoesNotBecomeVerifiedAutomatically() {
        let paper = makePaper(citationKeys: ["fakeDOI"])
        var entry = makeEntry(key: "fakeDOI", doi: "10.0000/not-a-real-doi", verified: false)

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [entry])

        XCTAssertEqual(issues.map(\.kind), [PaperBibliographyEngine.unverifiedSource])
        XCTAssertFalse(entry.metadataVerified)
        XCTAssertTrue(PaperBibliographyEngine.canMarkVerified(entry: entry))
        XCTAssertFalse(entry.metadataVerified, "仅具备核验条件不能自动改成已核验")

        entry.doi = ""
        entry.sourceID = "   "
        XCTAssertFalse(PaperBibliographyEngine.canMarkVerified(entry: entry))
        entry.sourceID = "source-42"
        XCTAssertTrue(PaperBibliographyEngine.canMarkVerified(entry: entry))

        entry.title = "  "
        XCTAssertFalse(PaperBibliographyEngine.canMarkVerified(entry: entry))
    }

    func testContradictedEvidenceIsReported() throws {
        var claim = Claim(text: "该材料在所有条件下都稳定")
        var link = EvidenceLink(sourceID: "dataset-7", sourceType: .dataset)
        link.stance = .contradict
        claim.evidenceLinks = [link]
        let paper = makePaper(claims: [claim])

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [])

        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, PaperBibliographyEngine.contradictedEvidence)
        XCTAssertEqual(issues.first?.claimID, claim.id)
    }

    func testCandidateClaimWithoutEvidenceIsStillMissingSource() {
        let claim = Claim(text: "候选但没有来源的主张")
        XCTAssertEqual(claim.status, "candidate")
        let paper = makePaper(claims: [claim])

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [])

        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues.first?.kind, PaperBibliographyEngine.missingSource)
        XCTAssertEqual(issues.first?.claimID, claim.id)
    }

    func testUnverifiedLiteratureEvidenceIsReportedForClaim() throws {
        var claim = Claim(text: "已有研究支持该现象")
        let link = EvidenceLink(sourceID: "lit-1", sourceType: .literature)
        claim.evidenceLinks = [link]
        let paper = makePaper(citationKeys: ["lit-1"], claims: [claim])
        let entry = makeEntry(key: "lit-1", sourceID: "lit-1", verified: false)

        let issues = PaperBibliographyEngine.audit(paper: paper, bibliography: [entry])
        let claimIssues = issues.filter { $0.claimID == claim.id }

        XCTAssertEqual(claimIssues.count, 1)
        XCTAssertEqual(claimIssues.first?.kind, PaperBibliographyEngine.unverifiedSource)
    }

    func testMixedResponsesMissingAnyClosureFieldBlocksClose() throws {
        for scenario in 0...7 {
            let comment = ReviewComment(originalText: "意见 \(scenario)")
            var round = ReviewRound(number: 1)
            round.comments = [comment]

            if scenario > 0 {
                var response = completeResponse(for: comment.id)
                switch scenario {
                case 1:
                    response.responseFinal = ""
                    response.responseDraft = "   "
                case 2:
                    response.sectionLocators = []
                    response.evidenceArtifactVersionIDs = []
                case 3:
                    response.authorStatus = .draft
                case 4:
                    response.isClosed = false
                case 5:
                    response.disposition = .cannotFulfill
                    response.authorStatus = .confirmed
                case 6:
                    response.disposition = .cannotFulfill
                    response.authorStatus = .cannotFulfillExplained
                    response.responseFinal = ""
                case 7:
                    response.authorStatus = .cannotFulfillExplained
                    response.responseFinal = ""
                default:
                    break
                }
                round.responses = [response]
            }

            XCTAssertEqual(
                PaperReviewEngine.missingClosure(for: round),
                [comment.id],
                "未闭环场景 \(scenario) 应返回该意见"
            )

            var submission = SubmissionRecord(journalName: "测试期刊")
            submission.status = .peerReview
            submission.rounds = [round]
            let roundID = round.id

            XCTAssertThrowsError(try PaperReviewEngine.close(roundID: roundID, submission: &submission)) { error in
                guard case PaperScholarlyError.incompleteResponses(let ids)? = error as? PaperScholarlyError else {
                    return XCTFail("应抛出 incompleteResponses，实际为 \(error)")
                }
                XCTAssertEqual(ids.count, 1)
            }
            XCTAssertNotEqual(submission.rounds.first?.decision, "closed")
            XCTAssertEqual(submission.status, .peerReview)
        }
    }

    func testCompleteRoundClosesWithoutChangingSubmissionStatusToAccepted() throws {
        let first = ReviewComment(originalText: "请补充实验")
        let second = ReviewComment(originalText: "请澄清方法")
        var round = ReviewRound(number: 2)
        round.comments = [first, second]
        round.responses = [completeResponse(for: first.id), completeResponse(for: second.id)]

        var submission = SubmissionRecord(journalName: "测试期刊")
        submission.status = .revisionRequired
        submission.rounds = [round]

        XCTAssertTrue(PaperReviewEngine.missingClosure(for: round).isEmpty)
        XCTAssertNoThrow(try PaperReviewEngine.close(roundID: round.id, submission: &submission))
        XCTAssertEqual(submission.rounds.first?.decision, "closed")
        XCTAssertEqual(submission.rounds.first?.responses.count, 2)
        XCTAssertTrue(submission.rounds.allSatisfy { item in
            item.responses.allSatisfy(\.isClosed)
        })
        XCTAssertEqual(submission.status, .revisionRequired)
        XCTAssertNotEqual(submission.status, .accepted)
    }

    func testExplainedCannotFulfillWithFinalResponseCanClose() throws {
        let comment = ReviewComment(originalText: "请完成无法实现的请求")
        var round = ReviewRound(number: 1)
        round.comments = [comment]
        var response = completeResponse(for: comment.id)
        response.disposition = .cannotFulfill
        response.authorStatus = .cannotFulfillExplained
        response.responseFinal = "受现有设备限制无法完成，已在 Discussion 说明替代验证与局限。"
        round.responses = [response]

        var submission = SubmissionRecord(journalName: "测试期刊")
        submission.status = .peerReview
        submission.rounds = [round]

        XCTAssertTrue(PaperReviewEngine.missingClosure(for: round).isEmpty)
        XCTAssertNoThrow(try PaperReviewEngine.close(roundID: round.id, submission: &submission))
        XCTAssertEqual(submission.rounds.first?.decision, "closed")
    }

    func testPrepareResponsesAddsOnlyMissingPlaceholdersAndDoesNotOverwrite() throws {
        let first = ReviewComment(originalText: "已有回复")
        let second = ReviewComment(originalText: "尚待处理")
        var round = ReviewRound(number: 1)
        round.comments = [first, second]

        var existing = ResponseItem(commentID: first.id)
        existing.responseFinal = "保留这段人工回复"
        existing.authorStatus = .confirmed
        existing.isClosed = true
        round.responses = [existing]
        let existingID = existing.id

        PaperReviewEngine.prepareResponses(round: &round)
        PaperReviewEngine.prepareResponses(round: &round)

        XCTAssertEqual(round.responses.count, 2)
        let preserved = try XCTUnwrap(round.responses.first { $0.commentID == first.id })
        XCTAssertEqual(preserved.id, existingID)
        XCTAssertEqual(preserved.responseFinal, "保留这段人工回复")
        XCTAssertEqual(preserved.authorStatus, .confirmed)
        XCTAssertTrue(preserved.isClosed)

        let created = try XCTUnwrap(round.responses.first { $0.commentID == second.id })
        XCTAssertEqual(created.responseDraft, "")
        XCTAssertEqual(created.responseFinal, "")
        XCTAssertEqual(created.authorStatus, .draft)
        XCTAssertFalse(created.isClosed)
    }

    func testCloseUnknownRoundThrows() {
        var submission = SubmissionRecord(journalName: "测试期刊")
        submission.status = .submitted

        XCTAssertThrowsError(try PaperReviewEngine.close(roundID: UUID(), submission: &submission))
        XCTAssertEqual(submission.status, .submitted)
        XCTAssertTrue(submission.rounds.isEmpty)
    }

    // MARK: Helpers

    private func makePaper(citationKeys: [String] = [], claims: [Claim] = []) -> ResearchPaper {
        var paper = ResearchPaper(title: "引文审计测试")
        var section = ManuscriptSection(kind: .introduction)
        section.citationKeys = citationKeys
        var revision = ManuscriptRevision(version: 1)
        revision.sections = [section]
        var manuscript = Manuscript(title: "稿件")
        manuscript.revisions = [revision]
        paper.manuscripts = [manuscript]
        paper.claims = claims
        return paper
    }

    private func makeEntry(
        key: String,
        doi: String = "",
        sourceID: String = "",
        verified: Bool
    ) -> BibliographyEntry {
        var entry = BibliographyEntry(citationKey: key, title: "文献 \(key)")
        entry.doi = doi
        entry.sourceID = sourceID
        entry.metadataVerified = verified
        return entry
    }

    private func completeResponse(for commentID: UUID) -> ResponseItem {
        var response = ResponseItem(commentID: commentID)
        response.responseFinal = "已在修改稿中处理该意见。"
        response.sectionLocators = ["Results §3.2"]
        response.evidenceArtifactVersionIDs = [UUID()]
        response.authorStatus = .confirmed
        response.isClosed = true
        return response
    }
}
