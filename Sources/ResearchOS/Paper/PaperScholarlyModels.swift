import Foundation

// MARK: - Manuscript versions

enum ManuscriptSectionKind: String, Codable, CaseIterable {
    case title, abstract, introduction, methods, results, discussion, conclusion
    case references, supportingInformation, coverLetter, highlights, other
}

struct ManuscriptSection: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var kind: ManuscriptSectionKind = .other
    @PaperDefaulted var heading: String = ""
    @PaperDefaulted var contentArtifactVersionID: UUID?
    @PaperDefaulted var claimIDs: [UUID] = []
    @PaperDefaulted var citationKeys: [String] = []
    @PaperDefaulted var figureArtifactIDs: [UUID] = []
    @PaperDefaulted var content: String = ""
    @PaperDefaulted var status: String = "candidate"
    @PaperDefaulted var ordinal: Int = 0
    @PaperDefaulted var sourceArtifactIDs: [UUID] = []
    @PaperDefaulted var needsRecheck = false
    @PaperDefaulted var recheckReason: String = ""
    @PaperDefaulted var recheckedAt: Date?
    @PaperDefaulted var recheckedBy: String = ""
    @PaperDefaulted var updatedAt: Date = Date()

    init(id: UUID = UUID(), kind: ManuscriptSectionKind, heading: String = "") {
        self.id = id
        self.kind = kind
        self.heading = heading
    }
}

struct ManuscriptRevision: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var version: Int = 1
    @PaperDefaulted var label: String = "draft"
    @PaperDefaulted var parentRevisionID: UUID?
    @PaperDefaulted var artifactVersionID: UUID?
    @PaperDefaulted var changeSummary: String = ""
    @PaperDefaulted var createdAt: Date = Date()
    @PaperDefaulted var createdBy: String = "local user"
    @PaperDefaulted var isFrozen = false
    @PaperDefaulted var sections: [ManuscriptSection] = []

    init(id: UUID = UUID(), version: Int = 1, label: String = "draft") {
        self.id = id
        self.version = version
        self.label = label
    }
}

struct Manuscript: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var currentRevisionID: UUID?
    @PaperDefaulted var createdAt: Date = Date()
    @PaperDefaulted var revisions: [ManuscriptRevision] = []

    init(id: UUID = UUID(), title: String = "") {
        self.id = id
        self.title = title
    }
}

// MARK: - Claims and evidence

enum EvidenceSourceType: String, Codable {
    case literature, dataset, figure, observation, reviewer, other
}

enum EvidenceStance: String, Codable {
    case support, neutral, contradict
}

struct EvidenceLink: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var sourceType: EvidenceSourceType = .literature
    @PaperDefaulted var sourceID: String = ""
    @PaperDefaulted var locator: String = ""
    @PaperDefaulted var stance: EvidenceStance = .neutral
    @PaperDefaulted var verifiedByHuman = false
    @PaperDefaulted var artifactVersionID: UUID?

    init(id: UUID = UUID(), sourceID: String = "", sourceType: EvidenceSourceType = .literature) {
        self.id = id
        self.sourceID = sourceID
        self.sourceType = sourceType
    }
}

struct Claim: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var text: String = ""
    @PaperDefaulted var scope: String = ""
    @PaperDefaulted var status: String = "candidate"
    @PaperDefaulted var sectionIDs: [UUID] = []
    @PaperDefaulted var figureArtifactIDs: [UUID] = []
    @PaperDefaulted var evidenceLinks: [EvidenceLink] = []
    @PaperDefaulted var needsRecheck = false

    init(id: UUID = UUID(), text: String = "") {
        self.id = id
        self.text = text
    }
}

struct BibliographyEntry: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var citationKey: String = ""
    @PaperDefaulted var doi: String = ""
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var authors: [String] = []
    @PaperDefaulted var year: Int?
    @PaperDefaulted var sourceID: String = ""
    @PaperDefaulted var metadataVerified = false
    @PaperDefaulted var citedSectionIDs: [UUID] = []

    init(id: UUID = UUID(), citationKey: String = "", title: String = "") {
        self.id = id
        self.citationKey = citationKey
        self.title = title
    }
}

// MARK: - Submission, review and response

enum SubmissionStatus: String, Codable {
    case preparing, ready, submitted, editorialReview, peerReview
    case revisionRequired, rejected, accepted, withdrawn, published

    static var paperDefault: Self { .preparing }
    var isExternalFact: Bool {
        switch self {
        case .submitted, .editorialReview, .peerReview, .revisionRequired, .rejected, .accepted, .published:
            return true
        case .preparing, .ready, .withdrawn:
            return false
        }
    }
}

extension SubmissionStatus: PaperDefaultProviding {}

struct SubmissionDecision: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var date: Date = Date()
    @PaperDefaulted var kind: String = ""
    @PaperDefaulted var detail: String = ""
    @PaperDefaulted var sourceArtifactID: UUID?
    @PaperDefaulted var userConfirmed = false

    init(id: UUID = UUID(), kind: String = "", userConfirmed: Bool = false) {
        self.id = id
        self.kind = kind
        self.userConfirmed = userConfirmed
    }
}

struct SubmissionRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var journalID: String = ""
    @PaperDefaulted var journalName: String = ""
    @PaperDefaulted var manuscriptRevisionID: UUID?
    @PaperDefaulted var packageArtifactID: UUID?
    @PaperDefaulted var externalManuscriptID: String = ""
    @PaperDefaulted var status: SubmissionStatus = .preparing
    @PaperDefaulted var submittedAt: Date?
    @PaperDefaulted var userConfirmedSubmission = false
    @PaperDefaulted var decisions: [SubmissionDecision] = []
    @PaperDefaulted var rounds: [ReviewRound] = []
    @PaperDefaulted var createdAt: Date = Date()

    init(id: UUID = UUID(), journalName: String = "") {
        self.id = id
        self.journalName = journalName
    }
}

struct ReviewRound: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var number: Int = 1
    @PaperDefaulted var receivedAt: Date?
    @PaperDefaulted var dueAt: Date?
    @PaperDefaulted var decision: String = ""
    @PaperDefaulted var sourceArtifactID: UUID?
    @PaperDefaulted var userConfirmed = false
    @PaperDefaulted var comments: [ReviewComment] = []
    @PaperDefaulted var responses: [ResponseItem] = []

    init(id: UUID = UUID(), number: Int = 1) {
        self.id = id
        self.number = number
    }
}

struct ReviewComment: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var reviewerLabel: String = "Reviewer"
    @PaperDefaulted var originalText: String = ""
    @PaperDefaulted var category: String = "other"
    @PaperDefaulted var severity: String = "major"
    @PaperDefaulted var locationHint: String = ""
    @PaperDefaulted var importedAt: Date = Date()

    init(id: UUID = UUID(), originalText: String = "") {
        self.id = id
        self.originalText = originalText
    }
}

enum ResponseDisposition: String, Codable {
    case agreeAndModify, explainOnly, additionalExperiment, partiallyFulfill, cannotFulfill
}

enum ResponseAuthorStatus: String, Codable {
    case draft, confirmed, cannotFulfillExplained
}

struct ResponseItem: Identifiable, Codable, Equatable {
    var id: UUID
    var commentID: UUID
    @PaperDefaulted var disposition: ResponseDisposition = .agreeAndModify
    @PaperDefaulted var responseDraft: String = ""
    @PaperDefaulted var responseFinal: String = ""
    @PaperDefaulted var revisionID: UUID?
    @PaperDefaulted var sectionLocators: [String] = []
    @PaperDefaulted var evidenceArtifactVersionIDs: [UUID] = []
    @PaperDefaulted var authorStatus: ResponseAuthorStatus = .draft
    @PaperDefaulted var isClosed = false

    init(id: UUID = UUID(), commentID: UUID) {
        self.id = id
        self.commentID = commentID
    }
}

// MARK: - Publication and post-publication records

/// Lightweight bibliographic record retained with a paper aggregate.
/// This does not claim that a submission was accepted or published.
struct PublicationRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var doi: String = ""
    @PaperDefaulted var journalName: String = ""
    @PaperDefaulted var volume: String = ""
    @PaperDefaulted var issue: String = ""
    @PaperDefaulted var pages: String = ""
    @PaperDefaulted var publicationDate: Date?
    @PaperDefaulted var url: String = ""
    @PaperDefaulted var confirmedByUser = false
    @PaperDefaulted var updatedAt: Date = Date()

    init(id: UUID = UUID(), title: String = "", doi: String = "") {
        self.id = id
        self.title = title
        self.doi = doi
    }
}

struct PostPublicationCitation: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var authors: [String] = []
    @PaperDefaulted var doi: String = ""
    @PaperDefaulted var source: String = ""
    @PaperDefaulted var url: String = ""
    @PaperDefaulted var citedAt: Date?
    @PaperDefaulted var importedAt: Date = Date()
    @PaperDefaulted var verified = false

    init(id: UUID = UUID(), title: String = "", doi: String = "") {
        self.id = id
        self.title = title
        self.doi = doi
    }
}

// MARK: - Proof and journal knowledge

struct ProofCheckItem: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var detail: String = ""
    @PaperDefaulted var status: String = "pending"
    @PaperDefaulted var resolution: String = ""
    @PaperDefaulted var proofArtifactID: UUID?
    @PaperDefaulted var resolvedAt: Date?

    init(id: UUID = UUID(), title: String = "") {
        self.id = id
        self.title = title
    }
}

struct JournalCheckRule: Identifiable, Codable, Equatable {
    var id: String
    @PaperDefaulted var articleType: String = ""
    @PaperDefaulted var field: String = ""
    @PaperDefaulted var requirement: String = ""
    @PaperDefaulted var operatorName: String = ""
    @PaperDefaulted var value: String = ""
    @PaperDefaulted var unit: String = ""
    @PaperDefaulted var severity: String = "warning"
    @PaperDefaulted var sourceLocator: String = ""
}

struct JournalProfile: Identifiable, Codable, Equatable {
    var id: String
    @PaperDefaulted var name: String = ""
    @PaperDefaulted var publisher: String = ""
    @PaperDefaulted var officialURL: String = ""
    @PaperDefaulted var scope: String = ""
    @PaperDefaulted var guidelineVersion: String = ""
    @PaperDefaulted var retrievedAt: Date?
    @PaperDefaulted var sourceURLs: [String] = []
    @PaperDefaulted var impactFactor: String = "unknown"
    @PaperDefaulted var acceptanceRate: String = "unknown"
    @PaperDefaulted var reviewTime: String = "unknown"
    @PaperDefaulted var rules: [JournalCheckRule] = []

    init(id: String = UUID().uuidString, name: String = "") {
        self.id = id
        self.name = name
    }
}
