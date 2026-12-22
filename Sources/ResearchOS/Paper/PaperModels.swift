import Foundation

// MARK: - Tolerant local persistence

protocol PaperDefaultProviding {
    static var paperDefault: Self { get }
    static func decodePaperValue(from decoder: Decoder) throws -> Self
}

extension PaperDefaultProviding where Self: Codable {
    static func decodePaperValue(from decoder: Decoder) throws -> Self {
        let container = try decoder.singleValueContainer()
        return try container.decode(Self.self)
    }
}

private protocol PaperLossyArray {
    static func decodeLossy(from decoder: Decoder) -> Any
}

extension Array: PaperLossyArray where Element: Codable {
    static func decodeLossy(from decoder: Decoder) -> Any {
        guard var container = try? decoder.unkeyedContainer() else { return [Element]() }
        var result: [Element] = []
        while !container.isAtEnd {
            if let item = try? container.decode(PaperLossyElement<Element>.self), let value = item.value {
                result.append(value)
            } else if !container.isAtEnd {
                _ = try? container.decode(PaperJSONValue.self)
            }
        }
        return result
    }
}

private enum PaperJSONValue: Codable {
    case null, bool(Bool), number(Double), string(String), array, object
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if var array = try? decoder.unkeyedContainer() {
            while !array.isAtEnd { _ = try? array.decode(PaperJSONValue.self) }
            self = .array
        } else {
            _ = try? container.decode([String: PaperJSONValue].self)
            self = .object
        }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array: try container.encode([PaperJSONValue]())
        case .object: try container.encode([String: PaperJSONValue]())
        }
    }
}

private struct PaperLossyElement<Element: Codable>: Codable {
    let value: Element?
    init(from decoder: Decoder) throws {
        value = try? Element(from: decoder)
    }
}

@propertyWrapper
struct PaperDefaulted<Value: Codable & PaperDefaultProviding>: Codable {
    var wrappedValue: Value

    init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        if let arrayType = Value.self as? any PaperLossyArray.Type {
            wrappedValue = arrayType.decodeLossy(from: decoder) as? Value ?? .paperDefault
            return
        }
        wrappedValue = (try? Value.decodePaperValue(from: decoder)) ?? .paperDefault
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension PaperDefaulted: Equatable where Value: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wrappedValue == rhs.wrappedValue
    }
}

extension String: PaperDefaultProviding { static var paperDefault: String { "" } }
extension Int: PaperDefaultProviding { static var paperDefault: Int { 0 } }
extension Double: PaperDefaultProviding { static var paperDefault: Double { 0 } }
extension Bool: PaperDefaultProviding { static var paperDefault: Bool { false } }
extension Date: PaperDefaultProviding { static var paperDefault: Date { Date() } }
extension Array: PaperDefaultProviding where Element: Codable {
    static var paperDefault: [Element] { [] }
}
extension Set: PaperDefaultProviding where Element: Codable {
    static var paperDefault: Set<Element> { [] }
}
extension Dictionary: PaperDefaultProviding where Key: Codable, Value: Codable {
    static var paperDefault: [Key: Value] { [:] }
}
extension Optional: PaperDefaultProviding where Wrapped: Codable {
    static var paperDefault: Wrapped? { nil }
}
extension PaperResearchType: PaperDefaultProviding {
    static var paperDefault: Self { .experiment }
}
extension PaperStage: PaperDefaultProviding {
    static var paperDefault: Self { .conception }
}
extension ArtifactRole: PaperDefaultProviding {
    static var paperDefault: Self { .other }
}
extension ManuscriptSectionKind: PaperDefaultProviding {
    static var paperDefault: Self { .other }
}
extension EvidenceSourceType: PaperDefaultProviding {
    static var paperDefault: Self { .literature }
}
extension EvidenceStance: PaperDefaultProviding {
    static var paperDefault: Self { .neutral }
}
extension ResponseDisposition: PaperDefaultProviding {
    static var paperDefault: Self { .agreeAndModify }
}
extension ResponseAuthorStatus: PaperDefaultProviding {
    static var paperDefault: Self { .draft }
}

extension KeyedDecodingContainer {
    /// Synthesized decoding of `@PaperDefaulted` uses this overload. Missing
    /// keys bypass the wrapper and retain the property's safe default.
    func decode<Value: Codable & PaperDefaultProviding>(
        _ type: PaperDefaulted<Value>.Type,
        forKey key: Key
    ) throws -> PaperDefaulted<Value> {
        guard contains(key),
              let decoder = try? superDecoder(forKey: key),
              let value = try? type.init(from: decoder) else {
            return PaperDefaulted(wrappedValue: .paperDefault)
        }
        return value
    }

    func decodePaper<T: Codable & PaperDefaultProviding>(_ type: T.Type, forKey key: Key) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? .paperDefault
    }
}

// MARK: - Paper identity and stages

enum PaperResearchType: String, Codable, CaseIterable, Identifiable {
    case experiment, computation, simulation, theory, review
    var id: String { rawValue }
    var title: String {
        switch self {
        case .experiment: "实验研究"
        case .computation: "计算研究"
        case .simulation: "仿真研究"
        case .theory: "理论研究"
        case .review: "综述研究"
        }
    }
}

enum PaperStage: String, Codable, CaseIterable, Identifiable {
    case conception, design, execution, storyline, internalReview, submission, publication
    var id: String { rawValue }
    var title: String {
        switch self {
        case .conception: "选题与构思"
        case .design: "方案与预验证"
        case .execution: "研究执行与结果"
        case .storyline: "故事线与稿件"
        case .internalReview: "内审与投稿前"
        case .submission: "投稿与返修"
        case .publication: "校样与发表"
        }
    }
    var phaseNumber: Int {
        switch self {
        case .conception: 1
        case .design: 2
        case .execution: 3
        case .storyline: 4
        case .internalReview: 5
        case .submission: 6
        case .publication: 7
        }
    }
}

enum PaperStageStatus: String, Codable {
    case notStarted, inProgress, blocked, changesRequested, passed
    static var paperDefault: Self { .notStarted }
    var title: String {
        switch self {
        case .notStarted: "未开始"
        case .inProgress: "进行中"
        case .blocked: "受阻"
        case .changesRequested: "待修改"
        case .passed: "已通过"
        }
    }
}

extension PaperStageStatus: PaperDefaultProviding {}

enum PaperStatus: String, Codable {
    case active, paused, rejected, published, archived
    static var paperDefault: Self { .active }
    var displayName: String {
        switch self {
        case .active: "进行中"
        case .paused: "已暂停"
        case .rejected: "已拒稿"
        case .published: "已发表"
        case .archived: "已归档"
        }
    }
}

extension PaperStatus: PaperDefaultProviding {}

enum PaperNodeRelevance: String, Codable {
    case included, notApplicable, optional
    static var paperDefault: Self { .included }
}

extension PaperNodeRelevance: PaperDefaultProviding {}

enum PaperNodeProgressStatus: String, Codable {
    case notStarted, draftReady, running, needsChanges, completed, notApplicable
    static var paperDefault: Self { .notStarted }
}

extension PaperNodeProgressStatus: PaperDefaultProviding {}

struct PaperNodeProgress: Identifiable, Codable, Equatable {
    var id: String { nodeID }
    var nodeID: String
    @PaperDefaulted var relevance: PaperNodeRelevance = .included
    @PaperDefaulted var relevanceReason: String = ""
    @PaperDefaulted var status: PaperNodeProgressStatus = .notStarted
    @PaperDefaulted var note: String = ""
    @PaperDefaulted var artifactIDs: [UUID] = []
    @PaperDefaulted var updatedAt: Date = Date()

    init(nodeID: String, relevance: PaperNodeRelevance = .included, reason: String = "") {
        self.nodeID = nodeID
        self.relevance = relevance
        self.relevanceReason = reason
    }
}

struct PaperStageRecord: Identifiable, Codable, Equatable {
    var id: String { stage.rawValue }
    var stage: PaperStage
    @PaperDefaulted var status: PaperStageStatus = .notStarted
    @PaperDefaulted var nodeProgress: [String: PaperNodeProgress] = [:]
    @PaperDefaulted var artifactIDs: [UUID] = []
    @PaperDefaulted var updatedAt: Date = Date()

    init(stage: PaperStage, status: PaperStageStatus = .notStarted) {
        self.stage = stage
        self.status = status
    }
}

// MARK: - Gates and audit

enum PaperGateID: String, Codable, CaseIterable, Identifiable {
    case g1, g2, g3, g4, g5, g6
    var id: String { rawValue.uppercased() }
    var title: String {
        switch self {
        case .g1: "科学缺口、创新与可行性"
        case .g2: "预结果与继续/转向"
        case .g3: "数据、结果与主张证据"
        case .g4: "内审、作者与投稿合规"
        case .g5: "返修意见逐条闭环"
        case .g6: "Proof 校样核对"
        }
    }
    var stage: PaperStage {
        switch self {
        case .g1: .conception
        case .g2: .design
        case .g3: .execution
        case .g4: .internalReview
        case .g5: .submission
        case .g6: .publication
        }
    }
}

enum GateAutomaticResult: String, Codable {
    case pass, warn, fail, unavailable, notApplicable
    static var paperDefault: Self { .unavailable }
    var isBlockingFailure: Bool { self == .fail }
}

extension GateAutomaticResult: PaperDefaultProviding {
    var humanTitle: String {
        switch self {
        case .pass: "人工通过"
        case .warn: "人工接受警告"
        case .fail: "人工失败"
        case .unavailable: "待核验"
        case .notApplicable: "人工判定不适用"
        }
    }
}

enum GateDecision: String, Codable {
    case pending, approved, changesRequested, redirected
    static var paperDefault: Self { .pending }
}

extension GateDecision: PaperDefaultProviding {}

struct GateCheck: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var nodeID: String = ""
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var automaticResult: GateAutomaticResult = .unavailable
    @PaperDefaulted var evidenceRefs: [String] = []
    @PaperDefaulted var detail: String = ""
    /// Legacy boolean remains readable. New decisions use humanDecision so a
    /// warning, failure or N/A cannot be confused with a plain verification.
    @PaperDefaulted var humanVerified = false
    @PaperDefaulted var humanDecision: GateAutomaticResult?
    @PaperDefaulted var humanReason: String = ""
    @PaperDefaulted var decidedBy: String = ""
    @PaperDefaulted var humanDecidedAt: Date?
    @PaperDefaulted var notApplicableSourceNodeID: String?
    @PaperDefaulted var notApplicableReason: String = ""
    @PaperDefaulted var relevancePropagatedAt: Date?
    @PaperDefaulted var humanDecisionStaleAt: Date?
    @PaperDefaulted var humanDecisionStaleReason: String = ""
    @PaperDefaulted var evidenceInvalidatedAt: Date?

    var effectiveResult: GateAutomaticResult {
        if humanDecisionStaleAt == nil {
            if let humanDecision { return humanDecision }
            if humanVerified { return .pass }
        }
        return automaticResult
    }

    var hasCurrentHumanDecision: Bool {
        humanDecisionStaleAt == nil && (humanDecision != nil || humanVerified || humanDecidedAt != nil)
    }

    init(id: UUID = UUID(), nodeID: String = "", title: String, result: GateAutomaticResult = .unavailable, detail: String = "") {
        self.id = id
        self.nodeID = nodeID
        self.title = title
        self.automaticResult = result
        self.detail = detail
    }
}

struct PaperGateRecord: Identifiable, Codable, Equatable {
    var id: UUID
    var gateID: PaperGateID
    @PaperDefaulted var checks: [GateCheck] = []
    @PaperDefaulted var decision: GateDecision = .pending
    @PaperDefaulted var decisionComment: String = ""
    @PaperDefaulted var decidedBy: String = ""
    @PaperDefaulted var decidedAt: Date?
    @PaperDefaulted var version: Int = 1

    init(id: UUID = UUID(), gateID: PaperGateID) {
        self.id = id
        self.gateID = gateID
    }
}

struct PaperAuditEvent: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var date: Date = Date()
    @PaperDefaulted var kind: String = ""
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var detail: String = ""
    @PaperDefaulted var nodeID: String?
    @PaperDefaulted var artifactIDs: [UUID] = []

    init(id: UUID = UUID(), kind: String, title: String, detail: String = "", nodeID: String? = nil, artifactIDs: [UUID] = []) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.nodeID = nodeID
        self.artifactIDs = artifactIDs
    }
}

// MARK: - Research decisions

struct ResearchGapItem: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var statement: String = ""
    @PaperDefaulted var evidenceSourceIDs: [String] = []
    @PaperDefaulted var isVerifiedByHuman = false
    @PaperDefaulted var status: String = "candidate"

    init(id: UUID = UUID(), statement: String = "") {
        self.id = id
        self.statement = statement
    }
}

struct ResearchHypothesis: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var statement: String = ""
    @PaperDefaulted var gapIDs: [UUID] = []
    @PaperDefaulted var validationNodeIDs: [String] = []
    @PaperDefaulted var status: String = "candidate"
    @PaperDefaulted var version: Int = 1
    @PaperDefaulted var humanConfirmedAt: Date?

    init(id: UUID = UUID(), statement: String = "") {
        self.id = id
        self.statement = statement
    }
}

struct InnovationClaim: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var statement: String = ""
    @PaperDefaulted var kind: String = ""
    @PaperDefaulted var evidenceGapIDs: [UUID] = []
    @PaperDefaulted var validationPlan: String = ""
    @PaperDefaulted var humanConfirmed = false

    init(id: UUID = UUID(), statement: String = "") {
        self.id = id
        self.statement = statement
    }
}

struct StudyPlanRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var version: Int = 1
    @PaperDefaulted var technicalRoute: String = ""
    @PaperDefaulted var variables: String = ""
    @PaperDefaulted var controls: String = ""
    @PaperDefaulted var replicates: String = ""
    @PaperDefaulted var measurements: String = ""
    @PaperDefaulted var statisticalPlan: String = ""
    @PaperDefaulted var safetyAndAccess: String = ""
    @PaperDefaulted var primaryEndpoint: String = ""
    @PaperDefaulted var sampleSizeAndPower: String = ""
    @PaperDefaulted var randomizationAndBlinding: String = ""
    @PaperDefaulted var inclusionCriteria: String = ""
    @PaperDefaulted var dataManagement: String = ""
    @PaperDefaulted var deviationPolicy: String = ""
    @PaperDefaulted var ethicsAndPermissions: String = ""
    @PaperDefaulted var validationAndVerification: String = ""
    @PaperDefaulted var isFrozen = false
    @PaperDefaulted var frozenAt: Date?
    @PaperDefaulted var frozenBy: String = ""

    init(id: UUID = UUID()) { self.id = id }
}

struct PreflightRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var resultSummary: String = ""
    @PaperDefaulted var bottlenecks: String = ""
    @PaperDefaulted var supportsHypothesis: Bool?
    @PaperDefaulted var humanDecision: GateDecision = .pending
    @PaperDefaulted var decisionComment: String = ""
    @PaperDefaulted var decidedBy: String = ""
    @PaperDefaulted var decidedAt: Date?
    @PaperDefaulted var nextAction: String = ""
    @PaperDefaulted var rawResultArtifactIDs: [UUID] = []
    @PaperDefaulted var recordedAt: Date = Date()

    init(id: UUID = UUID()) { self.id = id }
}

struct InternalReviewIssue: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var detail: String = ""
    @PaperDefaulted var severity: String = "major"
    @PaperDefaulted var status: String = "open"
    @PaperDefaulted var resolution: String = ""
    @PaperDefaulted var deferralReason: String = ""
    @PaperDefaulted var assignee: String = ""
    @PaperDefaulted var authorConfirmed = false
    @PaperDefaulted var closedAt: Date?
    @PaperDefaulted var sectionIDs: [UUID] = []
    @PaperDefaulted var evidenceIDs: [UUID] = []

    init(id: UUID = UUID(), title: String = "", detail: String = "") {
        self.id = id
        self.title = title
        self.detail = detail
    }
}

// MARK: - Ideation, feasibility and contingency

struct SourceLead: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var sourceType: String = "reading"
    @PaperDefaulted var locator: String = ""
    @PaperDefaulted var note: String = ""
    @PaperDefaulted var capturedAt: Date = Date()

    init(id: UUID = UUID(), title: String = "", locator: String = "") {
        self.id = id
        self.title = title
        self.locator = locator
    }
}

struct LiteratureSearchRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var database: String = ""
    @PaperDefaulted var query: String = ""
    @PaperDefaulted var filters: String = ""
    @PaperDefaulted var dateRange: String = ""
    @PaperDefaulted var searchedAt: Date = Date()
    @PaperDefaulted var resultCount: Int = 0
    @PaperDefaulted var screenedCount: Int = 0
    @PaperDefaulted var includedCount: Int = 0
    @PaperDefaulted var exclusionSummary: String = ""
    @PaperDefaulted var reproducibilityNote: String = ""

    init(id: UUID = UUID(), database: String = "", query: String = "") {
        self.id = id
        self.database = database
        self.query = query
    }
}

struct FeasibilityRisk: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var category: String = "resource"
    @PaperDefaulted var detail: String = ""
    @PaperDefaulted var impact: String = "medium"
    @PaperDefaulted var mitigation: String = ""
    @PaperDefaulted var owner: String = ""
    @PaperDefaulted var isAcceptedByHuman = false

    init(id: UUID = UUID(), detail: String = "") {
        self.id = id
        self.detail = detail
    }
}

struct CandidateJournal: Identifiable, Codable, Equatable {
    var id: String
    @PaperDefaulted var name: String = ""
    @PaperDefaulted var matchReason: String = ""
    @PaperDefaulted var articleType: String = ""
    @PaperDefaulted var profile: JournalProfile?
    @PaperDefaulted var priority: Int = 0

    init(id: String = UUID().uuidString, name: String = "") {
        self.id = id
        self.name = name
    }
}

struct RiskContingency: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var risk: String = ""
    @PaperDefaulted var trigger: String = ""
    @PaperDefaulted var alternativeMethod: String = ""
    @PaperDefaulted var validationPlan: String = ""
    @PaperDefaulted var owner: String = ""
    @PaperDefaulted var estimatedCost: String = ""

    init(id: UUID = UUID(), risk: String = "") {
        self.id = id
        self.risk = risk
    }
}

// MARK: - Data quality, analysis and figures

struct DataExclusionRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var target: String = ""
    @PaperDefaulted var reason: String = ""
    @PaperDefaulted var originalLocator: String = ""
    @PaperDefaulted var replacementOrTransformation: String = ""
    @PaperDefaulted var proposedBy: String = "agent"
    @PaperDefaulted var approvedByHuman = false
    @PaperDefaulted var approvedAt: Date?
    @PaperDefaulted var approvedBy: String = ""
    @PaperDefaulted var sourceArtifactIDs: [UUID] = []
    @PaperDefaulted var affectedArtifactIDs: [UUID] = []
    @PaperDefaulted var status: String = "proposed"

    init(id: UUID = UUID(), target: String = "", reason: String = "") {
        self.id = id
        self.target = target
        self.reason = reason
    }
}

struct QualityControlRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var datasetArtifactID: UUID?
    @PaperDefaulted var checks: String = ""
    @PaperDefaulted var anomalies: String = ""
    @PaperDefaulted var missingCount: Int = 0
    @PaperDefaulted var duplicateCount: Int = 0
    @PaperDefaulted var passed: Bool?
    @PaperDefaulted var note: String = ""

    init(id: UUID = UUID()) { self.id = id }
}

struct StatisticalResultRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var questionOrEndpoint: String = ""
    @PaperDefaulted var method: String = ""
    @PaperDefaulted var effectSize: String = ""
    @PaperDefaulted var confidenceInterval: String = ""
    @PaperDefaulted var pValue: String = ""
    @PaperDefaulted var sampleSize: String = ""
    @PaperDefaulted var uncertainty: String = ""
    @PaperDefaulted var multiplicity: String = ""
    @PaperDefaulted var deviationFromPlan: String = ""
    @PaperDefaulted var reproducibilityLocator: String = ""
    @PaperDefaulted var resultArtifactID: UUID?

    init(id: UUID = UUID(), questionOrEndpoint: String = "") {
        self.id = id
        self.questionOrEndpoint = questionOrEndpoint
    }
}

struct FigureCheckItem: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var artifactID: UUID?
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var sampleSize: String = ""
    @PaperDefaulted var errorDefinition: String = ""
    @PaperDefaulted var unitsAndAxes: String = ""
    @PaperDefaulted var statisticsAndSignificance: String = ""
    @PaperDefaulted var sourceLocator: String = ""
    @PaperDefaulted var humanApproved = false

    init(id: UUID = UUID(), title: String = "") {
        self.id = id
        self.title = title
    }
}

// MARK: - Narrative, review follow-up and declarations

struct StorylineRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var problem: String = ""
    @PaperDefaulted var gap: String = ""
    @PaperDefaulted var approach: String = ""
    @PaperDefaulted var evidence: String = ""
    @PaperDefaulted var mechanism: String = ""
    @PaperDefaulted var significanceAndLimits: String = ""
    @PaperDefaulted var confirmedByHuman = false
    @PaperDefaulted var updatedAt: Date = Date()

    init(id: UUID = UUID()) { self.id = id }
}

struct SupplementExperimentRequest: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var reason: String = ""
    @PaperDefaulted var linkedIssueIDs: [UUID] = []
    @PaperDefaulted var linkedReviewCommentIDs: [UUID] = []
    @PaperDefaulted var linkedSubmissionID: UUID?
    @PaperDefaulted var linkedRoundID: UUID?
    @PaperDefaulted var existingDataArtifactIDs: [UUID] = []
    @PaperDefaulted var targetNodeIDs: [String] = []
    @PaperDefaulted var targetNodeID: String = "N08"
    @PaperDefaulted var missionID: UUID?
    @PaperDefaulted var status: String = "requested"
    @PaperDefaulted var resultSummary: String = ""
    @PaperDefaulted var resultArtifactIDs: [UUID] = []
    @PaperDefaulted var downstreamInvalidated = false
    @PaperDefaulted var affectedArtifactIDs: [UUID] = []
    @PaperDefaulted var requestedAt: Date = Date()
    @PaperDefaulted var missionCreatedAt: Date?
    @PaperDefaulted var resultRecordedAt: Date?
    @PaperDefaulted var confirmedBy: String = ""

    init(id: UUID = UUID(), reason: String = "") {
        self.id = id
        self.reason = reason
    }
}

struct LanguageDiffSummary: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var fromRevisionID: UUID?
    @PaperDefaulted var toRevisionID: UUID?
    @PaperDefaulted var summary: String = ""
    @PaperDefaulted var acceptedChanges: Int = 0
    @PaperDefaulted var rejectedChanges: Int = 0
    @PaperDefaulted var meaningChanged: Bool?
    @PaperDefaulted var humanConfirmed = false
    @PaperDefaulted var confirmedAt: Date?

    init(id: UUID = UUID()) { self.id = id }
}

struct AuthorRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var name: String = ""
    @PaperDefaulted var order: Int = 0
    @PaperDefaulted var creditRoles: [String] = []
    @PaperDefaulted var affiliation: String = ""
    @PaperDefaulted var corresponding = false
    @PaperDefaulted var conflictOfInterest: String = ""
    @PaperDefaulted var contributionConfirmed = false
    @PaperDefaulted var conflictConfirmed = false
    @PaperDefaulted var submissionConsent = false
    @PaperDefaulted var confirmedAt: Date?
    @PaperDefaulted var confirmationSource: String = ""

    init(id: UUID = UUID(), name: String = "", order: Int = 0) {
        self.id = id
        self.name = name
        self.order = order
    }
}

struct ComplianceRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var kind: String = "ethics"
    @PaperDefaulted var statement: String = ""
    @PaperDefaulted var referenceOrApprovalID: String = ""
    @PaperDefaulted var humanConfirmed = false
    @PaperDefaulted var notApplicableReason: String = ""

    init(id: UUID = UUID(), kind: String = "ethics") {
        self.id = id
        self.kind = kind
    }
}

struct ArchiveRecord: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var dataRepositoryURL: String = ""
    @PaperDefaulted var codeRepositoryURL: String = ""
    @PaperDefaulted var archiveDOI: String = ""
    @PaperDefaulted var accessInstructions: String = ""
    @PaperDefaulted var dataAvailabilityStatement: String = ""
    @PaperDefaulted var preregistrationURL: String = ""
    @PaperDefaulted var humanConfirmed = false
    @PaperDefaulted var archivedAt: Date?

    init(id: UUID = UUID()) { self.id = id }
}

// MARK: - Artifact versions and dependency invalidation

enum ArtifactRole: String, Codable {
    case rawData, cleanData, analysis, figure, storyline, manuscriptSection
    case bibliography, internalReview, response, submissionPackage, proof
    case studyPlan, preflight, other
}

enum ArtifactStatus: String, Codable {
    case draft, candidate, approved, changesRequested, superseded
    static var paperDefault: Self { .draft }
}

extension ArtifactStatus: PaperDefaultProviding {}

struct ArtifactVersion: Identifiable, Codable, Equatable {
    var id: UUID
    var paperID: UUID
    @PaperDefaulted var missionID: UUID?
    @PaperDefaulted var workflowNodeID: UUID?
    @PaperDefaulted var nodeID: String = ""
    @PaperDefaulted var relativePath: String = ""
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var role: ArtifactRole = .other
    @PaperDefaulted var version: Int = 1
    @PaperDefaulted var parentVersionIDs: [UUID] = []
    @PaperDefaulted var dependencyIDs: [UUID] = []
    @PaperDefaulted var revisionLabel: String = ""
    @PaperDefaulted var isFrozen = false
    @PaperDefaulted var sha256: String = ""
    @PaperDefaulted var byteCount: Int = 0
    @PaperDefaulted var sourceRunID: UUID?
    @PaperDefaulted var sourceNodeID: String = ""
    @PaperDefaulted var acquisitionMetadata: [String: String] = [:]
    @PaperDefaulted var sourceArtifactID: UUID?
    @PaperDefaulted var experimentRecord: String = ""
    @PaperDefaulted var isOriginalReadOnly = false
    @PaperDefaulted var supersedesArtifactID: UUID?
    /// For metadata copied into a transfer branch, the Paper that owns the
    /// original bytes and relativePath. Nil means this Paper owns the file.
    @PaperDefaulted var sourcePaperID: UUID?
    @PaperDefaulted var createdBy: String = "agent"
    @PaperDefaulted var status: ArtifactStatus = .draft
    @PaperDefaulted var needsRecheck = false
    @PaperDefaulted var createdAt: Date = Date()

    init(id: UUID = UUID(), paperID: UUID, title: String = "", role: ArtifactRole = .other, relativePath: String = "") {
        self.id = id
        self.paperID = paperID
        self.title = title
        self.role = role
        self.relativePath = relativePath
    }
}

// MARK: - Paper aggregate

struct ResearchPaper: Identifiable, Codable, Equatable {
    var id: UUID
    @PaperDefaulted var title: String = ""
    @PaperDefaulted var workingTitle: String = ""
    @PaperDefaulted var researchType: PaperResearchType = .experiment
    @PaperDefaulted var field: String = ""
    @PaperDefaulted var status: PaperStatus = .active
    @PaperDefaulted var currentStage: PaperStage = .conception
    @PaperDefaulted var createdAt: Date = Date()
    @PaperDefaulted var updatedAt: Date = Date()
    @PaperDefaulted var branchOfPaperID: UUID?
    @PaperDefaulted var targetJournalIDs: [String] = []
    @PaperDefaulted var missionIDs: [UUID] = []
    @PaperDefaulted var activeMissionID: UUID?
    @PaperDefaulted var conversationID: UUID?

    @PaperDefaulted var stageRecords: [PaperStageRecord] = []
    @PaperDefaulted var gates: [PaperGateRecord] = []
    @PaperDefaulted var gaps: [ResearchGapItem] = []
    @PaperDefaulted var hypotheses: [ResearchHypothesis] = []
    @PaperDefaulted var innovations: [InnovationClaim] = []
    @PaperDefaulted var studyPlans: [StudyPlanRecord] = []
    @PaperDefaulted var preflightRecords: [PreflightRecord] = []
    @PaperDefaulted var reviewIssues: [InternalReviewIssue] = []
    @PaperDefaulted var sourceLeads: [SourceLead] = []
    @PaperDefaulted var literatureSearches: [LiteratureSearchRecord] = []
    @PaperDefaulted var feasibilityRisks: [FeasibilityRisk] = []
    @PaperDefaulted var candidateJournals: [CandidateJournal] = []
    @PaperDefaulted var riskContingencies: [RiskContingency] = []
    @PaperDefaulted var exclusions: [DataExclusionRecord] = []
    @PaperDefaulted var qualityControls: [QualityControlRecord] = []
    @PaperDefaulted var statisticalResults: [StatisticalResultRecord] = []
    @PaperDefaulted var figureChecks: [FigureCheckItem] = []
    @PaperDefaulted var storylines: [StorylineRecord] = []
    @PaperDefaulted var supplementRequests: [SupplementExperimentRequest] = []
    @PaperDefaulted var languageDiffs: [LanguageDiffSummary] = []
    @PaperDefaulted var authors: [AuthorRecord] = []
    @PaperDefaulted var complianceRecords: [ComplianceRecord] = []
    @PaperDefaulted var archives: [ArchiveRecord] = []
    @PaperDefaulted var artifacts: [ArtifactVersion] = []
    @PaperDefaulted var manuscripts: [Manuscript] = []
    @PaperDefaulted var claims: [Claim] = []
    @PaperDefaulted var bibliography: [BibliographyEntry] = []
    @PaperDefaulted var journalProfiles: [JournalProfile] = []
    @PaperDefaulted var submissions: [SubmissionRecord] = []
    @PaperDefaulted var proofItems: [ProofCheckItem] = []
    @PaperDefaulted var publications: [PublicationRecord] = []
    @PaperDefaulted var postPublicationCitations: [PostPublicationCitation] = []
    @PaperDefaulted var isPublicationFrozen = false
    @PaperDefaulted var publishedAt: Date?
    @PaperDefaulted var publicationArtifactIDs: [UUID] = []
    @PaperDefaulted var auditEvents: [PaperAuditEvent] = []

    /// Published Papers are immutable. A post-publication revision is always a
    /// new branch, so generic mutation entry points fail closed.
    var isReadOnlyPublished: Bool {
        status == .published || isPublicationFrozen
    }

    init(
        id: UUID = UUID(),
        title: String = "",
        researchType: PaperResearchType = .experiment,
        field: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.workingTitle = title
        self.researchType = researchType
        self.field = field
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.stageRecords = PaperStage.allCases.map { PaperStageRecord(stage: $0) }
        self.gates = PaperGateID.allCases.map { PaperGateRecord(gateID: $0) }
        PaperTemplatePlanner.initialize(&self)
    }

    func stageRecord(_ stage: PaperStage) -> PaperStageRecord? {
        stageRecords.first { $0.stage == stage }
    }

    func gate(_ id: PaperGateID) -> PaperGateRecord? {
        gates.first { $0.gateID == id }
    }

    func artifact(_ id: UUID) -> ArtifactVersion? {
        artifacts.first { $0.id == id }
    }
}

struct PaperSnapshot: Codable, Equatable {
    @PaperDefaulted var version: Int = 1
    @PaperDefaulted var papers: [ResearchPaper] = []
    @PaperDefaulted var selectedPaperID: UUID?
}
