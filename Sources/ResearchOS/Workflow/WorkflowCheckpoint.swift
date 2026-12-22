import Foundation

enum WorkflowCheckpointMaterialKind: String, Codable, CaseIterable, Identifiable {
    case paper
    case figure
    case supplementary
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .paper: "论文"
        case .figure: "图表"
        case .supplementary: "补充材料"
        case .other: "其他"
        }
    }

    var symbol: String {
        switch self {
        case .paper: "doc.richtext"
        case .figure: "chart.image"
        case .supplementary: "plus.rectangle.on.folder"
        case .other: "paperclip"
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .other
    }
}

struct WorkflowCheckpointMaterial: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: WorkflowCheckpointMaterialKind
    var title: String
    var paperID: UUID?
    var datasetID: UUID?
    var relativePath: String?
    var locator: String?

    init(
        id: UUID = UUID(),
        kind: WorkflowCheckpointMaterialKind,
        title: String,
        paperID: UUID? = nil,
        datasetID: UUID? = nil,
        relativePath: String? = nil,
        locator: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.paperID = paperID
        self.datasetID = datasetID
        self.relativePath = relativePath
        self.locator = locator
    }
}

struct WorkflowCheckpointDecision: Codable, Equatable {
    var runID: UUID
    var nodeID: UUID
    var attemptID: UUID
    var instruction: String
    var materials: [WorkflowCheckpointMaterial]
    var submittedAt: Date
    var stopped: Bool

    init(
        runID: UUID,
        nodeID: UUID,
        attemptID: UUID,
        instruction: String = "",
        materials: [WorkflowCheckpointMaterial] = [],
        submittedAt: Date = Date(),
        stopped: Bool = false
    ) {
        self.runID = runID
        self.nodeID = nodeID
        self.attemptID = attemptID
        self.instruction = instruction
        self.materials = materials
        self.submittedAt = submittedAt
        self.stopped = stopped
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runID = try container.decode(UUID.self, forKey: .runID)
        nodeID = try container.decode(UUID.self, forKey: .nodeID)
        attemptID = try container.decodeIfPresent(UUID.self, forKey: .attemptID) ?? UUID()
        instruction = try container.decodeIfPresent(String.self, forKey: .instruction) ?? ""
        materials = try container.decodeIfPresent([WorkflowCheckpointMaterial].self, forKey: .materials) ?? []
        submittedAt = try container.decodeIfPresent(Date.self, forKey: .submittedAt) ?? Date(timeIntervalSince1970: 0)
        stopped = try container.decodeIfPresent(Bool.self, forKey: .stopped) ?? false
    }
}

struct WorkflowCheckpointRequest: Identifiable, Equatable {
    let id: UUID
    let runID: UUID
    let nodeID: UUID
    var attemptID: UUID
    let title: String
    let prompt: String
    let upstreamSummary: String
    let allowedMaterialKinds: [WorkflowCheckpointMaterialKind]
    let projectID: UUID?

    init(
        id: UUID = UUID(),
        runID: UUID,
        nodeID: UUID,
        attemptID: UUID,
        title: String,
        prompt: String,
        upstreamSummary: String,
        allowedMaterialKinds: [WorkflowCheckpointMaterialKind] = WorkflowCheckpointMaterialKind.allCases,
        projectID: UUID?
    ) {
        self.id = id
        self.runID = runID
        self.nodeID = nodeID
        self.attemptID = attemptID
        self.title = title
        self.prompt = prompt
        self.upstreamSummary = upstreamSummary
        self.allowedMaterialKinds = allowedMaterialKinds
        self.projectID = projectID
    }
}

struct WorkflowCheckpointRecord: Codable, Equatable {
    var prompt: String
    var upstreamSummary: String
    var allowedMaterialKinds: [WorkflowCheckpointMaterialKind]
    var decision: WorkflowCheckpointDecision?
    var updatedAt: Date

    init(
        prompt: String,
        upstreamSummary: String,
        allowedMaterialKinds: [WorkflowCheckpointMaterialKind] = WorkflowCheckpointMaterialKind.allCases,
        decision: WorkflowCheckpointDecision? = nil,
        updatedAt: Date = Date()
    ) {
        self.prompt = prompt
        self.upstreamSummary = upstreamSummary
        self.allowedMaterialKinds = allowedMaterialKinds
        self.decision = decision
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        upstreamSummary = try container.decodeIfPresent(String.self, forKey: .upstreamSummary) ?? ""
        allowedMaterialKinds = try container.decodeIfPresent([WorkflowCheckpointMaterialKind].self, forKey: .allowedMaterialKinds) ?? WorkflowCheckpointMaterialKind.allCases
        decision = try container.decodeIfPresent(WorkflowCheckpointDecision.self, forKey: .decision)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(timeIntervalSince1970: 0)
    }
}

enum WorkflowNodeContextBuilder {
    static let defaultBudget = 20_000

    @MainActor
    static func make(
        node: WorkflowNode,
        workflow: ResearchWorkflow,
        upstream: [UUID: [String: WorkflowValue]],
        instruction: String,
        runID: UUID,
        attemptID: UUID,
        modelID: String?,
        project: ResearchProject?,
        rules: String? = nil,
        budget: Int = defaultBudget
    ) -> AgentContextPacket {
        var blocks: [AgentContextBlock] = []
        if let rules {
            blocks.append(AgentContextBlock(
                id: "node.rules", title: "节点规则", kind: "system",
                content: rules, access: .injected
            ))
        }
        let clippedInstruction = clip(instruction, limit: 8_000)
        blocks.append(AgentContextBlock(
            id: "node.instruction",
            title: "节点指令",
            kind: "instruction",
            content: clippedInstruction.text,
            access: .injected,
            source: AgentContextSource(
                projectID: project?.id,
                workflowID: workflow.id,
                nodeID: node.id,
                runID: runID
            ),
            truncated: clippedInstruction.truncated
        ))

        let sortedSources = upstream.keys.sorted { $0.uuidString < $1.uuidString }
        let metadataReserve = 1_400
        let fixedCharacters = blocks.reduce(0) { $0 + $1.content.count }
        let upstreamBudget = max(0, budget - fixedCharacters - metadataReserve)
        var used = 0
        var anyTruncated = clippedInstruction.truncated
        var index = 0
        var omittedCount = 0
        for sourceID in sortedSources {
            let values = upstream[sourceID] ?? [:]
            for portID in values.keys.sorted() {
                guard let value = values[portID] else { continue }
                index += 1
                let remaining = max(0, upstreamBudget - used)
                let rendered = WorkflowValueText.render(value)
                if remaining == 0 && !rendered.isEmpty {
                    omittedCount += 1
                    anyTruncated = true
                    continue
                }
                let clipped = clip(rendered, limit: remaining)
                used += clipped.text.count
                anyTruncated = anyTruncated || clipped.truncated
                let sourceNode = workflow.node(sourceID)
                blocks.append(AgentContextBlock(
                    id: "upstream.\(index)",
                    title: "\(sourceNode?.title ?? "上游节点") · \(portID)",
                    kind: "upstream",
                    content: clipped.text,
                    access: .injected,
                    source: AgentContextSource(
                        projectID: project?.id,
                        workflowID: workflow.id,
                        nodeID: sourceID,
                        runID: value.source?.runID ?? runID,
                        portID: portID
                    ),
                    truncated: clipped.truncated
                ))
            }
        }
        if omittedCount > 0 {
            blocks.append(AgentContextBlock(
                id: "upstream.omitted",
                title: "未注入的上游端口 · \(omittedCount)",
                kind: "upstream",
                content: "这些已连接端口因共享字符预算耗尽未注入；请查看对应上游节点的原始输出。",
                access: .omitted,
                truncated: true
            ))
        }

        let metadata = """
        workflow_id=\(workflow.id.uuidString)
        node_id=\(node.id.uuidString)
        run_id=\(runID.uuidString)
        attempt_id=\(attemptID.uuidString)
        model=\(modelID ?? "injected-client")
        project_id=\(project?.id.uuidString ?? "none")
        connected_upstream_blocks=\(index)
        """
        blocks.append(AgentContextBlock(
            id: "node.metadata",
            title: "运行与来源",
            kind: "metadata",
            content: metadata,
            access: .injected,
            source: AgentContextSource(projectID: project?.id, workflowID: workflow.id, nodeID: node.id, runID: runID)
        ))

        let systemBlocks = blocks.filter { $0.kind != "upstream" }
        let upstreamBlocks = blocks.filter { $0.kind == "upstream" }
        let instructionBlocks = blocks.filter { $0.kind == "instruction" }
        return AgentContextPacket(
            conversationID: nil,
            projectID: project?.id,
            runID: runID,
            blocks: blocks,
            characterBudget: max(4_000, budget),
            truncated: anyTruncated,
            systemPrompt: AgentContextBuilder.render(systemBlocks, includeUser: false),
            userMessage: AgentContextBuilder.render(instructionBlocks + upstreamBlocks, includeUser: true)
        ).redactingSecrets()
    }

    private static func clip(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)) + "\n…[节点上下文已截断；请查看上游节点原始输出]", true)
    }
}
