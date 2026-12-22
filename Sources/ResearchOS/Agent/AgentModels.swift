import Foundation

enum ModelProvider: String, Codable, CaseIterable, Identifiable {
    case openAICompatible
    case anthropic
    /// Aetheris Cloudflare 中继：本地凭证是 App 自有的云端会话，不是上游模型 Key。
    case aetherisCloud

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAICompatible: "OpenAI 兼容"
        case .anthropic: "Anthropic Claude"
        case .aetherisCloud: "Aetheris 云端模型"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAICompatible: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .aetherisCloud: ConnectionPolicy.officialCloudURL.absoluteString + "/v1/relay"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAICompatible: "gpt-4.1"
        case .anthropic: "claude-sonnet-4-5"
        case .aetherisCloud: "cloud-default"
        }
    }
}

enum ReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case off
    case light
    case medium
    case high
    case max
    case highest
    case ultra

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "关闭"
        case .light: "轻度"
        case .medium: "中"
        case .high: "高"
        case .max: "极高"
        case .highest: "最高"
        case .ultra: "Ultra"
        }
    }

    /// 当前云端模型只接受 high/max；其余等级使用最接近的真实档位，
    /// 等级之间仍通过上下文预算和工具步数区分。
    var apiReasoningValue: String? {
        switch self {
        case .off, .light: nil
        case .medium, .high: "high"
        case .max, .highest, .ultra: "max"
        }
    }

    var contextCharacterBudget: Int {
        switch self {
        case .off, .light: 12_000
        case .medium: 20_000
        case .high: 32_000
        case .max: 48_000
        case .highest: 64_000
        case .ultra: 96_000
        }
    }

    var maxToolSteps: Int {
        switch self {
        case .off, .light: 6
        case .medium: 8
        case .high: 12
        case .max: 16
        case .highest: 20
        case .ultra: 24
        }
    }
}

enum CloudModelReasoningKind: String, Codable {
    case none
    case deepseek
}

extension CloudModelDescriptor {
    static let builtIn: [CloudModelDescriptor] = [
        CloudModelDescriptor(
            id: "mimo-v2.6-flash", displayName: "MiMo V2.6 Flash", provider: "mimo",
            reasoning: .none, reasoningLevels: [], contextLabel: "快速研究与日常任务"
        ),
        CloudModelDescriptor(
            id: "mimo-v2.6-pro", displayName: "MiMo V2.6 Pro", provider: "mimo",
            reasoning: .none, reasoningLevels: [], contextLabel: "复杂推理、长程 Agent 与科研任务"
        ),
        CloudModelDescriptor(
            id: "deepseek-flash", displayName: "DeepSeek Flash", provider: "deepseek",
            reasoning: .deepseek, reasoningLevels: [.off, .high, .max], contextLabel: "快速响应，支持思考模式"
        ),
        CloudModelDescriptor(
            id: "deepseek-v4-pro", displayName: "DeepSeek V4 Pro", provider: "deepseek",
            reasoning: .deepseek, reasoningLevels: [.off, .high, .max], contextLabel: "复杂推理与 Agent 任务"
        ),
    ]
}

struct CloudModelDescriptor: Identifiable, Codable, Equatable {
    var id: String
    var displayName: String
    var provider: String
    var reasoning: CloudModelReasoningKind
    var reasoningLevels: [ReasoningEffort]
    var contextLabel: String?

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case provider
        case reasoning
        case reasoningLevels = "reasoning_levels"
        case contextLabel = "context_label"
    }
}

enum ModelCapability: String, Codable, CaseIterable, Identifiable {
    case planning, reasoning, research, coding, statistics, writing, vision

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .planning: "任务规划"
        case .reasoning: "推理/综合"
        case .research: "文献检索"
        case .coding: "代码/绘图"
        case .statistics: "统计/建模"
        case .writing: "写作/排版"
        case .vision: "图像理解"
        }
    }
}

struct ModelProfile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var provider: ModelProvider
    var baseURL: String
    var modelID: String
    var createdAt: Date
    /// R4 模型池：能力标签与成本（每百万 token，美元）。旧配置默认通用能力、成本未知。
    var capabilities: [ModelCapability] = [.planning, .reasoning, .research, .coding, .statistics, .writing]
    var inputCostPerMillion: Double?
    var outputCostPerMillion: Double?
    var isEnabled: Bool = true
    var displayName: String?
    var reasoningKind: CloudModelReasoningKind?
    var reasoningEffort: ReasoningEffort?
    /// Non-secret scheme/host/port accepted when the Key was saved or last
    /// explicitly confirmed. Nil means legacy trust in the persisted baseURL.
    var credentialOrigin: String?
    var supportsReasoning: Bool { reasoningKind == .deepseek }
    var availableReasoningEfforts: [ReasoningEffort] {
        supportsReasoning ? ReasoningEffort.allCases : []
    }

    /// 模型可接受的总上下文 token 数；未知时使用保守的 64k。
    var contextWindowTokens: Int {
        if let descriptor = CloudModelDescriptor.builtIn.first(where: { $0.id == modelID }) {
            switch descriptor.id {
            case "mimo-v2.6-pro", "mimo-v2.6-flash": return 1_000_000
            case "deepseek-v4-pro": return 128_000
            default: return 64_000
            }
        }
        // Direct MiMo uses the same public model IDs even when no cloud
        // descriptor was synced.
        if modelID == "mimo-v2.6-pro" || modelID == "mimo-v2.6-flash" {
            return 1_000_000
        }
        return 64_000
    }

    init(id: UUID = UUID(), name: String, provider: ModelProvider, baseURL: String? = nil, modelID: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
        self.name = name
        self.provider = provider
        self.baseURL = baseURL ?? provider.defaultBaseURL
        self.modelID = modelID ?? ""
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        provider = try c.decode(ModelProvider.self, forKey: .provider)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        modelID = try c.decode(String.self, forKey: .modelID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        capabilities = try c.decodeIfPresent([ModelCapability].self, forKey: .capabilities)
            ?? [.planning, .reasoning, .research, .coding, .statistics, .writing]
        inputCostPerMillion = try c.decodeIfPresent(Double.self, forKey: .inputCostPerMillion)
        outputCostPerMillion = try c.decodeIfPresent(Double.self, forKey: .outputCostPerMillion)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        reasoningKind = try c.decodeIfPresent(CloudModelReasoningKind.self, forKey: .reasoningKind)
        reasoningEffort = try c.decodeIfPresent(ReasoningEffort.self, forKey: .reasoningEffort)
        credentialOrigin = try c.decodeIfPresent(String.self, forKey: .credentialOrigin)
    }

    func supports(_ capability: ModelCapability) -> Bool {
        capabilities.contains(capability)
    }
}

enum AgentRole: String, Codable {
    case system
    case user
    case assistant
    case tool
}

enum ToolCallStatus: String, Codable {
    case running
    case completed
    case awaitingApproval
    case rejected
    case failed
}

struct AgentToolCall: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
    var result: String?
    var status: ToolCallStatus = .running
    /// Paths relative to the workspace root (`Artifacts/Executions/...`).
    var artifactPaths: [String] = []
    /// Approved create/update/delete diffs, retained for later review.
    var fileChanges: [AgentFileChange] = []

    init(id: String, name: String, argumentsJSON: String, result: String? = nil, status: ToolCallStatus = .running, artifactPaths: [String] = [], fileChanges: [AgentFileChange] = []) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.result = result
        self.status = status
        self.artifactPaths = artifactPaths
        self.fileChanges = fileChanges
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        argumentsJSON = try c.decode(String.self, forKey: .argumentsJSON)
        result = try c.decodeIfPresent(String.self, forKey: .result)
        status = try c.decodeIfPresent(ToolCallStatus.self, forKey: .status) ?? .running
        artifactPaths = try c.decodeIfPresent([String].self, forKey: .artifactPaths) ?? []
        fileChanges = try c.decodeIfPresent([AgentFileChange].self, forKey: .fileChanges) ?? []
    }
}

struct AgentMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: AgentRole
    var content: String
    var createdAt = Date()
    var toolCalls: [AgentToolCall] = []
    var toolCallID: String?
    var toolName: String?
    /// Structured hits from a search_literature run, kept so the UI can offer
    /// one-click import into the project library (nil for other tools; older
    /// conversations decode as nil).
    var literatureItems: [LiteratureReference]? = nil
    /// 提供商返回的推理内容；仅用于下一轮工具调用协议，不作为可见正文。
    var reasoningContent: String? = nil
    /// 团体发言人信息；普通对话为 nil。
    var authorID: UUID? = nil
    var authorName: String? = nil
    var authorRole: String? = nil
}

struct AgentConversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var projectID: UUID?
    var paperIDs: [UUID] = []
    var datasetIDs: [UUID] = []
    var messages: [AgentMessage] = []
    var citations: [Citation] = []
    var createdAt = Date()
    var updatedAt = Date()
    /// 非 nil 表示这是某个 Agent 团体的群聊会话。
    var teamID: UUID? = nil
    var teamName: String? = nil
    /// 选中内容追问的来源锚点；普通对话为 nil。
    var selectionAnchor: SelectionAnchor? = nil
    /// Optional conversational plan; absent for ordinary Q&A and old chats.
    var plan: AgentPlan? = nil
}

struct Citation: Identifiable, Codable, Equatable {
    var id = UUID()
    var paperID: UUID?
    var title: String
    var locator: String
    var excerpt: String
}

struct AgentArtifact: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var content: String
    var projectID: UUID?
    var createdAt = Date()
    var kind: String = "研究笔记"
    var status: String = "已保存"
}

struct AuditEvent: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    var action: String
    var detail: String
    var approved: Bool?
}

struct AgentStateSnapshot: Codable {
    var version = 1
    var conversations: [AgentConversation] = []
    var selectedConversationID: UUID?
    var profiles: [ModelProfile] = []
    var selectedProfileID: UUID?
    var artifacts: [AgentArtifact] = []
    var audit: [AuditEvent] = []
    var teams: [AgentTeam] = []
    var selectedTeamID: UUID?

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        conversations = try container.decodeIfPresent([AgentConversation].self, forKey: .conversations) ?? []
        selectedConversationID = try container.decodeIfPresent(UUID.self, forKey: .selectedConversationID)
        profiles = try container.decodeIfPresent([ModelProfile].self, forKey: .profiles) ?? []
        selectedProfileID = try container.decodeIfPresent(UUID.self, forKey: .selectedProfileID)
        artifacts = try container.decodeIfPresent([AgentArtifact].self, forKey: .artifacts) ?? []
        audit = try container.decodeIfPresent([AuditEvent].self, forKey: .audit) ?? []
        teams = try container.decodeIfPresent([AgentTeam].self, forKey: .teams) ?? []
        selectedTeamID = try container.decodeIfPresent(UUID.self, forKey: .selectedTeamID)
    }
}

struct ProposedNote: Equatable {
    var title: String
    var content: String
    var projectID: UUID?
}

enum ResearchApprovalKind: String, Equatable {
    case note
    case readFile
    case datasetAnalysis
    case chemistry
    case literatureSearch
    case webSearch
    case fileWrite
    case command
}

struct ResearchApprovalAction: Equatable {
    var kind: ResearchApprovalKind
    var executionID: UUID?
    var inputSummary: String
    var destination: String?
    var scriptVersion: String?
    var command: String?
    var timeout: TimeInterval?
}

struct PendingApproval: Identifiable, Equatable {
    var id = UUID()
    var conversationID: UUID
    var toolCallID: String
    var title: String
    var summary: String
    var note: ProposedNote?
    var action: ResearchApprovalAction?
    var workspaceProposal: AgentWorkspaceToolProposal?
    var memoryProposal: AgentMemoryProposal?
    var canvasProposal: AgentCanvasProposal?
    var requiresDangerousConfirmation = false
    var isExpanded = false
    /// 新循环（Codex）审批的完整审阅文本（命令/diff/记忆内容）；
    /// 非空时审批卡提供"审阅完整内容"展开（Review P1-5）。
    var reviewText: String?

    var kind: ResearchApprovalKind { action?.kind ?? .note }
    var noteTitle: String { note?.title ?? displayTitle }
    var noteContent: String { note?.content ?? summary }
    var displayTitle: String {
        switch kind {
        case .note: note?.title ?? "研究笔记"
        default: action?.inputSummary ?? summary
        }
    }
}

struct AgentTaskStep: Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String
    var status: ToolCallStatus
}

struct ModelWireToolCall: Equatable {
    var id: String
    var name: String
    var argumentsJSON: String
}

struct ModelWireMessage: Equatable {
    var role: String
    var content: String?
    var toolCalls: [ModelWireToolCall] = []
    var toolCallID: String?
    var name: String?
    /// DeepSeek 思考模式下，带工具调用的历史 assistant 消息必须原样回传。
    var reasoningContent: String?
}

struct ModelToolDefinition {
    var name: String
    var description: String
    var parametersJSON: String
}

struct ModelTurn {
    var text: String
    var toolCalls: [ModelWireToolCall]
    /// Provider-returned reasoning summary/thinking text, when available.
    /// This is optional and must never be synthesized from the answer text.
    var reasoning: String? = nil
}

@MainActor
protocol AgentModelClient {
    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn
}

enum AgentModelError: LocalizedError {
    case missingAPIKey
    case invalidConfiguration(String)
    case http(Int, String)
    case invalidResponse(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: "尚未配置 API Key。请先在模型设置中填写密钥；本地兼容服务可留空。"
        case .invalidConfiguration(let message): "模型配置无效：\(message)"
        case .http(let status, let message): "模型请求失败（HTTP \(status)）：\(message)"
        case .invalidResponse(let message): "模型响应无法解析：\(message)"
        case .cancelled: "任务已取消。"
        }
    }
}
