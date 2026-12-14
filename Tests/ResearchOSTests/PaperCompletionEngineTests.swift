import XCTest
@testable import ResearchOS

final class PaperCompletionEngineTests: XCTestCase {
    func testG4BlocksOpenIssueAndMissingAuthorComplianceArchive() {
        var paper = ResearchPaper(title: "未完成")
        paper.reviewIssues = [InternalReviewIssue(title: "过度推论", detail: "需补证据")]
        let blockers = PaperCompletionEngine.g4Blockers(paper)
        XCTAssertTrue(blockers.contains { $0.nodeID == "N16" })
        XCTAssertTrue(blockers.contains { $0.nodeID == "N20" })
        XCTAssertTrue(blockers.contains { $0.nodeID == "N21" })
        XCTAssertFalse(PaperCompletionEngine.canApproveG4(paper))
    }

    func testG4AllowsWaivedIssueWithReasonAndComplianceNotApplicable() throws {
        var paper = completeG4Paper()
        paper.reviewIssues[0].status = "waived"
        paper.reviewIssues[0].resolution = "经合作者确认不影响结论，延期至补充材料"
        for index in paper.complianceRecords.indices {
            paper.complianceRecords[index].humanConfirmed = false
            paper.complianceRecords[index].notApplicableReason = "纯理论/公开数据，经用户确认不适用"
        }
        XCTAssertTrue(PaperCompletionEngine.canApproveG4(paper), "\(PaperCompletionEngine.g4Blockers(paper))")
    }

    func testAuthorSubmissionConsentIsRequired() {
        var paper = completeG4Paper()
        paper.authors[0].submissionConsent = false
        XCTAssertFalse(PaperCompletionEngine.canApproveG4(paper))
    }

    func testPreparedG4FailCheckBlocksLifecycleApproval() throws {
        var paper = ResearchPaper(title: "空")
        PaperTemplatePlanner.initialize(&paper)
        PaperCompletionEngine.prepareG4Checks(paper: &paper)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g4, comment: "强行通过", paper: &paper))
        XCTAssertNotEqual(paper.gate(.g4)?.decision, .approved)
    }

    func testProofRequiresEveryItemResolution() {
        var paper = ResearchPaper(title: "Proof")
        XCTAssertFalse(PaperCompletionEngine.canCompleteProof(paper))
        paper.proofItems = [ProofCheckItem(title: "作者姓名")]
        XCTAssertFalse(PaperCompletionEngine.canCompleteProof(paper))
        paper.proofItems[0].status = "resolved"
        paper.proofItems[0].resolution = "已核对"
        paper.proofItems[0].resolvedAt = Date()
        XCTAssertTrue(PaperCompletionEngine.canCompleteProof(paper))
    }

    func testPreparedG6FailsEveryN28CheckWhenProofIncomplete() throws {
        var paper = ResearchPaper(title: "Proof gate")
        PaperTemplatePlanner.initialize(&paper)
        PaperCompletionEngine.prepareG6Checks(paper: &paper)
        let checks = try XCTUnwrap(paper.gate(.g6)?.checks.filter { $0.nodeID == "N28" })
        XCTAssertFalse(checks.isEmpty)
        XCTAssertTrue(checks.allSatisfy { $0.automaticResult == .fail })
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g6, comment: "跳过", paper: &paper))
    }

    func testJournalMetricsWithoutSourceAreUnknown() {
        var profile = JournalProfile(id: "j1")
        profile.impactFactor = "12.3"
        profile.acceptanceRate = "20%"
        let sanitized = PaperCompletionEngine.sanitizedJournalProfile(profile)
        XCTAssertEqual(sanitized.impactFactor, "unknown")
        XCTAssertEqual(sanitized.acceptanceRate, "unknown")
        XCTAssertEqual(sanitized.reviewTime, "unknown")
    }

    func testDOINormalizationChecksFormatOnly() throws {
        let normalized = try PaperCompletionEngine.normalizeAndValidateDOI("https://doi.org/10.1234/ABC.9")
        XCTAssertEqual(normalized, "10.1234/abc.9")
        XCTAssertThrowsError(try PaperCompletionEngine.normalizeAndValidateDOI("10.not-a-prefix/x"))
        XCTAssertThrowsError(try PaperCompletionEngine.normalizeAndValidateDOI(""))
    }

    func testTransferPreservesOriginalAndDoesNotCopyExternalSubmissionState() {
        var original = completeG4Paper()
        let artifact = ArtifactVersion(paperID: original.id, title: "旧稿", role: .manuscriptSection, relativePath: "manuscript/v1.tex")
        original.artifacts = [artifact]
        PaperLifecycleEngine.registerSubmission(journalName: "原期刊", revisionID: UUID(), packageArtifactID: nil, paper: &original)
        let originalID = original.id
        let transfer = PaperCompletionEngine.makeTransfer(from: original, newJournalName: "新期刊", reason: "拒稿转投")
        XCTAssertEqual(transfer.branchOfPaperID, originalID)
        XCTAssertTrue(transfer.submissions.isEmpty)
        XCTAssertNil(transfer.activeMissionID)
        XCTAssertEqual(transfer.currentStage, .internalReview)
        XCTAssertFalse(transfer.auditEvents.isEmpty)
        XCTAssertEqual(original.submissions.first?.journalName, "原期刊")
        XCTAssertFalse(transfer.artifacts.isEmpty)
        XCTAssertTrue(transfer.artifacts.allSatisfy { $0.paperID == transfer.id && $0.sourcePaperID == originalID && $0.needsRecheck })
        XCTAssertEqual(Set(transfer.artifacts.map(\.id)), Set(original.artifacts.map(\.id)), "branch references must keep artifact graph IDs stable")
    }

    @MainActor
    func testSubmissionPackageCopiesHashesAndFreezes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PaperStore(storageDirectory: root)
        var paper = try XCTUnwrap(store.create(title: "投稿包", researchType: .experiment))
        var submission = SubmissionRecord(journalName: "测试期刊")
        paper.submissions = [submission]
        let source = root.appendingPathComponent("manuscript.pdf")
        try Data("fake-pdf-content".utf8).write(to: source)
        let originalHash = try PaperArtifactIndex.sha256(of: source)

        let result = try PaperCompletionEngine.buildSubmissionPackage(
            paper: paper, paperStore: store, submissionID: submission.id,
            fileURLs: [source], journalName: "测试期刊"
        )
        XCTAssertTrue(result.artifact.isFrozen)
        XCTAssertEqual(result.artifact.status, .approved)
        XCTAssertEqual(result.artifact.sha256.count, 64)
        let copied = result.directory.appendingPathComponent("manuscript.pdf")
        XCTAssertEqual(try PaperArtifactIndex.sha256(of: copied), originalHash)
        let manifest = try Data(contentsOf: result.directory.appendingPathComponent("manifest.json"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let files = try XCTUnwrap(object["files"] as? [[String: Any]])
        XCTAssertEqual(files.first?["sha256"] as? String, originalHash)
        XCTAssertEqual(object["paperID"] as? String, paper.id.uuidString)
        XCTAssertEqual(object["submissionID"] as? String, submission.id.uuidString)
        XCTAssertEqual(result.paper.submissions.first?.packageArtifactID, result.artifact.id)
        XCTAssertEqual(result.artifact.relativePath, "submission/\(submission.id.uuidString)/manifest.json")
        XCTAssertEqual(result.artifact.paperID, paper.id)

        try Data("changed after freezing".utf8).write(to: source)
        XCTAssertEqual(try PaperArtifactIndex.sha256(of: copied), originalHash)
        XCTAssertThrowsError(try PaperCompletionEngine.buildSubmissionPackage(
            paper: result.paper, paperStore: store, submissionID: submission.id,
            fileURLs: [source], journalName: "测试期刊"
        ))
        XCTAssertThrowsError(try PaperCompletionEngine.buildSubmissionPackage(
            paper: paper, paperStore: store, submissionID: UUID(), fileURLs: [], journalName: "空"
        ))
        let unknownID = UUID()
        XCTAssertThrowsError(try PaperCompletionEngine.buildSubmissionPackage(
            paper: paper, paperStore: store, submissionID: unknownID,
            fileURLs: [source], journalName: "孤立包"
        )) { error in
            XCTAssertEqual(error as? PaperCompletionError, .unknownSubmission)
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: result.directory.deletingLastPathComponent().appendingPathComponent(unknownID.uuidString).path
        ))
    }

    @MainActor
    func testSubmissionPackageRejectsDuplicateAndReservedManifestNamesAndCleansUp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PaperStore(storageDirectory: root)
        let paper = try XCTUnwrap(store.create(title: "重名投稿包", researchType: .experiment))
        let submission = SubmissionRecord(journalName: "测试期刊")
        var paperWithSubmission = paper
        paperWithSubmission.submissions = [submission]
        let firstDir = root.appendingPathComponent("first", isDirectory: true)
        let secondDir = root.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondDir, withIntermediateDirectories: true)
        let first = firstDir.appendingPathComponent("figure.pdf")
        let second = secondDir.appendingPathComponent("figure.pdf")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        let package = root.appendingPathComponent(paper.id.uuidString, isDirectory: true)
            .appendingPathComponent("submission", isDirectory: true)
            .appendingPathComponent(submission.id.uuidString, isDirectory: true)

        XCTAssertThrowsError(try PaperCompletionEngine.buildSubmissionPackage(
            paper: paperWithSubmission, paperStore: store, submissionID: submission.id,
            fileURLs: [first, second], journalName: "测试期刊"
        )) { error in
            XCTAssertEqual(error as? PaperCompletionError, .duplicatePackageFile("figure.pdf"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path), "failed package must remove partial copies")

        let manifest = root.appendingPathComponent("manifest.json")
        try Data("user manifest".utf8).write(to: manifest)
        XCTAssertThrowsError(try PaperCompletionEngine.buildSubmissionPackage(
            paper: paperWithSubmission, paperStore: store, submissionID: submission.id,
            fileURLs: [manifest], journalName: "测试期刊"
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
    }

    func testJournalSourceIsRequiredForPreciseMetrics() throws {
        var paper = ResearchPaper(title: "期刊")
        var profile = JournalProfile(name: "Journal X")
        profile.impactFactor = "9.9"
        XCTAssertThrowsError(try PaperCompletionEngine.registerJournalProfile(profile, sourceURL: "not-a-url", paper: &paper))
        let saved = try PaperCompletionEngine.registerJournalProfile(
            profile, sourceURL: "https://journal.example/guide", paper: &paper
        )
        XCTAssertEqual(saved.impactFactor, "9.9")
        XCTAssertEqual(saved.officialURL, "https://journal.example/guide")
        XCTAssertNotNil(saved.retrievedAt)
        var unsourced = JournalProfile(name: "道听途说")
        unsourced.impactFactor = "99"
        XCTAssertEqual(PaperCompletionEngine.sanitizedJournalProfile(unsourced).impactFactor, "unknown")
    }

    func testClaimEvidenceParserKeepsSectionsWhenHumanVerifiedYes() throws {
        let first = UUID(), second = UUID()
        let text = """
        来源 ID：10.1234/example
        定位：Table 2
        立场：contradict
        章节 ID（多个用逗号）：\(first.uuidString), \(second.uuidString)
        人工核验：是
        """
        let draft = ClaimFormParser.evidence(text)
        XCTAssertEqual(draft.sourceID, "10.1234/example")
        XCTAssertEqual(draft.locator, "Table 2")
        XCTAssertEqual(draft.stance, .contradict)
        XCTAssertTrue(draft.verifiedByHuman)
        XCTAssertEqual(draft.sectionIDs, [first, second])
        XCTAssertEqual(draft.invalidSectionTokens, 0)

        var invalid = text.replacingOccurrences(of: first.uuidString, with: "not-a-uuid")
        invalid = invalid.replacingOccurrences(of: "人工核验：是", with: "人工核验：否")
        let parsed = ClaimFormParser.evidence(invalid)
        XCTAssertFalse(parsed.verifiedByHuman)
        XCTAssertEqual(parsed.sectionIDs, [second])
        XCTAssertEqual(parsed.invalidSectionTokens, 1)
        XCTAssertEqual(ClaimFormParser.evidence("来源 ID：\n定位：\n立场：support").sourceID, "")
    }

    private func completeG4Paper() -> ResearchPaper {
        var paper = ResearchPaper(title: "完整 G4")
        PaperTemplatePlanner.initialize(&paper)
        var issue = InternalReviewIssue(title: "问题")
        issue.status = "closed"
        issue.resolution = "已修改并由人工复核"
        paper.reviewIssues = [issue]
        var author = AuthorRecord(name: "作者", order: 0)
        author.contributionConfirmed = true
        author.conflictConfirmed = true
        author.submissionConsent = true
        paper.authors = [author]
        paper.complianceRecords = ["ethics", "dataAvailability"].map {
            var record = ComplianceRecord(kind: $0)
            record.humanConfirmed = true
            record.statement = "真实声明"
            return record
        }
        var archive = ArchiveRecord()
        archive.humanConfirmed = true
        archive.dataAvailabilityStatement = "数据可公开复核"
        paper.archives = [archive]
        return paper
    }
}
