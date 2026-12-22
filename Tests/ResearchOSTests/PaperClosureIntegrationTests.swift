import XCTest
@testable import ResearchOS

final class PaperGateDecisionTests: XCTestCase {
    func testHumanDecisionsRequireReasonsAndFailCannotBeHidden() throws {
        var paper = ResearchPaper(title: "门禁")
        let check = try XCTUnwrap(paper.gate(.g1)?.checks.first)
        XCTAssertThrowsError(try PaperLifecycleEngine.decideCheck(
            checkID: check.id, gate: .g1, decision: .warn, reason: " ", paper: &paper
        ))
        XCTAssertThrowsError(try PaperLifecycleEngine.decideCheck(
            checkID: check.id, gate: .g1, decision: .notApplicable, reason: "", paper: &paper
        ))
        try PaperLifecycleEngine.decideCheck(
            checkID: check.id, gate: .g1, decision: .warn,
            reason: "样本受限但已披露", decidedBy: "李同学", date: Date(timeIntervalSince1970: 100), paper: &paper
        )
        var saved = try XCTUnwrap(paper.gate(.g1)?.checks.first)
        XCTAssertEqual(saved.effectiveResult, .warn)
        XCTAssertEqual(saved.decidedBy, "李同学")
        XCTAssertEqual(saved.humanDecidedAt, Date(timeIntervalSince1970: 100))
        XCTAssertFalse(saved.evidenceRefs.isEmpty)

        try PaperLifecycleEngine.decideCheck(
            checkID: check.id, gate: .g1, decision: .fail,
            reason: "关键来源不存在", paper: &paper
        )
        let groups = PaperGateDecisionEngine.groups(for: .g1, paper: paper)
        XCTAssertGreaterThanOrEqual(groups.count, 3)
        XCTAssertLessThanOrEqual(groups.count, 5)
        XCTAssertTrue(groups.contains { $0.hasFailure && $0.prominentChecks.contains { $0.id == check.id } })
        let originalCount = paper.gate(.g1)?.checks.count
        XCTAssertEqual(groups.flatMap(\.checks).count, originalCount)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g1, comment: "强行通过", paper: &paper))

        // Repeated updates are auditable and do not duplicate references.
        try PaperLifecycleEngine.decideCheck(
            checkID: check.id, gate: .g1, decision: .fail, reason: "仍失败", paper: &paper
        )
        saved = try XCTUnwrap(paper.gate(.g1)?.checks.first)
        XCTAssertEqual(saved.evidenceRefs.filter { $0.contains("/fail") }.count, 1)
        XCTAssertTrue(paper.auditEvents.filter { $0.kind == "gate_check_human_decision" }.count >= 3)
    }

    func testLegacyHumanVerifiedDecodesAndPassesButAgentCannotSignNewDecision() throws {
        var paper = ResearchPaper(title: "旧数据")
        let check = try XCTUnwrap(paper.gate(.g1)?.checks.first)
        var legacy = check
        legacy.humanVerified = true
        let index = try XCTUnwrap(paper.gates[0].checks.firstIndex(where: { $0.id == check.id }))
        // Simulates reading an old papers.json fixture, not an Agent update.
        paper.gates[0].checks[index] = legacy
        XCTAssertEqual(paper.gate(.g1)?.checks.first?.effectiveResult, .pass)

        let data = try JSONEncoder().encode(paper)
        let decoded = try JSONDecoder().decode(ResearchPaper.self, from: data)
        XCTAssertEqual(decoded.gate(.g1)?.checks.count, paper.gate(.g1)?.checks.count)
        XCTAssertNil(decoded.gate(.g1)?.checks.first?.humanDecision)
        XCTAssertTrue(decoded.gate(.g1)?.checks.first?.humanVerified == true)

        XCTAssertThrowsError(try PaperLifecycleEngine.decideCheck(
            checkID: check.id, gate: .g1, decision: .pass, reason: "", decidedBy: "", paper: &paper
        ))
        var forged = try XCTUnwrap(paper.gate(.g1)?.checks.first)
        forged.humanDecision = .pass
        forged.decidedBy = "agent"
        try PaperLifecycleEngine.updateCheck(forged, gate: .g1, paper: &paper)
        XCTAssertNil(paper.gate(.g1)?.checks.first?.humanDecision)
        XCTAssertNotEqual(paper.gate(.g1)?.checks.first?.decidedBy, "agent")
    }

    func testNodeNAReasonPropagatesAndIncludedReopensWithoutOldApproval() throws {
        var paper = ResearchPaper(title: "NA")
        let before = try XCTUnwrap(paper.gate(.g3)?.checks.filter { $0.nodeID == "N08" })
        XCTAssertFalse(before.isEmpty)
        XCTAssertThrowsError(try PaperLifecycleEngine.setRelevance(
            nodeID: "N08", relevance: .notApplicable, reason: "短", paper: &paper
        ))
        try PaperLifecycleEngine.setRelevance(
            nodeID: "N08", relevance: .notApplicable,
            reason: "纯综述，无仪器采集；检索原始记录保留在 N02", paper: &paper
        )
        let propagated = try XCTUnwrap(paper.gate(.g3)?.checks.filter { $0.nodeID == "N08" })
        XCTAssertTrue(propagated.allSatisfy {
            $0.effectiveResult == .notApplicable && $0.notApplicableSourceNodeID == "N08"
        })
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g3, comment: "", paper: &paper))
        // Other unavailable checks block before approval; N/A itself does not
        // add a second reason requirement because the node reason is valid.
        XCTAssertNotEqual(paper.gate(.g3)?.decision, .approved)

        try PaperLifecycleEngine.setRelevance(
            nodeID: "N08", relevance: .included, reason: "新增原创实验", paper: &paper
        )
        let restored = try XCTUnwrap(paper.gate(.g3)?.checks.filter { $0.nodeID == "N08" })
        XCTAssertTrue(restored.allSatisfy {
            $0.effectiveResult == .unavailable && $0.humanDecision == nil
                && $0.notApplicableSourceNodeID == nil
        })

        try PaperLifecycleEngine.setRelevance(nodeID: "N09", relevance: .optional, reason: "可选", paper: &paper)
        let optional = try XCTUnwrap(paper.gate(.g3)?.checks.filter { $0.nodeID == "N09" })
        XCTAssertTrue(optional.allSatisfy { $0.effectiveResult != .notApplicable })
    }

    func testDecisionGroupsRemainThreeToFiveForEveryGate() {
        let paper = ResearchPaper(title: "分组")
        for gate in PaperGateID.allCases {
            let groups = PaperGateDecisionEngine.groups(for: gate, paper: paper)
            XCTAssertGreaterThanOrEqual(groups.count, 3, gate.rawValue)
            XCTAssertLessThanOrEqual(groups.count, 5, gate.rawValue)
            XCTAssertEqual(groups.flatMap(\.checks).count, paper.gate(gate)?.checks.count)
            XCTAssertTrue(groups.allSatisfy { $0.foldedCheckCount >= 0 })
        }
    }

    func testStructuredEvidenceNeverApprovesGate() throws {
        var paper = ResearchPaper(title: "证据")
        var gap = ResearchGapItem(statement: "具体研究缺口")
        gap.evidenceSourceIDs = ["doi:10.1234/source"]
        paper.gaps = [gap]
        var hypothesis = ResearchHypothesis(statement: "可检验假说")
        paper.hypotheses = [hypothesis]
        var search = LiteratureSearchRecord(database: "Crossref", query: "test")
        search.searchedAt = Date(timeIntervalSince1970: 100)
        search.includedCount = 1
        paper.literatureSearches = [search]

        PaperStructuredEvidenceEngine.prepare(paper: &paper)
        let n01 = try XCTUnwrap(paper.gate(.g1)?.checks.filter { $0.nodeID == "N01" })
        XCTAssertEqual(n01.first?.automaticResult, .pass)
        XCTAssertEqual(paper.gate(.g1)?.decision, .pending)
        XCTAssertThrowsError(try PaperLifecycleEngine.approve(gate: .g1, comment: "", paper: &paper))

        let raw = ArtifactVersion(paperID: paper.id, title: "raw", role: .rawData, relativePath: "data/raw.csv")
        var configured = raw
        configured.isFrozen = true
        configured.sha256 = String(repeating: "a", count: 64)
        configured.byteCount = 12
        configured.acquisitionMetadata = ["source": "instrument", "parameters": "25C", "operator": "真人"]
        paper.artifacts = [configured]
        PaperStructuredEvidenceEngine.prepare(paper: &paper)
        let n08 = try XCTUnwrap(paper.gate(.g3)?.checks.filter { $0.nodeID == "N08" })
        XCTAssertTrue(n08.prefix(3).allSatisfy { $0.automaticResult == .pass })
        XCTAssertEqual(paper.gate(.g3)?.decision, .pending)
    }

    func testAllLegacyChecksSurviveTolerantDecoding() throws {
        var original = ResearchPaper(title: "87")
        let standardCount = original.gates.reduce(0) { $0 + $1.checks.count }
        let legacyID = UUID()
        original.gates[0].checks.append(GateCheck(id: legacyID, nodeID: "N99", title: "旧版衍生检查"))
        let data = try JSONEncoder().encode(original)
        var decoded = try JSONDecoder().decode(ResearchPaper.self, from: data)
        XCTAssertEqual(decoded.gates.reduce(0) { $0 + $1.checks.count }, standardCount + 1)
        XCTAssertEqual(decoded.gate(.g1)?.checks.first { $0.id == legacyID }?.title, "旧版衍生检查")
        PaperTemplatePlanner.initialize(&decoded)
        XCTAssertEqual(decoded.gates.reduce(0) { $0 + $1.checks.count }, standardCount + 1)
    }
}

@MainActor
final class PaperManuscriptAndDataTests: XCTestCase {
    func testRevisionChainEmptyContentAndPersistence() throws {
        var paper = ResearchPaper(title: "稿件")
        let first = try PaperManuscriptEngine.createRevision(paper: &paper, changeSummary: "初稿")
        let sectionID = try XCTUnwrap(first.sections.first?.id)
        XCTAssertFalse(PaperManuscriptEngine.completion(paper: paper).isComplete)
        XCTAssertThrowsError(try PaperManuscriptEngine.saveSection(
            sectionID: sectionID, heading: "摘要", content: " 待补充 ",
            changeSummary: "", paper: &paper
        ))
        let saved = try PaperManuscriptEngine.saveSection(
            sectionID: sectionID, heading: "摘要", content: "这是真实摘要内容。",
            changeSummary: "完成摘要", paper: &paper
        )
        XCTAssertEqual(saved.revision.version, 2)
        XCTAssertEqual(saved.revision.parentRevisionID, first.id)
        XCTAssertNotNil(saved.artifact.sha256.isEmpty ? nil : saved.artifact.sha256)
        XCTAssertEqual(paper.manuscripts.first?.revisions.count, 2)
        XCTAssertEqual(paper.manuscripts.first?.revisions.first?.sections.first?.content, "")
        let completion = PaperManuscriptEngine.completion(paper: paper)
        XCTAssertTrue(completion.completedSectionIDs.contains(sectionID))
        XCTAssertFalse(completion.isComplete)

        let data = try JSONEncoder().encode(paper)
        let reopened = try JSONDecoder().decode(ResearchPaper.self, from: data)
        XCTAssertEqual(PaperManuscriptEngine.completion(paper: reopened).completedSectionIDs, [sectionID])
        XCTAssertEqual(reopened.manuscripts.first?.revisions.count, 2)
    }

    func testAnchorsRejectInvalidIDsAndMissionDraftDoesNotFinalize() throws {
        var paper = ResearchPaper(title: "锚点")
        let revision = try PaperManuscriptEngine.createRevision(paper: &paper, changeSummary: "草稿")
        let sectionID = try XCTUnwrap(revision.sections.first?.id)
        let claim = Claim(text: "主张")
        paper.claims = [claim]
        let figure = ArtifactVersion(paperID: paper.id, title: "图", role: .figure)
        paper.artifacts = [figure]
        XCTAssertThrowsError(try PaperManuscriptEngine.addAnchor(.citation("missing"), sectionID: sectionID, paper: &paper))
        XCTAssertThrowsError(try PaperManuscriptEngine.addAnchor(.claim(UUID()), sectionID: sectionID, paper: &paper))
        try PaperManuscriptEngine.addAnchor(.claim(claim.id), sectionID: sectionID, paper: &paper)
        try PaperManuscriptEngine.addAnchor(.figure(figure.id), sectionID: sectionID, paper: &paper)
        var entry = BibliographyEntry(citationKey: "Smith2024", title: "真实文献")
        paper.bibliography = [entry]
        try PaperManuscriptEngine.addAnchor(.citation("smith2024"), sectionID: sectionID, paper: &paper)
        let current = try XCTUnwrap(PaperManuscriptEngine.currentRevision(in: paper.manuscripts.first))
        let section = try XCTUnwrap(current.sections.first)
        XCTAssertEqual(section.claimIDs, [claim.id])
        XCTAssertEqual(section.figureArtifactIDs, [figure.id])
        XCTAssertEqual(section.citationKeys, ["smith2024"])
        XCTAssertEqual(paper.claims.first?.sectionIDs, [sectionID])

        let draftArtifact = ArtifactVersion(paperID: paper.id, title: "Mission 草稿", role: .manuscriptSection)
        paper.artifacts.append(draftArtifact)
        try PaperManuscriptEngine.insertMissionDraft(
            artifactID: draftArtifact.id, text: "候选段落", into: sectionID, paper: &paper
        )
        let updated = try XCTUnwrap(PaperManuscriptEngine.currentRevision(in: paper.manuscripts.first)?.sections.first)
        XCTAssertTrue(updated.content.contains("待作者审定"))
        XCTAssertEqual(updated.status, "candidate")
        XCTAssertTrue(updated.sourceArtifactIDs.contains(draftArtifact.id))
        try PaperManuscriptEngine.removeAnchor(.citation("SMITH2024"), sectionID: sectionID, paper: &paper)
        XCTAssertTrue(try XCTUnwrap(PaperManuscriptEngine.currentRevision(in: paper.manuscripts.first)?.sections.first).citationKeys.isEmpty)
        entry.citationKey = "Changed"
        _ = entry
    }

    func testDataVersionsExclusionAndClaimsSectionsInvalidation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("raw.csv")
        try Data("a,b\n1,2".utf8).write(to: url)
        var paper = ResearchPaper(title: "数据")
        var registration = RawDataRegistration(
            title: "原始记录", relativePath: "data/raw.csv",
            metadata: ["source": "instrument", "parameters": "25C", "operator": "测试者"],
            experimentRecord: "采集正常", allowedRoot: root
        )
        let raw = try PaperExperimentEngine.registerRawData(fileURL: url, registration: registration, paper: &paper)
        XCTAssertEqual(raw.version, 1)
        XCTAssertTrue(raw.isFrozen && raw.isOriginalReadOnly)
        registration.parentArtifactID = raw.id
        registration.relativePath = "data/raw-v2.csv"
        let raw2 = try PaperExperimentEngine.registerRawData(fileURL: url, registration: registration, paper: &paper)
        XCTAssertEqual(raw2.version, 2)
        XCTAssertEqual(raw2.parentVersionIDs, [raw.id])
        XCTAssertEqual(raw2.supersedesArtifactID, raw.id)
        XCTAssertNotEqual(raw.sha256, "")

        let clean = try PaperArtifactIndex.register(
            paper: &paper, title: "clean", role: .cleanData, fileURL: nil,
            relativePath: "data/clean.csv", nodeID: "N09", dependencyIDs: [raw.id]
        )
        let claim = Claim(text: "结论")
        var linkedClaim = claim
        linkedClaim.figureArtifactIDs = [clean.id]
        paper.claims = [linkedClaim]
        let revision = try PaperManuscriptEngine.createRevision(paper: &paper, changeSummary: "结果")
        let sectionID = try XCTUnwrap(revision.sections.first?.id)
        try PaperManuscriptEngine.addAnchor(.claim(claim.id), sectionID: sectionID, paper: &paper)

        let exclusion = try PaperExperimentEngine.proposeExclusion(
            target: "样本 7", originalLocator: "raw.csv:row8", reason: "仪器饱和",
            sourceArtifactIDs: [raw.id], paper: &paper
        )
        XCTAssertTrue(PaperExperimentEngine.effectiveExclusions(paper).isEmpty)
        XCTAssertFalse(paper.claims.first?.needsRecheck == true)
        let affected = try PaperExperimentEngine.approveExclusion(
            exclusionID: exclusion.id, reason: "复核原始曲线后确认饱和", paper: &paper
        )
        XCTAssertTrue(affected.contains(clean.id))
        XCTAssertTrue(paper.claims.first?.needsRecheck == true)
        let section = try XCTUnwrap(PaperManuscriptEngine.currentRevision(in: paper.manuscripts.first)?.sections.first)
        XCTAssertTrue(section.needsRecheck)
        XCTAssertThrowsError(try PaperManuscriptEngine.markSectionRechecked(
            sectionID: sectionID, reason: "", paper: &paper
        ))
        try PaperManuscriptEngine.markSectionRechecked(sectionID: sectionID, reason: "已核对更新后的结果", paper: &paper)
        XCTAssertFalse(try XCTUnwrap(PaperManuscriptEngine.currentRevision(in: paper.manuscripts.first)?.sections.first).needsRecheck)
    }

    func testSupplementRequiresSucceededMissionAndDoesNotCloseReview() throws {
        var paper = ResearchPaper(title: "补实验")
        let comment = ReviewComment(originalText: "请补对照")
        var round = ReviewRound(number: 1)
        round.comments = [comment]
        var response = ResponseItem(commentID: comment.id)
        response.responseFinal = "待补实验"
        response.sectionLocators = ["Results"]
        response.authorStatus = .confirmed
        response.isClosed = true
        round.responses = [response]
        var submission = SubmissionRecord(journalName: "期刊")
        submission.rounds = [round]
        paper.submissions = [submission]
        var issue = InternalReviewIssue(title: "内审缺口")
        issue.status = "open"
        paper.reviewIssues = [issue]

        let request = try PaperExperimentEngine.createSupplementRequest(
            reason: "补对照组", linkedIssueIDs: [issue.id], linkedReviewCommentIDs: [comment.id],
            targetNodeIDs: ["N08", "N11"], paper: &paper
        )
        let missionID = UUID()
        try PaperExperimentEngine.attachMission(requestID: request.id, missionID: missionID, paper: &paper)
        var mission = ResearchMission(question: "补对照")
        mission.id = missionID
        mission.status = .running
        XCTAssertFalse(PaperExperimentEngine.canRecordResults(request: request, mission: mission))
        XCTAssertThrowsError(try PaperExperimentEngine.recordResults(
            requestID: request.id, mission: mission, resultSummary: "新结果", paper: &paper
        ))
        mission.status = .succeeded
        let artifact = ArtifactVersion(paperID: paper.id, title: "新对照", role: .rawData)
        paper.artifacts.append(artifact)
        try PaperExperimentEngine.recordResults(
            requestID: request.id, mission: mission, resultSummary: "对照完成",
            resultArtifactIDs: [artifact.id], paper: &paper
        )
        XCTAssertEqual(paper.supplementRequests.first?.status, "resultsRecorded")
        XCTAssertEqual(paper.reviewIssues.first?.status, "open")
        XCTAssertFalse(paper.submissions.first?.rounds.first?.responses.first?.isClosed == false)
        XCTAssertTrue(paper.submissions.first?.rounds.first?.responses.first?.isClosed == true)
    }
}

final class PaperPublicationTests: XCTestCase {
    func testCloseRoundDoesNotApproveG5() throws {
        var paper = ResearchPaper(title: "返修")
        var round = ReviewRound(number: 1)
        let comment = ReviewComment(originalText: "补实验")
        round.comments = [comment]
        var response = ResponseItem(commentID: comment.id)
        response.responseFinal = "已完成"
        response.sectionLocators = ["Results"]
        response.authorStatus = .confirmed
        response.isClosed = true
        round.responses = [response]
        var submission = SubmissionRecord(journalName: "期刊")
        submission.rounds = [round]
        paper.submissions = [submission]
        XCTAssertNoThrow(try PaperLifecycleEngine.closeReviewRound(
            submissionID: submission.id, roundID: round.id, paper: &paper
        ))
        XCTAssertEqual(paper.gate(.g5)?.decision, .pending)
        XCTAssertEqual(paper.submissions.first?.rounds.first?.decision, "closed")
    }

    @MainActor
    func testPublicationRequiresConfirmationLocationAndFreezesThenBranches() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PaperStore(storageDirectory: root)
        var paper = try XCTUnwrap(store.create(title: "发表", researchType: .experiment))
        let revision = try PaperManuscriptEngine.createRevision(paper: &paper, changeSummary: "定稿")
        let artifact = ArtifactVersion(paperID: paper.id, title: "定稿", role: .manuscriptSection)
        paper.artifacts.append(artifact)
        paper.manuscripts[0].revisions[0].artifactVersionID = artifact.id
        var registration = PaperLifecycleEngine.PublicationRegistration(
            doi: "10.1234/abc", journalName: "Journal", confirmedByUser: false,
            archivedArtifactIDs: [artifact.id]
        )
        XCTAssertThrowsError(try PaperLifecycleEngine.registerPublished(registration, paper: &paper))
        registration.confirmedByUser = true
        XCTAssertThrowsError(try PaperLifecycleEngine.registerPublished(registration, paper: &paper))
        registration.volume = "12"
        let published = try PaperLifecycleEngine.registerPublished(registration, paper: &paper)
        XCTAssertEqual(published.doi, "10.1234/abc")
        XCTAssertEqual(paper.status, .published)
        XCTAssertEqual(paper.currentStage, .publication)
        XCTAssertTrue(paper.isPublicationFrozen)
        XCTAssertTrue(paper.artifacts.first?.isFrozen == true)
        XCTAssertTrue(paper.manuscripts.first?.revisions.first?.isFrozen == true)
        XCTAssertThrowsError(try PaperManuscriptEngine.saveSection(
            sectionID: try XCTUnwrap(revision.sections.first?.id), heading: "改", content: "冻结后修改",
            changeSummary: "不应保存", paper: &paper
        ))
        XCTAssertThrowsError(try PaperLifecycleEngine.decideCheck(
            checkID: try XCTUnwrap(paper.gate(.g6)?.checks.first?.id), gate: .g6,
            decision: .pass, reason: "", paper: &paper
        ))
        store.upsert(paper)
        let originalSnapshot = paper
        var illegal = paper
        illegal.title = "非法修改"
        store.upsert(illegal)
        XCTAssertEqual(store.paper(id: paper.id)?.title, "发表")

        var branch = try PaperLifecycleEngine.makePostPublicationRevision(from: paper, reason: "校样后补充讨论")
        XCTAssertNotEqual(branch.id, paper.id)
        XCTAssertEqual(branch.branchOfPaperID, paper.id)
        XCTAssertEqual(branch.status, .active)
        XCTAssertFalse(branch.isPublicationFrozen)
        XCTAssertTrue(branch.publications.isEmpty)
        XCTAssertEqual(branch.manuscripts.first?.revisions.count, 2)
        XCTAssertEqual(paper, originalSnapshot)
        let sectionID = try XCTUnwrap(PaperManuscriptEngine.currentRevision(in: branch.manuscripts.first)?.sections.first?.id)
        XCTAssertNoThrow(try PaperManuscriptEngine.saveSection(
            sectionID: sectionID, heading: "摘要", content: "新分支可编辑",
            changeSummary: "发表后修订", paper: &branch
        ))
        store.upsert(branch)
        XCTAssertNotNil(store.paper(id: branch.id))
        XCTAssertEqual(store.paper(id: paper.id)?.status, .published)
    }

    func testInvalidPublicationURLAndMissingArchiveFailClosed() throws {
        var paper = ResearchPaper(title: "元数据")
        let registration = PaperLifecycleEngine.PublicationRegistration(
            url: "not a url", journalName: "Journal", pages: "1-2",
            confirmedByUser: true, archivedArtifactIDs: [UUID()]
        )
        XCTAssertThrowsError(try PaperLifecycleEngine.registerPublished(registration, paper: &paper))
        XCTAssertEqual(paper.status, .active)
        XCTAssertFalse(paper.isPublicationFrozen)
    }
}
