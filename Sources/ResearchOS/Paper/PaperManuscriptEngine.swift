import Foundation

enum PaperManuscriptError: LocalizedError, Equatable {
    case missingManuscript
    case missingSection
    case missingClaim(UUID)
    case missingCitation(String)
    case missingFigure(UUID)
    case invalidAnchor
    case emptyChangeSummary
    case revisionFrozen
    case needsRecheckReasonRequired
    case noCurrentRevision

    var errorDescription: String? {
        switch self {
        case .missingManuscript: "尚未建立可编辑稿件。"
        case .missingSection: "找不到指定章节，或它不属于当前稿件修订。"
        case .missingClaim(let id): "Claim 不存在：\(id.uuidString)"
        case .missingCitation(let key): "引文键不在文献库中：\(key)"
        case .missingFigure(let id): "图表 Artifact 不存在：\(id.uuidString)"
        case .invalidAnchor: "锚点类型或目标无效，未保存悬空关联。"
        case .emptyChangeSummary: "保存修订必须填写变更摘要。"
        case .revisionFrozen: "该稿件修订已冻结；请新建修订，不能覆盖历史版本。"
        case .needsRecheckReasonRequired: "清除待复核状态必须记录复核理由和复核人。"
        case .noCurrentRevision: "稿件没有当前修订。"
        }
    }
}

struct ManuscriptCompletion: Equatable {
    let revisionID: UUID?
    let totalSections: Int
    let completedSectionIDs: Set<UUID>
    let incompleteSectionIDs: Set<UUID>

    var isComplete: Bool {
        totalSections > 0 && incompleteSectionIDs.isEmpty
    }

    var completedCount: Int { completedSectionIDs.count }
}

struct ManuscriptDraftInsertion: Equatable {
    var sectionID: UUID
    var text: String
    var sourceArtifactID: UUID
    var citationKeys: [String]
}

enum PaperManuscriptEngine {
    static let placeholderLines: Set<String> = [
        "", "待补充", "待填写", "待补", "待完善", "占位", "模板占位", "请在此填写",
        "请输入正文", "todo", "tbd", "placeholder", "lorem ipsum"
    ]

    static func ensureManuscript(paper: inout ResearchPaper, title: String? = nil) -> Int {
        if let index = paper.manuscripts.firstIndex(where: { $0.id == paper.manuscripts.first?.id }) {
            return index
        }
        var manuscript = Manuscript(title: title ?? paper.title)
        paper.manuscripts.append(manuscript)
        return paper.manuscripts.count - 1
    }

    @discardableResult
    static func createRevision(
        paper: inout ResearchPaper,
        changeSummary: String,
        createdBy: String = "本地用户",
        createdAt: Date = Date()
    ) throws -> ManuscriptRevision {
        try PaperLifecycleEngine.ensureMutable(paper)
        let summary = changeSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { throw PaperManuscriptError.emptyChangeSummary }
        if paper.manuscripts.isEmpty {
            paper.manuscripts.append(Manuscript(title: paper.title))
        }
        let manuscriptIndex = 0
        let previous = currentRevision(in: paper.manuscripts[manuscriptIndex])
        var revision = ManuscriptRevision(version: (paper.manuscripts[manuscriptIndex].revisions.map(\.version).max() ?? 0) + 1)
        revision.parentRevisionID = previous?.id
        revision.changeSummary = summary
        revision.createdBy = createdBy
        revision.createdAt = createdAt
        revision.sections = previous?.sections ?? defaultSections()
        paper.manuscripts[manuscriptIndex].revisions.append(revision)
        paper.manuscripts[manuscriptIndex].currentRevisionID = revision.id
        paper.updatedAt = createdAt
        paper.auditEvents.append(PaperAuditEvent(
            kind: "manuscript_revision_created",
            title: "保存稿件 v\(revision.version)",
            detail: summary
        ))
        return revision
    }

    /// Every explicit save creates an immutable-by-parent new revision and a
    /// candidate ArtifactVersion. Old revisions remain untouched.
    @MainActor
    @discardableResult
    static func saveSection(
        sectionID: UUID,
        heading: String,
        content: String,
        changeSummary: String,
        createdBy: String = "本地用户",
        fileURL: URL? = nil,
        paper: inout ResearchPaper
    ) throws -> (revision: ManuscriptRevision, artifact: ArtifactVersion) {
        try PaperLifecycleEngine.ensureMutable(paper)
        let summary = changeSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { throw PaperManuscriptError.emptyChangeSummary }
        if let manuscript = paper.manuscripts.first {
            let current = currentRevision(in: manuscript)
            guard current?.sections.contains(where: { $0.id == sectionID }) == true else {
                throw PaperManuscriptError.missingSection
            }
        }
        let revision = try createRevision(paper: &paper, changeSummary: summary, createdBy: createdBy)
        let revisionIndex = try currentRevisionIndex(paper: paper)
        guard let sectionIndex = paper.manuscripts[0].revisions[revisionIndex].sections.firstIndex(where: { $0.id == sectionID }) else {
            throw PaperManuscriptError.missingSection
        }
        paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].heading = heading
        paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].content = content
        paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].status = "candidate"
        paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].updatedAt = Date()
        let saved = paper.manuscripts[0].revisions[revisionIndex]
        let markdown = renderMarkdown(saved)
        let relative = "manuscript/revision-v\(saved.version).md"
        var artifact = try PaperArtifactIndex.register(
            paper: &paper,
            title: "稿件 v\(saved.version) · \(saved.changeSummary)",
            role: .manuscriptSection,
            fileURL: fileURL,
            relativePath: relative,
            nodeID: "N14",
            createdBy: "human"
        )
        if fileURL == nil {
            artifact.sha256 = PaperArtifactIndex.sha256(data: Data(markdown.utf8))
            artifact.byteCount = markdown.utf8.count
            if let index = paper.artifacts.firstIndex(where: { $0.id == artifact.id }) {
                paper.artifacts[index] = artifact
            }
        }
        artifact.dependencyIDs = saved.parentRevisionID.flatMap { parentID in
            paper.manuscripts[0].revisions.first(where: { $0.id == parentID })?.artifactVersionID.map { [$0] }
        } ?? []
        if let index = paper.artifacts.firstIndex(where: { $0.id == artifact.id }) {
            paper.artifacts[index] = artifact
        }
        paper.manuscripts[0].revisions[revisionIndex].artifactVersionID = artifact.id
        if let submissionIndex = paper.submissions.firstIndex(where: { $0.manuscriptRevisionID == saved.parentRevisionID }) {
            paper.submissions[submissionIndex].manuscriptRevisionID = saved.id
        }
        return (paper.manuscripts[0].revisions[revisionIndex], artifact)
    }

    static func createBlankRevisionIfNeeded(paper: inout ResearchPaper) throws -> ManuscriptRevision {
        if let current = currentRevision(in: paper.manuscripts.first) { return current }
        return try createRevision(paper: &paper, changeSummary: "建立可编辑稿件草稿", createdBy: "本地用户")
    }

    static func currentRevision(in manuscript: Manuscript?) -> ManuscriptRevision? {
        guard let manuscript else { return nil }
        if let id = manuscript.currentRevisionID,
           let revision = manuscript.revisions.first(where: { $0.id == id }) { return revision }
        return manuscript.revisions.max(by: { $0.version < $1.version })
    }

    static func currentRevisionIndex(paper: ResearchPaper) throws -> Int {
        guard let manuscript = paper.manuscripts.first,
              let currentID = manuscript.currentRevisionID ?? currentRevision(in: manuscript)?.id,
              let index = manuscript.revisions.firstIndex(where: { $0.id == currentID }) else {
            throw PaperManuscriptError.noCurrentRevision
        }
        return index
    }

    static func sectionHasSubstantiveContent(_ section: ManuscriptSection) -> Bool {
        let trimmed = section.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = trimmed.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "：", with: ":")
        if placeholderLines.contains(normalized) { return false }
        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return false }
        let substantive = lines.filter { line in
            let compact = line.trimmingCharacters(in: CharacterSet(charactersIn: "-*# >`"))
                .lowercased().replacingOccurrences(of: " ", with: "")
            if placeholderLines.contains(compact) { return false }
            if compact.hasPrefix("请在此") || compact.hasPrefix("请填写") || compact.hasPrefix("在此输入") { return false }
            if compact.hasPrefix("{{") && compact.hasSuffix("}}") { return false }
            if compact.hasPrefix("<") && compact.hasSuffix(">") && compact.count < 80 { return false }
            return true
        }
        return !substantive.isEmpty
    }

    static func completion(paper: ResearchPaper) -> ManuscriptCompletion {
        guard let revision = currentRevision(in: paper.manuscripts.first) else {
            return ManuscriptCompletion(revisionID: nil, totalSections: 0, completedSectionIDs: [], incompleteSectionIDs: [])
        }
        var complete = Set<UUID>()
        var incomplete = Set<UUID>()
        for section in revision.sections {
            if sectionHasSubstantiveContent(section) { complete.insert(section.id) } else { incomplete.insert(section.id) }
        }
        return ManuscriptCompletion(
            revisionID: revision.id,
            totalSections: revision.sections.count,
            completedSectionIDs: complete,
            incompleteSectionIDs: incomplete
        )
    }

    // MARK: Anchors

    enum AnchorKind {
        case claim(UUID)
        case citation(String)
        case figure(UUID)
        case sourceArtifact(UUID)
    }

    static func addAnchor(
        _ kind: AnchorKind,
        sectionID: UUID,
        paper: inout ResearchPaper
    ) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        let revisionIndex = try currentRevisionIndex(paper: paper)
        guard let sectionIndex = paper.manuscripts[0].revisions[revisionIndex].sections.firstIndex(where: { $0.id == sectionID }) else {
            throw PaperManuscriptError.missingSection
        }
        switch kind {
        case .claim(let id):
            guard paper.claims.contains(where: { $0.id == id }) else { throw PaperManuscriptError.missingClaim(id) }
            if !paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].claimIDs.contains(id) {
                paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].claimIDs.append(id)
            }
            if let claimIndex = paper.claims.firstIndex(where: { $0.id == id }),
               !paper.claims[claimIndex].sectionIDs.contains(sectionID) {
                paper.claims[claimIndex].sectionIDs.append(sectionID)
            }
        case .citation(let rawKey):
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty,
                  paper.bibliography.contains(where: {
                      $0.citationKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key.lowercased()
                  }) else { throw PaperManuscriptError.missingCitation(key) }
            if !paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].citationKeys.contains(key) {
                paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].citationKeys.append(key)
            }
        case .figure(let id):
            guard let artifact = paper.artifacts.first(where: { $0.id == id }),
                  artifact.role == .figure || artifact.role == .analysis else {
                throw PaperManuscriptError.missingFigure(id)
            }
            if !paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].figureArtifactIDs.contains(id) {
                paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].figureArtifactIDs.append(id)
            }
        case .sourceArtifact(let id):
            guard paper.artifacts.contains(where: { $0.id == id }) else { throw PaperManuscriptError.missingFigure(id) }
            if !paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].sourceArtifactIDs.contains(id) {
                paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].sourceArtifactIDs.append(id)
            }
        }
        touchCurrentSection(&paper, revisionIndex: revisionIndex, sectionIndex: sectionIndex)
    }

    static func removeAnchor(_ kind: AnchorKind, sectionID: UUID, paper: inout ResearchPaper) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        let revisionIndex = try currentRevisionIndex(paper: paper)
        guard let sectionIndex = paper.manuscripts[0].revisions[revisionIndex].sections.firstIndex(where: { $0.id == sectionID }) else {
            throw PaperManuscriptError.missingSection
        }
        switch kind {
        case .claim(let id):
            paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].claimIDs.removeAll { $0 == id }
            if let claimIndex = paper.claims.firstIndex(where: { $0.id == id }) {
                paper.claims[claimIndex].sectionIDs.removeAll { $0 == sectionID }
            }
        case .citation(let key):
            paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].citationKeys.removeAll {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    == key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        case .figure(let id):
            paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].figureArtifactIDs.removeAll { $0 == id }
        case .sourceArtifact(let id):
            paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].sourceArtifactIDs.removeAll { $0 == id }
        }
        touchCurrentSection(&paper, revisionIndex: revisionIndex, sectionIndex: sectionIndex)
    }

    /// Mission text is inserted as a traceable draft. It never changes the
    /// section to approved/final and never clears a recheck requirement.
    static func insertMissionDraft(
        artifactID: UUID,
        text: String,
        into sectionID: UUID,
        paper: inout ResearchPaper
    ) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        guard let artifact = paper.artifacts.first(where: { $0.id == artifactID }) else {
            throw PaperManuscriptError.missingFigure(artifactID)
        }
        let revisionIndex = try currentRevisionIndex(paper: paper)
        guard let sectionIndex = paper.manuscripts[0].revisions[revisionIndex].sections.firstIndex(where: { $0.id == sectionID }) else {
            throw PaperManuscriptError.missingSection
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var content = paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].content
            if !content.isEmpty { content += "\n\n" }
            content += "> 草稿来源：\(artifact.title) v\(artifact.version)（待作者审定）\n\n\(trimmed)"
            paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].content = content
        }
        try addAnchor(.sourceArtifact(artifactID), sectionID: sectionID, paper: &paper)
        paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].status = "candidate"
        paper.auditEvents.append(PaperAuditEvent(
            kind: "mission_draft_inserted",
            title: "插入 Mission 草稿引用，未自动定稿",
            nodeID: "N14",
            artifactIDs: [artifactID]
        ))
    }

    static func markSectionRechecked(
        sectionID: UUID,
        reason: String,
        reviewedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !reviewedBy.isEmpty else { throw PaperManuscriptError.needsRecheckReasonRequired }
        let revisionIndex = try currentRevisionIndex(paper: paper)
        guard let index = paper.manuscripts[0].revisions[revisionIndex].sections.firstIndex(where: { $0.id == sectionID }) else {
            throw PaperManuscriptError.missingSection
        }
        paper.manuscripts[0].revisions[revisionIndex].sections[index].needsRecheck = false
        paper.manuscripts[0].revisions[revisionIndex].sections[index].recheckReason = ""
        paper.manuscripts[0].revisions[revisionIndex].sections[index].recheckedAt = Date()
        paper.manuscripts[0].revisions[revisionIndex].sections[index].recheckedBy = reviewedBy
        paper.auditEvents.append(PaperAuditEvent(
            kind: "manuscript_section_rechecked",
            title: "人工复核章节：\(paper.manuscripts[0].revisions[revisionIndex].sections[index].heading)",
            detail: trimmed,
            artifactIDs: []
        ))
    }

    static func markClaimRechecked(
        claimID: UUID,
        reason: String,
        reviewedBy: String = "本地用户",
        paper: inout ResearchPaper
    ) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !reviewedBy.isEmpty else { throw PaperManuscriptError.needsRecheckReasonRequired }
        guard let index = paper.claims.firstIndex(where: { $0.id == claimID }) else {
            throw PaperManuscriptError.missingClaim(claimID)
        }
        paper.claims[index].needsRecheck = false
        paper.auditEvents.append(PaperAuditEvent(
            kind: "claim_rechecked", title: "人工复核 Claim", detail: "\(trimmed)；核验人：\(reviewedBy)"
        ))
    }

    static func freezeCurrentRevision(paper: inout ResearchPaper, artifactIDs: inout [UUID]) throws {
        try PaperLifecycleEngine.ensureMutable(paper)
        let index = try currentRevisionIndex(paper: paper)
        paper.manuscripts[0].revisions[index].isFrozen = true
        if let artifactID = paper.manuscripts[0].revisions[index].artifactVersionID {
            if let artifactIndex = paper.artifacts.firstIndex(where: { $0.id == artifactID }) {
                paper.artifacts[artifactIndex].isFrozen = true
                paper.artifacts[artifactIndex].status = .approved
            }
            artifactIDs.append(artifactID)
        }
    }

    static func renderMarkdown(_ revision: ManuscriptRevision) -> String {
        revision.sections.sorted { $0.ordinal < $1.ordinal }.map { section in
            let heading = section.heading.isEmpty ? section.kind.rawValue : section.heading
            var text = "# \(heading)\n\n\(section.content)\n"
            var anchors: [String] = []
            if !section.citationKeys.isEmpty { anchors.append("引文：\(section.citationKeys.joined(separator: ", "))") }
            if !section.figureArtifactIDs.isEmpty { anchors.append("图表版本：\(section.figureArtifactIDs.map(\.uuidString).joined(separator: ", "))") }
            if !section.claimIDs.isEmpty { anchors.append("Claim：\(section.claimIDs.map(\.uuidString).joined(separator: ", "))") }
            if !section.sourceArtifactIDs.isEmpty { anchors.append("来源：\(section.sourceArtifactIDs.map(\.uuidString).joined(separator: ", "))") }
            if !anchors.isEmpty { text += "\n<!-- anchors\n\(anchors.joined(separator: "\n"))\n-->\n" }
            return text
        }.joined(separator: "\n")
    }

    static func defaultSections() -> [ManuscriptSection] {
        let kinds: [ManuscriptSectionKind] = [.title, .abstract, .introduction, .methods, .results, .discussion, .conclusion, .references]
        return kinds.enumerated().map { index, kind in
            var section = ManuscriptSection(kind: kind)
            section.ordinal = index
            return section
        }
    }

    private static func touchCurrentSection(_ paper: inout ResearchPaper, revisionIndex: Int, sectionIndex: Int) {
        paper.manuscripts[0].revisions[revisionIndex].sections[sectionIndex].updatedAt = Date()
        paper.updatedAt = Date()
    }
}
