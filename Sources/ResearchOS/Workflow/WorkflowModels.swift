import Foundation
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

enum WorkflowValueKind: String, Codable, CaseIterable, Identifiable {
    case any
    case text
    case markdown
    case table
    case citations
    case paperRefs
    case datasetRefs
    case fileRefs
    case json
    case boolean
    case number
    case control
    case none

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .any: "任意"
        case .text: "文本"
        case .markdown: "Markdown"
        case .table: "表格"
        case .citations: "引用"
        case .paperRefs: "论文"
        case .datasetRefs: "数据集"
        case .fileRefs: "文件"
        case .json: "JSON"
        case .boolean: "布尔"
        case .number: "数值"
        case .control: "控制"
        case .none: "无输出"
        }
    }

    var symbol: String {
        switch self {
        case .any: "circle.grid.3x3"
        case .text, .markdown: "text.alignleft"
        case .table: "tablecells"
        case .citations: "quote.opening"
        case .paperRefs: "doc.richtext"
        case .datasetRefs: "tablecells.badge.ellipsis"
        case .fileRefs: "paperclip"
        case .json: "curlybraces"
        case .boolean: "switch.2"
        case .number: "number"
        case .control: "arrow.triangle.branch"
        case .none: "circle.dashed"
        }
    }

    func accepts(_ source: WorkflowValueKind) -> Bool {
        if self == source { return true }
        if self == .any && source != .control && source != .none { return true }
        switch (self, source) {
        case (.text, .markdown), (.markdown, .text):
            return true
        default:
            return false
        }
    }

    var portColorHex: UInt32 {
        switch self {
        case .paperRefs: 0xD97757
        case .citations: 0xE0A458
        case .datasetRefs, .table: 0x6E9BC5
        case .text, .markdown: 0xB8B3A7
        case .json: 0x9B8AC4
        case .number, .boolean: 0x7FA67A
        case .control: 0xC07A9A
        case .fileRefs: 0x78A6A0
        case .any: 0x888888
        case .none: 0x555555
        }
    }
}

struct WorkflowPort: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var kind: WorkflowValueKind
    var isRequired: Bool
    var allowsMultipleConnections: Bool

    init(id: String, name: String, kind: WorkflowValueKind, isRequired: Bool = true, allowsMultipleConnections: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isRequired = isRequired
        self.allowsMultipleConnections = allowsMultipleConnections
    }

    static func input(_ id: String, _ name: String, _ kind: WorkflowValueKind, required: Bool = true, multiple: Bool = false) -> WorkflowPort {
        WorkflowPort(id: id, name: name, kind: kind, isRequired: required, allowsMultipleConnections: multiple)
    }

    static func output(_ id: String, _ name: String, _ kind: WorkflowValueKind) -> WorkflowPort {
        WorkflowPort(id: id, name: name, kind: kind, isRequired: false)
    }
}

enum WorkflowParameterValue: Codable, Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case stringArray([String])

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var stringArrayValue: [String]? {
        if case .stringArray(let value) = self { return value }
        return nil
    }
}

struct WorkflowNode: Identifiable, Codable, Equatable {
    var id: UUID
    var kind: String
    var title: String
    var x: Double
    var y: Double
    var width: Double
    var isCollapsed: Bool
    var parameters: [String: WorkflowParameterValue]
    var inputs: [WorkflowPort]
    var outputs: [WorkflowPort]
    /// 自然语言描述的"这一步做什么"。由用户或生成器写入，折叠步骤卡优先展示；
    /// 为空时回退到节点定义的默认说明。不参与执行语义。
    var stepNote: String?
    /// 对应高层 Mission 阶段；执行节点 ID 与阶段 ID 分离。
    var missionTaskID: UUID?

    init(
        id: UUID = UUID(),
        kind: String,
        title: String,
        x: Double,
        y: Double,
        width: Double = 214,
        isCollapsed: Bool = false,
        parameters: [String: WorkflowParameterValue] = [:],
        inputs: [WorkflowPort] = [],
        outputs: [WorkflowPort] = [],
        stepNote: String? = nil,
        missionTaskID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.x = x
        self.y = y
        self.width = width
        self.isCollapsed = isCollapsed
        self.parameters = parameters
        self.inputs = inputs
        self.outputs = outputs
        self.stepNote = stepNote
        self.missionTaskID = missionTaskID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? 214
        isCollapsed = try c.decodeIfPresent(Bool.self, forKey: .isCollapsed) ?? false
        parameters = try c.decodeIfPresent([String: WorkflowParameterValue].self, forKey: .parameters) ?? [:]
        inputs = try c.decodeIfPresent([WorkflowPort].self, forKey: .inputs) ?? []
        outputs = try c.decodeIfPresent([WorkflowPort].self, forKey: .outputs) ?? []
        stepNote = try c.decodeIfPresent(String.self, forKey: .stepNote)
        missionTaskID = try c.decodeIfPresent(UUID.self, forKey: .missionTaskID)
    }
}

enum WorkflowNodePolicy {
    static let timeoutSeconds = "timeout_seconds"
    static let retryCount = "retry_count"
    static let failurePolicy = "failure_policy"

    static let failureContinue = "continue"
    static let failureStop = "stop"

    static let defaultTimeout = 300
    static let defaultRetryCount = 0
    static let maxTimeout = 600
    static let maxRetryCount = 3

    static func timeout(_ node: WorkflowNode) -> TimeInterval {
        guard let seconds = node.parameters[timeoutSeconds]?.intValue,
              (1...maxTimeout).contains(seconds) else {
            return TimeInterval(defaultTimeout)
        }
        return TimeInterval(seconds)
    }

    static func retries(_ node: WorkflowNode) -> Int {
        guard let count = node.parameters[retryCount]?.intValue,
              (0...maxRetryCount).contains(count) else {
            return defaultRetryCount
        }
        return count
    }

    static func stopsSchedulingAfterFailure(_ node: WorkflowNode) -> Bool {
        node.parameters[failurePolicy]?.stringValue == failureStop
    }
}

enum WorkflowParameterLabels {
    static func name(_ key: String) -> String {
        switch key {
        case "instruction": "任务指令"
        case "max_pages": "最多读取页数"
        case "title": "产物标题"
        case "operator": "条件运算"
        case "expected": "比较值"
        case "model_profile_id": "模型配置 ID"
        case "dataset_id": "指定数据集 UUID（可选）"
        case "paper_ids": "指定论文 ID（可选）"
        case "max_results": "最多返回条数"
        case "query": "查询词"
        case "smiles": "SMILES 结构"
        case "text": "文本内容"
        case "prompt": "等待提示"
        case "allowed_materials": "允许补充的资料类型"
        case "delivery_type": "交付类型"
        case "requirements": "章节与要求"
        default: key
        }
    }

    /// Parameters hidden from the run panel: execution policy and the model
    /// picker live in the node inspector, not in a pre-run confirmation.
    static let panelHiddenKeys: Set<String> = [
        WorkflowNodePolicy.timeoutSeconds,
        WorkflowNodePolicy.retryCount,
        WorkflowNodePolicy.failurePolicy,
        "model_profile_id"
    ]
}

enum WorkflowCanvasLayout {
    static let headerHeight: CGFloat = 34
    /// 折叠步骤卡的自然语言说明行。
    static let stepNoteHeight: CGFloat = 25
    /// 折叠卡底部"在下方插入一步"行。
    static let stepInsertHeight: CGFloat = 18
    static let verticalPadding: CGFloat = 5
    static let rowHeight: CGFloat = 24
    static let portRadius: CGFloat = 15

    static func portCenter(node: WorkflowNode, portID: String, isOutput: Bool) -> CGPoint? {
        if isOutput {
            guard let index = node.outputs.firstIndex(where: { $0.id == portID }) else { return nil }
            // 折叠卡只显示标题：所有输出端点收束到标题栏右侧，避免连线在空白区绕行。
            if node.isCollapsed {
                return CGPoint(
                    x: CGFloat(node.x + node.width - 15),
                    y: node.y + Double(headerHeight / 2)
                )
            }
            let row = node.inputs.count + index
            return CGPoint(
                x: CGFloat(node.x + node.width - 15),
                y: node.y + Double(headerHeight + verticalPadding + CGFloat(row) * rowHeight + rowHeight / 2)
            )
        } else {
            guard let index = node.inputs.firstIndex(where: { $0.id == portID }) else { return nil }
            if node.isCollapsed {
                return CGPoint(
                    x: CGFloat(node.x + 15),
                    y: node.y + Double(headerHeight / 2)
                )
            }
            return CGPoint(
                x: CGFloat(node.x + 15),
                y: node.y + Double(headerHeight + verticalPadding + CGFloat(index) * rowHeight + rowHeight / 2)
            )
        }
    }

    /// Midpoint of the cubic bezier used by WorkflowEdgeShape, so UI anchors
    /// (insert-node button, popover) sit exactly on the visible curve.
    static func edgeMidpoint(_ start: CGPoint, _ end: CGPoint) -> CGPoint {
        let delta = max(45, abs(end.x - start.x) * 0.45)
        let control1 = CGPoint(x: start.x + delta, y: start.y)
        let control2 = CGPoint(x: end.x - delta, y: end.y)
        return CGPoint(
            x: (start.x + 3 * control1.x + 3 * control2.x + end.x) / 8,
            y: (start.y + 3 * control1.y + 3 * control2.y + end.y) / 8
        )
    }

    static func inputPort(at point: CGPoint, workflow: ResearchWorkflow, scale: Double, offset: CGSize) -> (nodeID: UUID, portID: String)? {
        var best: (nodeID: UUID, portID: String, distance: CGFloat)?
        // Scan topmost card first; strict < keeps the upper port on ties so a
        // covered port resolves to whichever card the user actually sees.
        for node in workflow.nodes.reversed() where !node.isCollapsed {
            for input in node.inputs.reversed() {
                guard let center = portCenter(node: node, portID: input.id, isOutput: false) else { continue }
                let screen = CGPoint(
                    x: center.x * scale + offset.width,
                    y: center.y * scale + offset.height
                )
                let distance = hypot(screen.x - point.x, screen.y - point.y)
                if distance <= CGFloat(portRadius), distance < (best?.distance ?? .infinity) {
                    best = (node.id, input.id, distance)
                }
            }
        }
        return best.map { (nodeID: $0.nodeID, portID: $0.portID) }
    }
}

struct WorkflowEdge: Identifiable, Codable, Equatable {
    var id: UUID
    var sourceNodeID: UUID
    var sourcePortID: String
    var targetNodeID: UUID
    var targetPortID: String

    init(id: UUID = UUID(), sourceNodeID: UUID, sourcePortID: String, targetNodeID: UUID, targetPortID: String) {
        self.id = id
        self.sourceNodeID = sourceNodeID
        self.sourcePortID = sourcePortID
        self.targetNodeID = targetNodeID
        self.targetPortID = targetPortID
    }
}

enum WorkflowGroupBoundary: String, Codable, CaseIterable, Identifiable {
    case parallel
    case serial

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .parallel: "组内可并行"
        case .serial: "组内串行"
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .parallel
    }
}

struct WorkflowGroup: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var nodeIDs: [UUID]
    var tint: String
    /// Visual grouping remains the default; only an explicit serial boundary
    /// adds execution dependencies.
    var executionBoundary: WorkflowGroupBoundary

    init(
        id: UUID = UUID(),
        title: String,
        nodeIDs: [UUID],
        tint: String,
        executionBoundary: WorkflowGroupBoundary = .parallel
    ) {
        self.id = id
        self.title = title
        self.nodeIDs = nodeIDs
        self.tint = tint
        self.executionBoundary = executionBoundary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "分组"
        nodeIDs = try container.decodeIfPresent([UUID].self, forKey: .nodeIDs) ?? []
        tint = try container.decodeIfPresent(String.self, forKey: .tint) ?? "gray"
        executionBoundary = try container.decodeIfPresent(WorkflowGroupBoundary.self, forKey: .executionBoundary) ?? .parallel
    }
}

struct WorkflowAnnotation: Identifiable, Codable, Equatable {
    var id: UUID
    var text: String
    var x: Double
    var y: Double
    var width: Double
    /// Ordinary notes never affect execution unless explicitly enabled.
    var isExecutionConstraint: Bool
    var targetNodeIDs: [UUID]
    var targetGroupIDs: [UUID]

    init(
        id: UUID = UUID(),
        text: String,
        x: Double,
        y: Double,
        width: Double,
        isExecutionConstraint: Bool = false,
        targetNodeIDs: [UUID] = [],
        targetGroupIDs: [UUID] = []
    ) {
        self.id = id
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.isExecutionConstraint = isExecutionConstraint
        self.targetNodeIDs = targetNodeIDs
        self.targetGroupIDs = targetGroupIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        x = try container.decodeIfPresent(Double.self, forKey: .x) ?? 0
        y = try container.decodeIfPresent(Double.self, forKey: .y) ?? 0
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 190
        isExecutionConstraint = try container.decodeIfPresent(Bool.self, forKey: .isExecutionConstraint) ?? false
        targetNodeIDs = try container.decodeIfPresent([UUID].self, forKey: .targetNodeIDs) ?? []
        targetGroupIDs = try container.decodeIfPresent([UUID].self, forKey: .targetGroupIDs) ?? []
    }
}

struct WorkflowViewport: Codable, Equatable {
    var scale: Double
    var offsetX: Double
    var offsetY: Double

    static let initial = WorkflowViewport(scale: 0.85, offsetX: 40, offsetY: 30)
}

struct ResearchWorkflow: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var projectID: UUID?
    var nodes: [WorkflowNode]
    var edges: [WorkflowEdge]
    var groups: [WorkflowGroup]
    var annotations: [WorkflowAnnotation]
    var viewport: WorkflowViewport
    var createdAt: Date
    var updatedAt: Date
    var version: Int

    init(
        id: UUID = UUID(),
        name: String = "未命名工作流",
        projectID: UUID? = nil,
        nodes: [WorkflowNode] = [],
        edges: [WorkflowEdge] = [],
        groups: [WorkflowGroup] = [],
        annotations: [WorkflowAnnotation] = [],
        viewport: WorkflowViewport = .initial,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        version: Int = 1
    ) {
        self.id = id
        self.name = name
        self.projectID = projectID
        self.nodes = nodes
        self.edges = edges
        self.groups = groups
        self.annotations = annotations
        self.viewport = viewport
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.version = version
    }

    func node(_ id: UUID) -> WorkflowNode? {
        nodes.first { $0.id == id }
    }
}

struct WorkflowTable: Codable, Equatable {
    var headers: [String]
    var rows: [[String]]
    var totalRowCount: Int
    var truncated: Bool

    init(headers: [String], rows: [[String]], totalRowCount: Int? = nil, truncated: Bool = false) {
        self.headers = headers
        self.rows = rows
        self.totalRowCount = totalRowCount ?? rows.count
        self.truncated = truncated
    }
}

struct WorkflowFileRef: Codable, Equatable, Identifiable {
    var id: UUID
    var relativePath: String
    var fileName: String
    var byteCount: Int
    var uniformTypeIdentifier: String?

    init(id: UUID = UUID(), relativePath: String, fileName: String, byteCount: Int, uniformTypeIdentifier: String? = nil) {
        self.id = id
        self.relativePath = relativePath
        self.fileName = fileName
        self.byteCount = byteCount
        self.uniformTypeIdentifier = uniformTypeIdentifier
    }
}

enum WorkflowPayload: Codable, Equatable {
    case text(String)
    case markdown(String)
    case table(WorkflowTable)
    case citations([Citation])
    case paperRefs([UUID])
    case datasetRefs([UUID])
    case fileRefs([WorkflowFileRef])
    case json(String)
    case boolean(Bool)
    case number(Double)
    case none

    var kind: WorkflowValueKind {
        switch self {
        case .text: .text
        case .markdown: .markdown
        case .table: .table
        case .citations: .citations
        case .paperRefs: .paperRefs
        case .datasetRefs: .datasetRefs
        case .fileRefs: .fileRefs
        case .json: .json
        case .boolean: .boolean
        case .number: .number
        case .none: .none
        }
    }

    var textContent: String? {
        switch self {
        case .text(let value), .markdown(let value), .json(let value): value
        case .boolean(let value): value ? "true" : "false"
        case .number(let value): String(value)
        default: nil
        }
    }

    var summary: String {
        switch self {
        case .text(let value), .markdown(let value), .json(let value):
            let compact = value.replacingOccurrences(of: "\n", with: " ")
            return String(compact.prefix(120))
        case .table(let table):
            return "\(table.totalRowCount) 行 · \(table.headers.count) 列"
        case .citations(let items):
            return "\(items.count) 条引用"
        case .paperRefs(let ids):
            return "\(ids.count) 篇论文"
        case .datasetRefs(let ids):
            return "\(ids.count) 个数据集"
        case .fileRefs(let files):
            return "\(files.count) 个文件"
        case .boolean(let value):
            return value ? "true" : "false"
        case .number(let value):
            return String(format: "%.6g", value)
        case .none:
            return "无输出"
        }
    }
}

struct WorkflowValueSource: Codable, Equatable {
    var runID: UUID
    var nodeID: UUID
    var portID: String
    var date: Date
}

struct WorkflowValue: Identifiable, Codable, Equatable {
    var id: UUID
    var payload: WorkflowPayload
    var source: WorkflowValueSource?

    var kind: WorkflowValueKind { payload.kind }
    var summary: String { payload.summary }

    init(id: UUID = UUID(), payload: WorkflowPayload, source: WorkflowValueSource? = nil) {
        self.id = id
        self.payload = payload
        self.source = source
    }
}

enum WorkflowRunStatus: String, Codable {
    case queued
    case running
    case succeeded
    case failed
    case cancelled
    case interrupted

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .interrupted
    }
}

enum WorkflowNodeStatus: String, Codable {
    case idle
    case queued
    case running
    case succeeded
    case failed
    case skipped
    case awaitingApproval
    case awaitingCheckpoint
    case cancelled
    case interrupted

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: value) ?? .interrupted
    }
}

struct WorkflowNodeRunState: Identifiable, Codable, Equatable {
    var id: UUID { nodeID }
    var nodeID: UUID
    var status: WorkflowNodeStatus
    var detail: String
    var startedAt: Date?
    var finishedAt: Date?
    var inputs: [String: WorkflowValue]
    var outputs: [String: WorkflowValue]
    var log: [String]
    var error: String?
    var cacheHit: Bool
    var cacheKey: String?
    var contextPacket: AgentContextPacket?
    var checkpoint: WorkflowCheckpointRecord?
    /// For reused/preserved outputs this points at the run that actually wrote
    /// the files. `WorkflowValue.source.runID` remains the current attempt for
    /// provenance in injected upstream context.
    var outputOriginRunID: UUID?
    var preservedOutOfScope: Bool

    init(
        nodeID: UUID,
        status: WorkflowNodeStatus = .queued,
        detail: String = "等待依赖",
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        inputs: [String: WorkflowValue] = [:],
        outputs: [String: WorkflowValue] = [:],
        log: [String] = [],
        error: String? = nil,
        cacheHit: Bool = false,
        cacheKey: String? = nil,
        contextPacket: AgentContextPacket? = nil,
        checkpoint: WorkflowCheckpointRecord? = nil,
        outputOriginRunID: UUID? = nil,
        preservedOutOfScope: Bool = false
    ) {
        self.nodeID = nodeID
        self.status = status
        self.detail = detail
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.inputs = inputs
        self.outputs = outputs
        self.log = log
        self.error = error
        self.cacheHit = cacheHit
        self.cacheKey = cacheKey
        self.contextPacket = contextPacket
        self.checkpoint = checkpoint
        self.outputOriginRunID = outputOriginRunID
        self.preservedOutOfScope = preservedOutOfScope
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nodeID = try container.decode(UUID.self, forKey: .nodeID)
        status = try container.decode(WorkflowNodeStatus.self, forKey: .status)
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        finishedAt = try container.decodeIfPresent(Date.self, forKey: .finishedAt)
        inputs = try container.decodeIfPresent([String: WorkflowValue].self, forKey: .inputs) ?? [:]
        outputs = try container.decodeIfPresent([String: WorkflowValue].self, forKey: .outputs) ?? [:]
        log = try container.decodeIfPresent([String].self, forKey: .log) ?? []
        error = try container.decodeIfPresent(String.self, forKey: .error)
        cacheHit = try container.decodeIfPresent(Bool.self, forKey: .cacheHit) ?? false
        cacheKey = try container.decodeIfPresent(String.self, forKey: .cacheKey)
        contextPacket = try container.decodeIfPresent(AgentContextPacket.self, forKey: .contextPacket)
        checkpoint = try container.decodeIfPresent(WorkflowCheckpointRecord.self, forKey: .checkpoint)
        outputOriginRunID = try container.decodeIfPresent(UUID.self, forKey: .outputOriginRunID)
        preservedOutOfScope = try container.decodeIfPresent(Bool.self, forKey: .preservedOutOfScope) ?? false
    }
}

struct WorkflowRun: Identifiable, Codable, Equatable {
    var id: UUID
    var workflowID: UUID
    var workflowName: String
    var projectID: UUID?
    var status: WorkflowRunStatus
    var startedAt: Date
    var finishedAt: Date?
    var workflowSnapshot: ResearchWorkflow
    var nodeStates: [WorkflowNodeRunState]
    var error: String?
    /// Set only for continuation/retry attempts. The original run is immutable
    /// after it reaches a terminal state and remains the cache/audit anchor.
    var parentRunID: UUID?
    var rootRunID: UUID?
    var reason: String?
    var affectedNodeIDs: [UUID]
    var events: [WorkflowRunEvent]

    init(
        id: UUID = UUID(),
        workflow: ResearchWorkflow,
        status: WorkflowRunStatus = .queued,
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        nodeStates: [WorkflowNodeRunState] = [],
        error: String? = nil,
        parentRunID: UUID? = nil,
        rootRunID: UUID? = nil,
        reason: String? = nil,
        affectedNodeIDs: [UUID] = [],
        events: [WorkflowRunEvent] = []
    ) {
        self.id = id
        self.workflowID = workflow.id
        self.workflowName = workflow.name
        self.projectID = workflow.projectID
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.workflowSnapshot = workflow
        self.nodeStates = nodeStates
        self.error = error
        self.parentRunID = parentRunID
        self.rootRunID = rootRunID ?? parentRunID
        self.reason = reason
        self.affectedNodeIDs = affectedNodeIDs
        self.events = events
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        workflowID = try container.decode(UUID.self, forKey: .workflowID)
        workflowName = try container.decodeIfPresent(String.self, forKey: .workflowName) ?? "未命名工作流"
        projectID = try container.decodeIfPresent(UUID.self, forKey: .projectID)
        status = try container.decode(WorkflowRunStatus.self, forKey: .status)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date(timeIntervalSince1970: 0)
        finishedAt = try container.decodeIfPresent(Date.self, forKey: .finishedAt)
        workflowSnapshot = try container.decode(ResearchWorkflow.self, forKey: .workflowSnapshot)
        nodeStates = try container.decodeIfPresent([WorkflowNodeRunState].self, forKey: .nodeStates) ?? []
        error = try container.decodeIfPresent(String.self, forKey: .error)
        parentRunID = try container.decodeIfPresent(UUID.self, forKey: .parentRunID)
        rootRunID = try container.decodeIfPresent(UUID.self, forKey: .rootRunID)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        affectedNodeIDs = try container.decodeIfPresent([UUID].self, forKey: .affectedNodeIDs) ?? []
        events = try container.decodeIfPresent([WorkflowRunEvent].self, forKey: .events) ?? []
    }

    mutating func upsert(_ state: WorkflowNodeRunState) {
        if let index = nodeStates.firstIndex(where: { $0.nodeID == state.nodeID }) {
            nodeStates[index] = state
        } else {
            nodeStates.append(state)
        }
    }

    func state(for nodeID: UUID) -> WorkflowNodeRunState? {
        nodeStates.first { $0.nodeID == nodeID }
    }
}

enum WorkflowJSON {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(timestampFormatter.string(from: date))
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = timestampFormatter.date(from: value) { return date }
            if let date = legacyFormatter.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "无法识别工作流日期：\(value)")
        }
        return decoder
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let legacyFormatter = ISO8601DateFormatter()
}

struct WorkflowRunSummary: Identifiable, Codable, Equatable {
    var id: UUID
    var workflowID: UUID
    var workflowName: String
    var status: WorkflowRunStatus
    var startedAt: Date
    var finishedAt: Date?
    var parentRunID: UUID?
    var rootRunID: UUID?
    var reason: String?
    var completedNodeCount: Int
    var totalNodeCount: Int

    init(
        id: UUID,
        workflowID: UUID,
        workflowName: String,
        status: WorkflowRunStatus,
        startedAt: Date,
        finishedAt: Date?,
        parentRunID: UUID? = nil,
        rootRunID: UUID? = nil,
        reason: String? = nil,
        completedNodeCount: Int = 0,
        totalNodeCount: Int = 0
    ) {
        self.id = id
        self.workflowID = workflowID
        self.workflowName = workflowName
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.parentRunID = parentRunID
        self.rootRunID = rootRunID
        self.reason = reason
        self.completedNodeCount = completedNodeCount
        self.totalNodeCount = totalNodeCount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        workflowID = try container.decode(UUID.self, forKey: .workflowID)
        workflowName = try container.decodeIfPresent(String.self, forKey: .workflowName) ?? "未命名工作流"
        status = try container.decode(WorkflowRunStatus.self, forKey: .status)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date(timeIntervalSince1970: 0)
        finishedAt = try container.decodeIfPresent(Date.self, forKey: .finishedAt)
        parentRunID = try container.decodeIfPresent(UUID.self, forKey: .parentRunID)
        rootRunID = try container.decodeIfPresent(UUID.self, forKey: .rootRunID)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        completedNodeCount = try container.decodeIfPresent(Int.self, forKey: .completedNodeCount) ?? 0
        totalNodeCount = try container.decodeIfPresent(Int.self, forKey: .totalNodeCount) ?? 0
    }
}

struct WorkflowStateSnapshot: Codable {
    var version = 1
    var workflows: [ResearchWorkflow] = []
    var selectedWorkflowID: UUID?
    var runSummaries: [WorkflowRunSummary] = []
}

enum WorkflowBranchAnalyzer {
    static func branches(in workflow: ResearchWorkflow) -> [[UUID]] {
        let levels = WorkflowGraph.topologicalLevels(workflow: workflow) ?? [workflow.nodes]
        let sourceNodes = workflow.nodes.filter { node in
            !workflow.edges.contains { $0.targetNodeID == node.id }
        }
        if sourceNodes.count >= 2 {
            return sourceNodes.map { source in
                collectDescendants(from: source.id, workflow: workflow, levels: levels)
            }
        }
        if let condition = workflow.nodes.first(where: { $0.kind == "condition" }) {
            let outgoing = workflow.edges.filter { $0.sourceNodeID == condition.id }
            let ports = Array(Set(outgoing.map(\.sourcePortID))).sorted()
            return ports.map { port in
                let starts = outgoing.filter { $0.sourcePortID == port }.map(\.targetNodeID)
                return starts.flatMap { collectDescendants(from: $0, workflow: workflow, levels: levels) }.uniqued()
            }
        }
        return [workflow.nodes.map(\.id)]
    }

    private static func collectDescendants(from id: UUID, workflow: ResearchWorkflow, levels: [[WorkflowNode]]) -> [UUID] {
        var result: [UUID] = []
        var queue = [id]
        var visited = Set<UUID>()
        while let current = queue.first {
            queue.removeFirst()
            guard visited.insert(current).inserted else { continue }
            result.append(current)
            queue.append(contentsOf: workflow.edges.filter { $0.sourceNodeID == current }.map(\.targetNodeID))
        }
        return result
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

struct WorkflowValidationIssue: Identifiable, Equatable {
    var id = UUID()
    var nodeID: UUID?
    var edgeID: UUID?
    var message: String
}
