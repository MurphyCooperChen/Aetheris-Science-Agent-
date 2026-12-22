import Foundation

// MARK: - 任务类型与状态

enum MissionTaskKind: String, Codable, CaseIterable, Identifiable {
    case plan = "plan"
    case literatureSearch = "literature_search"
    case evidenceSynthesis = "evidence_synthesis"
    case dataAnalysis = "data_analysis"
    case fitModel = "fit_model"
    case makeFigure = "make_figure"
    case code = "code"
    case writing = "writing"
    case report = "report"
    case website = "website"
    case slides = "slides"
    case latex = "latex"
    case generic = "generic"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .plan: "任务规划"
        case .literatureSearch: "文献检索"
        case .evidenceSynthesis: "证据综合"
        case .dataAnalysis: "数据分析"
        case .fitModel: "研究模型"
        case .makeFigure: "绘制图表"
        case .code: "代码执行"
        case .writing: "内容撰写"
        case .report: "研究报告"
        case .website: "研究网站"
        case .slides: "幻灯片"
        case .latex: "LaTeX/PDF"
        case .generic: "通用研究"
        }
    }

    var symbol: String {
        switch self {
        case .plan: "map"
        case .literatureSearch: "books.vertical"
        case .evidenceSynthesis: "checkmark.shield"
        case .dataAnalysis: "tablecells"
        case .fitModel: "function"
        case .makeFigure: "chart.xyaxis.line"
        case .code: "terminal"
        case .writing, .report: "doc.text"
        case .website: "globe"
        case .slides: "rectangle.on.rectangle"
        case .latex: "doc.richtext"
        case .generic: "sparkles"
        }
    }

    /// 该类任务优先需要的模型能力。
    var requiredCapability: ModelCapability {
        switch self {
        case .plan, .evidenceSynthesis, .fitModel: .reasoning
        case .literatureSearch: .research
        case .dataAnalysis, .code, .makeFigure: .coding
        case .writing, .report, .website, .slides, .latex, .generic: .writing
        }
    }

    var isDelivery: Bool {
        switch self {
        case .report, .website, .slides, .latex: true
        default: false
        }
    }
}

enum MissionTaskStatus: String, Codable {
    case pending, running, waiting, succeeded, failed, skipped, cached, cancelled

    var displayName: String {
        switch self {
        case .pending: "待运行"
        case .running: "运行中"
        case .waiting: "等待决策"
        case .succeeded: "已完成"
        case .cached: "复用缓存"
        case .failed: "失败"
        case .skipped: "已跳过"
        case .cancelled: "已停止"
        }
    }

    var isTerminal: Bool {
        self == .succeeded || self == .cached || self == .skipped || self == .failed || self == .cancelled
    }
}

enum MissionStatus: String, Codable {
    case drafting, planning, ready, running, waiting, succeeded, failed, cancelled

    var displayName: String {
        switch self {
        case .drafting: "草稿"
        case .planning: "规划中"
        case .ready: "待运行"
        case .running: "执行中"
        case .waiting: "等待决策"
        case .succeeded: "已交付"
        case .failed: "失败"
        case .cancelled: "已停止"
        }
    }
}

enum MissionPauseReason: String, Codable, Equatable {
    case authorizationNeeded, budgetExceeded, missingInput, repeatedFailure, userPaused

    var displayName: String {
        switch self {
        case .authorizationNeeded: "需要额外授权"
        case .budgetExceeded: "已达预算或调用上限"
        case .missingInput: "缺少必要输入"
        case .repeatedFailure: "节点连续失败，需要调整"
        case .userPaused: "用户暂停"
        }
    }
}

/// 任务级授权：创建时勾选，运行中不再逐次打断。
struct MissionAuthorization: Codable, Equatable {
    var literatureSearch = true
    var writeNotes = true
    var existingDataAnalysis = true
    var executeCode = false
    var installPackages = false
    var networkForCode = false
}

enum MissionDeliverable: String, Codable, CaseIterable, Identifiable {
    case report
    case website
    case slides
    case codeAndData

    var id: String { rawValue }
    var title: String {
        switch self {
        case .report: "研究报告"
        case .website: "研究网站"
        case .slides: "演示文稿"
        case .codeAndData: "代码与结果"
        }
    }
    var detail: String {
        switch self {
        case .report: "Markdown / HTML，按需 PDF"
        case .website: "自包含静态网页"
        case .slides: "PPTX；本机支持时 Keynote"
        case .codeAndData: "脚本、数据、图表与清单"
        }
    }
    var symbol: String {
        switch self {
        case .report: "doc.text"
        case .website: "globe"
        case .slides: "rectangle.on.rectangle"
        case .codeAndData: "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// Decides whether a send should stay an ordinary chat turn or create a
/// goal-driven research workflow. Research mode alone is not enough: a short
/// factual question must not pay for literature search and graph planning.
enum ResearchMissionTrigger {
    static func shouldStart(
        mode: String,
        text: String,
        messageCount: Int,
        hasMission: Bool,
        hasResources: Bool
    ) -> Bool {
        guard mode == "research", !hasMission else { return false }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return false }
        if question.hasPrefix("/research") || question.hasPrefix("/科研") { return true }

        let compact = question.replacingOccurrences(of: "\n", with: "")
        let length = compact.count
        let researchSignals = [
            "调研", "研究", "综述", "文献", "论文", "检索", "证据链", "引用", "参考文献",
            "实验方案", "实验设计", "数据分析", "统计分析", "建模", "仿真", "复现",
            "对比", "比较", "技术路线", "研究报告", "交付", "知网", "cnki", "systematic review",
            "literature review", "research", "evidence", "methodology", "experiment"
        ]
        let lower = compact.lowercased()
        let signalCount = researchSignals.filter { lower.contains($0) }.count
        let strongSignal = ["调研", "综述", "证据链", "参考文献", "系统检索", "实验方案", "研究报告", "literature review", "systematic review"].contains { lower.contains($0) }
        let requestsDeliverable = ["报告", "网站", "ppt", "幻灯片", "代码", "数据包", "可复现"].contains { lower.contains($0) }
        let structureCount = ["首先", "然后", "最后", "并", "同时", "以及", "；", ";"].filter { compact.contains($0) }.count

        if strongSignal && length >= 18 { return true }
        if requestsDeliverable && length >= 24 && (signalCount > 0 || hasResources) { return true }
        // Direct agent operations are ordinary turns even when they are long
        // or contain sequencing words. Otherwise a two-command shell request
        // can be intercepted by the graph-planning Mission confirmation.
        if isDirectAgentOperation(lower) { return false }

        if length >= 56 && signalCount >= 1 { return true }
        // Length plus "首先/然后/最后" is not evidence of a research workflow;
        // it also matches ordinary implementation and shell instructions.
        if length >= 110 && hasResources && structureCount >= 1 { return true }
        // A follow-up in an already ordinary conversation should not suddenly
        // turn into a graph just because it is long; only explicit research
        // intent starts a mission after the first turn.
        if messageCount > 0 && !strongSignal && !requestsDeliverable { return false }
        return false
    }

    /// Explicit tool/file/implementation requests should stay in the direct
    /// chat loop. Research-signal words in the same sentence do not turn an
    /// operation such as "read the paper and run the code" into a literature
    /// review Mission unless the user explicitly asks for /research.
    private static func isDirectAgentOperation(_ lower: String) -> Bool {
        let patterns = [
            "shell", "bash", "zsh", "exec_command", "命令行", "终端命令",
            "运行命令", "执行命令", "执行两条命令", "执行这个命令",
            "调用工具", "工具调用", "读取文件", "读写文件", "修改文件",
            "写入文件", "新建文件", "删除文件", "运行脚本", "执行脚本",
            "运行代码", "执行代码", "改代码", "修改代码", "修复 bug", "修复bug"
        ]
        return patterns.contains { lower.contains($0) }
    }
}

struct MissionDeliverableSelection: Codable, Equatable {
    // 证据链（检索记录、来源、主张—证据矩阵、引用与核验状态）始终生成。
    var items: Set<MissionDeliverable> = [.report]
    var exportKinds: Set<String> {
        var kinds: Set<String> = ["evidence"]
        if items.contains(.report) { kinds.formUnion(["markdown", "html", "tex", "pdf"]) }
        if items.contains(.website) { kinds.insert("web") }
        if items.contains(.slides) { kinds.formUnion(["pptx", "keynote"]) }
        if items.contains(.codeAndData) { kinds.insert("codeData") }
        return kinds
    }

    init(items: Set<MissionDeliverable> = [.report]) {
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 旧版本可能保存了 evidenceMatrix；解码时忽略未知 case，证据链由 exportKinds 强制开启。
        if let rawItems = try? container.decode([String].self, forKey: .items) {
            items = Set(rawItems.compactMap(MissionDeliverable.init(rawValue:)))
        } else {
            items = [.report]
        }
    }
}

struct MissionBudget: Codable, Equatable {
    /// 估算成本上限（美元）；nil 表示不按成本限制。
    var maxCost: Double? = nil
    var maxModelCalls: Int = 1_000
    /// 已取消总墙钟限制；保留字段仅用于旧存档解码，不再据此停止任务。
    var maxWallClockMinutes: Int? = nil
}

struct MissionUsage: Codable, Equatable {
    var modelCalls: Int = 0
    var inputCharacters: Int = 0
    var outputCharacters: Int = 0
    var estimatedCost: Double = 0
    var unknownCostCalls: Int = 0

    /// Mission 目前只持久化字符量；这里仅用于界面量级展示，不作为账单。
    var estimatedInputTokens: Int { (max(0, inputCharacters) + 2) / 3 }
    var estimatedOutputTokens: Int { (max(0, outputCharacters) + 2) / 3 }
    var estimatedTotalTokens: Int { estimatedInputTokens + estimatedOutputTokens }
}

struct MissionTask: Identifiable, Codable, Equatable {
    var id: UUID
    var clientTaskID: String
    var title: String
    var kind: MissionTaskKind
    var instruction: String
    var dependsOn: [UUID]
    var requiredCapability: ModelCapability
    var forcedProfileID: UUID?
    var status: MissionTaskStatus
    var attempt: Int
    var startedAt: Date?
    var finishedAt: Date?
    var modelID: String?
    var profileID: UUID?
    var usage: MissionUsage
    var outputSummary: String
    var outputFiles: [String]
    var errorSummary: String?
    var logPath: String?

    init(
        id: UUID = UUID(),
        clientTaskID: String = "",
        title: String,
        kind: MissionTaskKind,
        instruction: String,
        dependsOn: [UUID] = [],
        requiredCapability: ModelCapability? = nil,
        forcedProfileID: UUID? = nil
    ) {
        self.id = id
        self.clientTaskID = clientTaskID.isEmpty ? id.uuidString : clientTaskID
        self.title = title
        self.kind = kind
        self.instruction = instruction
        self.dependsOn = dependsOn
        self.requiredCapability = requiredCapability ?? kind.requiredCapability
        self.forcedProfileID = forcedProfileID
        self.status = .pending
        self.attempt = 0
        self.usage = MissionUsage()
        self.outputSummary = ""
        self.outputFiles = []
    }
}

struct MissionEvent: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    var kind: String
    var title: String
    var detail: String
    var taskID: UUID?
}

struct MissionSkillUsage: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var count: Int
    var lastUsedAt = Date()

    init(name: String, count: Int, lastUsedAt: Date = Date()) {
        self.name = name
        self.count = count
        self.lastUsedAt = lastUsedAt
    }
}

enum MissionArtifactCategory: String, Codable, CaseIterable, Identifiable {
    case reportDocument
    case evidenceData
    case slidesWebsite
    case figure
    case codeArchive
    case audit
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reportDocument: "报告与文档"
        case .evidenceData: "证据与数据"
        case .slidesWebsite: "幻灯片与网站"
        case .figure: "图表"
        case .codeArchive: "代码与归档"
        case .audit: "审计与清单"
        case .other: "其他文件"
        }
    }

    var symbol: String {
        switch self {
        case .reportDocument: "doc.richtext"
        case .evidenceData: "tablecells"
        case .slidesWebsite: "rectangle.on.rectangle"
        case .figure: "chart.xyaxis.line"
        case .codeArchive: "chevron.left.forwardslash.chevron.right"
        case .audit: "list.bullet.rectangle"
        case .other: "doc"
        }
    }

    var sortOrder: Int {
        switch self {
        case .reportDocument: 0
        case .slidesWebsite: 1
        case .evidenceData: 2
        case .figure: 3
        case .codeArchive: 4
        case .other: 5
        case .audit: 6
        }
    }
}

struct MissionArtifact: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var relativePath: String
    var kind: String
    var taskID: UUID?
    /// Execution attempt that produced or reconciled this artifact.
    var missionRunID: UUID?
    var size: Int?
    var sha256: String?
    var createdAt = Date()
    /// The conversation turn that caused this file to be generated. Optional
    /// for artifacts created before turn attribution existed.
    var conversationID: UUID?
    /// ID of the user message that started this turn. Stable across assistant
    /// regeneration and branching.
    var sourceTurnID: UUID?
    var sourceMessageID: UUID?
    var isPrimary: Bool = false
    var category: MissionArtifactCategory = .other
    /// Logical path shared by restored versions of the same deliverable.
    var logicalPath: String?
    /// Version record that was copied when this artifact was created by rollback.
    var restoredFromVersionID: UUID?

    init(
        id: UUID = UUID(),
        name: String,
        relativePath: String,
        kind: String,
        taskID: UUID? = nil,
        missionRunID: UUID? = nil,
        size: Int? = nil,
        sha256: String? = nil,
        createdAt: Date = Date(),
        conversationID: UUID? = nil,
        sourceTurnID: UUID? = nil,
        sourceMessageID: UUID? = nil,
        isPrimary: Bool = false,
        category: MissionArtifactCategory = .other,
        logicalPath: String? = nil,
        restoredFromVersionID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.relativePath = relativePath
        self.kind = kind
        self.taskID = taskID
        self.missionRunID = missionRunID
        self.size = size
        self.sha256 = sha256
        self.createdAt = createdAt
        self.conversationID = conversationID
        self.sourceTurnID = sourceTurnID
        self.sourceMessageID = sourceMessageID
        self.isPrimary = isPrimary
        self.category = category
        self.logicalPath = logicalPath ?? relativePath
        self.restoredFromVersionID = restoredFromVersionID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        relativePath = try c.decode(String.self, forKey: .relativePath)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        taskID = try c.decodeIfPresent(UUID.self, forKey: .taskID)
        missionRunID = try c.decodeIfPresent(UUID.self, forKey: .missionRunID)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        conversationID = try c.decodeIfPresent(UUID.self, forKey: .conversationID)
        sourceTurnID = try c.decodeIfPresent(UUID.self, forKey: .sourceTurnID)
        sourceMessageID = try c.decodeIfPresent(UUID.self, forKey: .sourceMessageID)
        isPrimary = try c.decodeIfPresent(Bool.self, forKey: .isPrimary) ?? false
        category = try c.decodeIfPresent(MissionArtifactCategory.self, forKey: .category)
            ?? MissionArtifactLibrary.category(relativePath: relativePath, kind: kind)
        logicalPath = try c.decodeIfPresent(String.self, forKey: .logicalPath) ?? relativePath
        restoredFromVersionID = try c.decodeIfPresent(UUID.self, forKey: .restoredFromVersionID)
    }
}

struct MissionFeedback: Identifiable, Codable, Equatable {
    var id = UUID()
    var missionRunID: UUID?
    var artifactID: UUID?
    /// "up", "down" or a free-form follow-up action recorded by the user.
    var rating: String = ""
    var reason: String = ""
    var createdAt = Date()

    init(
        id: UUID = UUID(),
        missionRunID: UUID? = nil,
        artifactID: UUID? = nil,
        rating: String,
        reason: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.missionRunID = missionRunID
        self.artifactID = artifactID
        self.rating = rating
        self.reason = reason
        self.createdAt = createdAt
    }
}

struct MissionFeedbackSummary: Equatable {
    var up = 0
    var down = 0
    var reasons = 0

    var total: Int { up + down }
}

enum MissionFeedbackLibrary {
    /// One mission-level feedback record per run and artifact. Passing an
    /// artifactID updates that artifact; nil updates the overall run card.
    @discardableResult
    static func upsert(
        rating: String,
        reason: String,
        runID: UUID?,
        artifactID: UUID? = nil,
        into mission: inout ResearchMission,
        now: Date = Date()
    ) -> MissionFeedback {
        if let index = mission.feedback.firstIndex(where: {
            $0.missionRunID == runID && $0.artifactID == artifactID
        }) {
            mission.feedback[index].rating = rating
            mission.feedback[index].reason = reason
            mission.feedback[index].createdAt = now
            return mission.feedback[index]
        }
        let feedback = MissionFeedback(
            missionRunID: runID,
            artifactID: artifactID,
            rating: rating,
            reason: reason,
            createdAt: now
        )
        mission.feedback.append(feedback)
        return feedback
    }

    static func summary(
        _ feedback: [MissionFeedback],
        runID: UUID? = nil,
        artifactID: UUID? = nil
    ) -> MissionFeedbackSummary {
        var result = MissionFeedbackSummary()
        for item in feedback {
            if let runID, item.missionRunID != runID { continue }
            if let artifactID, item.artifactID != artifactID { continue }
            switch item.rating {
            case "up": result.up += 1
            case "down": result.down += 1
            default: break
            }
            if !item.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.reasons += 1
            }
        }
        return result
    }
}

struct ResearchMission: Identifiable, Codable, Equatable {
    var id = UUID()
    var question: String
    var projectID: UUID?
    var paperIDs: [UUID] = []
    var datasetIDs: [UUID] = []
    var status: MissionStatus = .drafting
    var tasks: [MissionTask] = []
    var events: [MissionEvent] = []
    var artifacts: [MissionArtifact] = []
    var feedback: [MissionFeedback] = []
    var lastRunID: UUID?
    var lastResultMessageID: UUID?
    var skillUsage: [MissionSkillUsage] = []
    var authorization = MissionAuthorization()
    var deliverables = MissionDeliverableSelection()
    var budget = MissionBudget()
    var usage = MissionUsage()
    var pauseReason: MissionPauseReason?
    var pauseMessage: String?
    var directoryName: String?
    var createdAt = Date()
    var updatedAt = Date()
    var finishedAt: Date?
    var selectionForkIDs: [UUID] = []
    /// 主区域持续对话对应的会话；保留用户原始目标与后续追问。
    var conversationID: UUID?
    /// 右侧“侧边对话”对应的独立会话；与主任务执行上下文隔离。
    var sideConversationID: UUID?
    /// 最近一次执行使用的可编辑工作流（任务图）。
    var workflowID: UUID?
    /// 对应的独立任务工作区根目录（相对应用工作区 Missions/）。
    var workspaceDirectory: String?

    init(question: String, projectID: UUID? = nil) {
        self.question = question
        self.projectID = projectID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        question = try c.decode(String.self, forKey: .question)
        projectID = try c.decodeIfPresent(UUID.self, forKey: .projectID)
        paperIDs = try c.decodeIfPresent([UUID].self, forKey: .paperIDs) ?? []
        datasetIDs = try c.decodeIfPresent([UUID].self, forKey: .datasetIDs) ?? []
        status = try c.decodeIfPresent(MissionStatus.self, forKey: .status) ?? .drafting
        tasks = try c.decodeIfPresent([MissionTask].self, forKey: .tasks) ?? []
        events = try c.decodeIfPresent([MissionEvent].self, forKey: .events) ?? []
        artifacts = try c.decodeIfPresent([MissionArtifact].self, forKey: .artifacts) ?? []
        feedback = try c.decodeIfPresent([MissionFeedback].self, forKey: .feedback) ?? []
        lastRunID = try c.decodeIfPresent(UUID.self, forKey: .lastRunID)
        lastResultMessageID = try c.decodeIfPresent(UUID.self, forKey: .lastResultMessageID)
        skillUsage = try c.decodeIfPresent([MissionSkillUsage].self, forKey: .skillUsage) ?? []
        authorization = try c.decodeIfPresent(MissionAuthorization.self, forKey: .authorization) ?? MissionAuthorization()
        deliverables = try c.decodeIfPresent(MissionDeliverableSelection.self, forKey: .deliverables) ?? MissionDeliverableSelection()
        budget = try c.decodeIfPresent(MissionBudget.self, forKey: .budget) ?? MissionBudget()
        usage = try c.decodeIfPresent(MissionUsage.self, forKey: .usage) ?? MissionUsage()
        pauseReason = try c.decodeIfPresent(MissionPauseReason.self, forKey: .pauseReason)
        pauseMessage = try c.decodeIfPresent(String.self, forKey: .pauseMessage)
        directoryName = try c.decodeIfPresent(String.self, forKey: .directoryName)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        selectionForkIDs = try c.decodeIfPresent([UUID].self, forKey: .selectionForkIDs) ?? []
        conversationID = try c.decodeIfPresent(UUID.self, forKey: .conversationID)
        sideConversationID = try c.decodeIfPresent(UUID.self, forKey: .sideConversationID)
        workflowID = try c.decodeIfPresent(UUID.self, forKey: .workflowID)
        workspaceDirectory = try c.decodeIfPresent(String.self, forKey: .workspaceDirectory)
    }
}

// MARK: - 选中内容追问锚点

enum MissionWorkspaceSelection {
    static func missionID(forConversationID conversationID: UUID?, in missions: [ResearchMission]) -> UUID? {
        guard let conversationID else { return nil }
        return missions.first {
            $0.conversationID == conversationID || $0.sideConversationID == conversationID
        }?.id
    }

    static func isSideConversation(_ conversationID: UUID?, of mission: ResearchMission) -> Bool {
        conversationID != nil && mission.sideConversationID == conversationID
    }
}

struct SelectionAnchor: Codable, Equatable {
    var selectedText: String
    var artifactPath: String?
    var messageID: UUID?
    var taskID: UUID?
    var runID: UUID?
    var locator: String?
}

extension Notification.Name {
    static let aetherisAskSelection = Notification.Name("AetherisAskSelection")
}
