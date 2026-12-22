import Foundation
import CryptoKit
import CoreFoundation

enum AgentCanvasError: LocalizedError, Equatable {
    case noWorkflow
    case workflowNotFound(UUID)
    case workflowSelectionRequired
    case unknownNode(String)
    case ambiguousNode(String)
    case invalidArguments(String)
    case duplicateNodeID(String)
    case duplicateEdgeID(String)
    case missingNode(UUID)
    case missingPort(nodeID: UUID, portID: String, isOutput: Bool)
    case portTypeMismatch(String)
    case duplicateInputConnection(String)
    case cycle
    case unregisteredNodeType(String)
    case unavailableNodeType(String)
    case noChanges
    case externalModification
    case proposalMismatch
    case planStepConflict(String)
    case ledgerUnavailable(String)
    case storeUnavailable(String)
    case commitFailed(rollbackSaveSucceeded: Bool)
    case commitLedgerFailed(rollbackSaveSucceeded: Bool)

    var errorDescription: String? {
        switch self {
        case .noWorkflow: "当前没有可读取的工作流。"
        case .workflowNotFound(let id): "找不到工作流 \(id.uuidString)。"
        case .workflowSelectionRequired: "未指定工作流，且当前没有唯一选中的工作流。"
        case .unknownNode(let value): "找不到节点“\(value)”；请使用节点 UUID 或唯一标题。"
        case .ambiguousNode(let value): "节点标题“\(value)”不唯一，请改用节点 UUID。"
        case .invalidArguments(let message): "画布参数无效：\(message)"
        case .duplicateNodeID(let id): "节点 ID 重复：\(id)"
        case .duplicateEdgeID(let id): "连线 ID 重复：\(id)"
        case .missingNode(let id): "连线引用的节点 \(id.uuidString) 不存在。"
        case .missingPort(let nodeID, let portID, let isOutput):
            "节点 \(nodeID.uuidString) 不存在\(isOutput ? "输出" : "输入")端口 \(portID)。"
        case .portTypeMismatch(let message): "连线端口类型不匹配：\(message)"
        case .duplicateInputConnection(let message): "输入端口已有上游且不允许多条连线：\(message)"
        case .cycle: "这条依赖会形成环路，已拒绝。"
        case .unregisteredNodeType(let kind): "节点类型尚未注册：\(kind)"
        case .unavailableNodeType(let kind): "节点类型尚未开放：\(kind)"
        case .noChanges: "提案没有实际变化。"
        case .externalModification: "画布在提案后已被修改或版本变化；为避免覆盖，本次提交已中止，请重新生成提案。"
        case .proposalMismatch: "提案操作与已批准的画布快照不一致，未写入。"
        case .planStepConflict(let key): "计划步骤 \(key) 已成功提交过另一份画布变更；已拒绝覆盖。"
        case .ledgerUnavailable(let message): "画布幂等记录不可用，已停止写入：\(message)"
        case .storeUnavailable(let message): "工作区 Store 当前不可写：\(message)"
        case .commitFailed(let rollbackSaveSucceeded):
            rollbackSaveSucceeded
                ? "画布保存失败，已恢复提交前的内存与已保存快照。"
                : "画布保存失败，已恢复内存中的节点；磁盘采用原子写入，请重新打开工作区确认旧快照。"
        case .commitLedgerFailed(let rollbackSaveSucceeded):
            rollbackSaveSucceeded
                ? "画布幂等记录保存失败，已恢复提交前的画布快照，未保留本次变更。"
                : "画布幂等记录保存失败，且画布回滚失败；请停止重试并检查工作区磁盘快照。"
        }
    }
}

enum AgentCanvasOperation: Codable, Equatable {
    case addNode(WorkflowNode)
    case updateNode(before: WorkflowNode, after: WorkflowNode)
    case addEdge(WorkflowEdge)
}

struct AgentCanvasProposal: Codable, Equatable {
    let id: UUID
    let toolCallID: String
    let planStepID: String?
    let workflowID: UUID
    let baseVersion: Int
    let baseFingerprint: String
    let afterFingerprint: String
    let afterUpdatedAt: Date
    let requestFingerprint: String
    let operations: [AgentCanvasOperation]
    let summary: String
    let createdAt: Date

    var reviewText: String {
        var lines = [summary]
        for operation in operations {
            switch operation {
            case .addNode(let node):
                lines.append("+ 节点：\(node.title) [\(node.kind)] · \(node.id.uuidString)")
            case .updateNode(let before, let after):
                var changes: [String] = []
                if before.title != after.title { changes.append("标题 \(before.title) → \(after.title)") }
                if before.kind != after.kind { changes.append("类型 \(before.kind) → \(after.kind)") }
                if before.parameters != after.parameters { changes.append("参数更新") }
                if before.x != after.x || before.y != after.y || before.width != after.width { changes.append("布局更新") }
                if before.isCollapsed != after.isCollapsed { changes.append("折叠状态更新") }
                lines.append("~ 节点：\(after.title) · \(changes.joined(separator: "，"))")
            case .addEdge(let edge):
                lines.append("+ 连线：\(edge.sourceNodeID.uuidString):\(edge.sourcePortID) → \(edge.targetNodeID.uuidString):\(edge.targetPortID)")
            }
        }
        lines.append("批准前不会写入；提交时会再次检查版本与外部修改。")
        return lines.joined(separator: "\n")
    }
}

struct AgentCanvasLedgerSnapshot: Codable, Equatable {
    var version: Int = 1
    var byPlanStep: [String: String] = [:]
    var byProposal: [String: String] = [:]
}

/// Durable idempotency records live under `.labcrew`, never beside user canvas
/// content. A corrupt file is quarantined and makes further writes fail closed
/// until a new store is opened; it is never silently treated as empty.
@MainActor
final class AgentCanvasCommitLedger {
    private(set) var byPlanStep: [String: String] = [:]
    private(set) var byProposal: [UUID: String] = [:]
    private let fileURL: URL?
    private let paths: WorkspacePaths?
    private var loadFailure: String?
    var saveFailure: Error?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(store: WorkflowStore? = nil) {
        guard let store else {
            fileURL = nil
            paths = nil
            encoder = JSONEncoder()
            decoder = JSONDecoder()
            return
        }
        let base = store.supportDirectory
        fileURL = base.appendingPathComponent(".labcrew", isDirectory: true)
            .appendingPathComponent("canvas-commit-ledger.json")
        paths = try? WorkspacePaths(root: base, createDirectories: false)
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        decoder = JSONDecoder()
        load()
    }

    func planStepFingerprint(_ key: String) throws -> String? {
        try ensureUsable()
        return byPlanStep[key]
    }

    func proposalFingerprint(_ id: UUID) throws -> String? {
        try ensureUsable()
        return byProposal[id]
    }

    func record(
        proposal: AgentCanvasProposal,
        planStepKey: String?,
        operationFingerprint: String
    ) throws {
        try ensureUsable()
        if let saveFailure { throw AgentCanvasError.ledgerUnavailable(saveFailure.localizedDescription) }
        var nextSteps = byPlanStep
        var nextProposals = byProposal
        nextProposals[proposal.id] = proposal.requestFingerprint
        if proposal.planStepID != nil, let planStepKey {
            nextSteps[planStepKey] = operationFingerprint
        }
        try persist(byPlanStep: nextSteps, byProposal: nextProposals)
        byPlanStep = nextSteps
        byProposal = nextProposals
    }

    func remove(proposalID: UUID, planStepKey: String?) throws {
        try ensureUsable()
        if let saveFailure { throw AgentCanvasError.ledgerUnavailable(saveFailure.localizedDescription) }
        var nextSteps = byPlanStep
        var nextProposals = byProposal
        nextProposals.removeValue(forKey: proposalID)
        if let planStepKey { nextSteps.removeValue(forKey: planStepKey) }
        guard nextSteps != byPlanStep || nextProposals != byProposal else { return }
        try persist(byPlanStep: nextSteps, byProposal: nextProposals)
        byPlanStep = nextSteps
        byProposal = nextProposals
    }

    private func ensureUsable() throws {
        if let loadFailure { throw AgentCanvasError.ledgerUnavailable(loadFailure) }
    }

    private func load() {
        guard let fileURL else { return }
        let manager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        var directoryInfo = stat()
        if lstat(directory.path, &directoryInfo) == 0 {
            guard (directoryInfo.st_mode & S_IFMT) == S_IFDIR else {
                loadFailure = ".labcrew 是符号链接或非普通目录，拒绝读取 ledger"
                return
            }
        } else if errno == ENOENT {
            return
        } else {
            loadFailure = "无法安全访问 .labcrew：\(String(cString: strerror(errno)))"
            return
        }
        if let paths {
            do { try paths.validateRootIdentity() } catch {
                loadFailure = "工作区根身份无效，拒绝读取 ledger"
                return
            }
        }
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else {
            if errno == ELOOP || (info.st_mode & S_IFMT) == S_IFLNK {
                loadFailure = "ledger 路径是符号链接或无法安全访问"
            }
            return
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            loadFailure = "ledger 不是普通文件"
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let snapshot = try decoder.decode(AgentCanvasLedgerSnapshot.self, from: data)
            guard snapshot.version == 1 else {
                throw AgentCanvasError.invalidArguments("不支持的 ledger 版本 \(snapshot.version)")
            }
            byPlanStep = snapshot.byPlanStep
            var loadedProposals: [UUID: String] = [:]
            for (key, value) in snapshot.byProposal {
                guard let uuid = UUID(uuidString: key) else {
                    throw AgentCanvasError.invalidArguments("ledger 含无效 proposal UUID")
                }
                // UUID strings are case-insensitive. Check before inserting:
                // Dictionary(uniqueKeysWithValues:) would trap on two spellings
                // that normalize to the same UUID and bypass quarantine.
                guard loadedProposals[uuid] == nil else {
                    throw AgentCanvasError.invalidArguments("ledger 含重复 proposal UUID")
                }
                loadedProposals[uuid] = value
            }
            byProposal = loadedProposals
        } catch {
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let quarantine = fileURL.deletingLastPathComponent()
                .appendingPathComponent("canvas-commit-ledger-corrupt-\(stamp).json")
            do {
                try manager.moveItem(at: fileURL, to: quarantine)
                loadFailure = "ledger 损坏，已隔离为 \(quarantine.lastPathComponent)；请重新生成画布提案"
            } catch {
                loadFailure = "ledger 损坏且隔离失败：\(error.localizedDescription)"
            }
        }
    }

    private func persist(byPlanStep: [String: String], byProposal: [UUID: String]) throws {
        guard let fileURL, let paths else {
            // In-memory ledgers are used only by isolated tests/previews.
            self.byPlanStep = byPlanStep
            self.byProposal = byProposal
            return
        }
        do {
            try paths.validateRootIdentity()
            let manager = FileManager.default
            let directory = fileURL.deletingLastPathComponent()
            var directoryInfo = stat()
            guard lstat(directory.path, &directoryInfo) == 0,
                  (directoryInfo.st_mode & S_IFMT) == S_IFDIR else {
                throw AgentCanvasError.invalidArguments(".labcrew 目录缺失或不是普通目录")
            }
            if FileManager.default.fileExists(atPath: fileURL.path) {
                var info = stat()
                guard lstat(fileURL.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                    throw AgentCanvasError.invalidArguments("ledger 已被符号链接或非普通文件替换")
                }
            }
            let snapshot = AgentCanvasLedgerSnapshot(
                byPlanStep: byPlanStep,
                byProposal: Dictionary(uniqueKeysWithValues: byProposal.map { ($0.key.uuidString, $0.value) })
            )
            let data = try encoder.encode(snapshot)
            // Finish every potentially failing operation on a temporary file
            // before rename. Once rename succeeds there is no chmod/IO step
            // that could report failure after the durable ledger changed.
            let temporary = directory.appendingPathComponent(
                "canvas-commit-ledger-\(UUID().uuidString).tmp"
            )
            defer { try? manager.removeItem(at: temporary) }
            try data.write(to: temporary)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, fileURL.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch let error as AgentCanvasError {
            throw AgentCanvasError.ledgerUnavailable(error.localizedDescription)
        } catch {
            throw AgentCanvasError.ledgerUnavailable(error.localizedDescription)
        }
    }
}

/// Read-only canvas snapshots plus an approved-proposal write path.
/// The type never presents UI and never reads arbitrary artifact contents.
@MainActor
struct AgentCanvasTools {
    let store: WorkflowStore
    let workflowID: UUID?
    let currentRunID: UUID?
    let currentRun: WorkflowRun?
    let registry: WorkflowNodeRegistry
    var maxOutputCharacters: Int

    static var toolDefinitions: [ModelToolDefinition] {
        [
            ModelToolDefinition(
                name: "canvas_describe",
                description: "读取当前画布的节点、连线、端口、最近运行状态和产物定位；只读。",
                parametersJSON: #"{"type":"object","properties":{"workflow_id":{"type":"string"}},"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "canvas_read_node",
                description: "按节点 UUID 或唯一标题读取单个节点的输入输出、日志摘要和产物；只读。",
                parametersJSON: #"{"type":"object","properties":{"node":{"type":"string"},"node_id":{"type":"string"}},"required":["node"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "canvas_propose",
                description: "提出新增/更新节点或连线的画布变更。只生成 diff，用户批准后才写入；支持 plan_step_id 幂等。",
                parametersJSON: #"{"type":"object","properties":{"workflow_id":{"type":"string"},"plan_step_id":{"type":"string"},"nodes":{"type":"array","description":"新增或更新节点；用 operation=add/update 或 add_nodes/update_nodes 区分"},"edges":{"type":"array","description":"新增依赖边；可只提交 edges"}},"required":[],"additionalProperties":false}"#
            )
        ]
    }

    static func isCanvasTool(_ name: String) -> Bool {
        ["canvas_describe", "canvas_read_node", "canvas_propose"].contains(name)
    }

    private let ledger: AgentCanvasCommitLedger
    private let maxDescribeNodes = 80
    private let maxDescribeEdges = 160
    private let maxArtifactsPerNode = 12
    private let maxLogLines = 20
    private let maxLogLineCharacters = 500
    private let maxTextOutputCharacters = 2_000
    private let workspacePaths: WorkspacePaths?

    init(
        store: WorkflowStore,
        workflowID: UUID? = nil,
        currentRunID: UUID? = nil,
        currentRun: WorkflowRun? = nil,
        registry: WorkflowNodeRegistry = .shared,
        maxOutputCharacters: Int = 24_000,
        ledger: AgentCanvasCommitLedger? = nil
    ) {
        self.store = store
        self.workflowID = workflowID
        self.currentRunID = currentRunID
        self.currentRun = currentRun
        self.registry = registry
        self.maxOutputCharacters = max(2_000, maxOutputCharacters)
        self.ledger = ledger ?? AgentCanvasCommitLedger(store: store)
        self.workspacePaths = try? WorkspacePaths(root: store.supportDirectory, createDirectories: false)
    }

    init(
        workflowStore: WorkflowStore,
        workflowID: UUID? = nil,
        currentRunID: UUID? = nil,
        currentRun: WorkflowRun? = nil,
        registry: WorkflowNodeRegistry = .shared,
        maxOutputCharacters: Int = 24_000
    ) {
        self.init(
            store: workflowStore,
            workflowID: workflowID,
            currentRunID: currentRunID,
            currentRun: currentRun,
            registry: registry,
            maxOutputCharacters: maxOutputCharacters
        )
    }

    // MARK: - Reading

    func describe() throws -> String {
        let workflow = try resolveWorkflow(id: nil)
        let run = latestRun(for: workflow)
        let states = Dictionary(uniqueKeysWithValues: (run?.nodeStates ?? []).map { ($0.nodeID, $0) })
        let nodeCount = workflow.nodes.count
        let edgeCount = workflow.edges.count
        let selectedNodes = Array(workflow.nodes.prefix(maxDescribeNodes))
        let selectedNodeIDs = Set(selectedNodes.map(\.id))
        let selectedEdges = workflow.edges.filter { selectedNodeIDs.contains($0.sourceNodeID) && selectedNodeIDs.contains($0.targetNodeID) }

        let nodes: [[String: Any]] = selectedNodes.map { node in
            let state = states[node.id]
            let incoming = workflow.edges.filter { $0.targetNodeID == node.id }.map { edge -> [String: Any] in
                [
                    "edge_id": edge.id.uuidString,
                    "source_node_id": edge.sourceNodeID.uuidString,
                    "source_title": workflow.node(edge.sourceNodeID)?.title ?? "",
                    "source_port": edge.sourcePortID,
                    "target_port": edge.targetPortID
                ]
            }
            return [
                "id": node.id.uuidString,
                "title": node.title,
                "kind": node.kind,
                "type": node.kind,
                "status": state?.status.rawValue ?? WorkflowNodeStatus.idle.rawValue,
                "detail": clip(state?.detail ?? "", limit: 300).text,
                "x": node.x,
                "y": node.y,
                "width": node.width,
                "is_collapsed": node.isCollapsed,
                "inputs": node.inputs.map(portJSON),
                "outputs": node.outputs.map(portJSON),
                "dependencies": incoming,
                "artifacts": artifactJSON(state: state, runID: run?.id)
            ]
        }
        let edges: [[String: Any]] = selectedEdges.prefix(maxDescribeEdges).map { edge in
            [
                "id": edge.id.uuidString,
                "source_node_id": edge.sourceNodeID.uuidString,
                "source_port": edge.sourcePortID,
                "target_node_id": edge.targetNodeID.uuidString,
                "target_port": edge.targetPortID
            ]
        }
        let runJSON = latestRunJSON(workflow: workflow, run: run)
        let truncated = nodeCount > selectedNodes.count || edgeCount > selectedEdges.count || selectedEdges.count > maxDescribeEdges
        let object: [String: Any] = [
            "workflow": [
                "id": workflow.id.uuidString,
                "name": workflow.name,
                "version": workflow.version,
                "node_count": nodeCount,
                "edge_count": edgeCount
            ],
            "latest_run": runJSON ?? NSNull(),
            "nodes": nodes,
            "edges": edges,
            "truncated": truncated,
            "notice": truncated ? "仅返回有界画布子集；可用 read_node 查看单节点。" : ""
        ]
        let fallback: [String: Any] = [
            "workflow": ["id": workflow.id.uuidString, "name": workflow.name, "version": workflow.version],
            "node_count": nodeCount,
            "edge_count": edgeCount,
            "latest_run": runJSON?["status"] ?? NSNull(),
            "truncated": true,
            "notice": "快照过大；请使用 read_node(idOrName:) 按节点读取。"
        ]
        return try encodeBounded(object, fallback: fallback)
    }

    func readNode(idOrName: String) throws -> String {
        let workflow = try resolveWorkflow(id: nil)
        let node = try resolveNode(reference: idOrName, in: workflow)
        let run = latestRun(for: workflow)
        let state = run?.state(for: node.id)

        var values: [String: Any] = [:]
        let valueKeys = Set((state?.inputs ?? [:]).keys).union((state?.outputs ?? [:]).keys).sorted()
        for key in valueKeys {
            if let input = state?.inputs[key] {
                values["input:\(key)"] = valueJSON(input, runID: run?.id)
            }
            if let output = state?.outputs[key] {
                values["output:\(key)"] = valueJSON(output, runID: run?.id)
            }
        }

        let incoming = workflow.edges.filter { $0.targetNodeID == node.id }.map { edge in
            edgeJSON(edge, workflow: workflow, direction: "incoming")
        }
        let outgoing = workflow.edges.filter { $0.sourceNodeID == node.id }.map { edge in
            edgeJSON(edge, workflow: workflow, direction: "outgoing")
        }
        let allLogs = state?.log ?? []
        let logs = Array(allLogs.suffix(maxLogLines)).map { clip($0, limit: maxLogLineCharacters).text }
        let logTruncated = allLogs.count > logs.count
        let parameters = node.parameters.mapValues(parameterJSON)
        let sourcePlanStepID: Any = node.parameters[AgentPlanCanvasBridge.sourceStepParameter]?.stringValue ?? NSNull()
        let object: [String: Any] = [
            "workflow": ["id": workflow.id.uuidString, "name": workflow.name, "version": workflow.version],
            "node": [
                "id": node.id.uuidString,
                "title": node.title,
                "kind": node.kind,
                "type": node.kind,
                "x": node.x,
                "y": node.y,
                "width": node.width,
                "is_collapsed": node.isCollapsed,
                "source_plan_step_id": sourcePlanStepID,
                "parameters": parameters,
                "inputs": node.inputs.map(portJSON),
                "outputs": node.outputs.map(portJSON),
                "incoming_edges": incoming,
                "outgoing_edges": outgoing
            ],
            "run": run.map { ["id": $0.id.uuidString, "status": $0.status.rawValue] } ?? NSNull(),
            "state": [
                "status": state?.status.rawValue ?? WorkflowNodeStatus.idle.rawValue,
                "detail": clip(state?.detail ?? "", limit: 1_000).text,
                "error": clip(state?.error ?? "", limit: 2_000).text,
                "started_at": iso(state?.startedAt) ?? NSNull(),
                "finished_at": iso(state?.finishedAt) ?? NSNull(),
                "cache_hit": state?.cacheHit ?? false,
                "logs": logs,
                "logs_truncated": logTruncated,
                "values": values,
                "artifacts": artifactJSON(state: state, runID: run?.id)
            ]
        ]
        let fallback: [String: Any] = [
            "workflow_id": workflow.id.uuidString,
            "node_id": node.id.uuidString,
            "title": node.title,
            "status": state?.status.rawValue ?? WorkflowNodeStatus.idle.rawValue,
            "truncated": true,
            "notice": "节点详情过大；错误摘要：\(clip(state?.error ?? state?.detail ?? "", limit: 500).text)"
        ]
        return try encodeBounded(object, fallback: fallback)
    }

    // MARK: - Proposal parsing

    func proposeChanges(
        _ argumentsJSON: String,
        toolCallID: String? = nil,
        planStepID: String? = nil
    ) throws -> AgentCanvasProposal {
        guard let data = argumentsJSON.data(using: .utf8) else {
            throw AgentCanvasError.invalidArguments("arguments 必须是 UTF-8 JSON")
        }
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let arguments = raw as? [String: Any] else {
            throw AgentCanvasError.invalidArguments("顶层必须是 JSON 对象")
        }
        return try proposeChanges(arguments: arguments, toolCallID: toolCallID, planStepID: planStepID)
    }

    func proposeChanges(
        _ arguments: [String: Any],
        toolCallID: String? = nil,
        planStepID: String? = nil
    ) throws -> AgentCanvasProposal {
        try proposeChanges(arguments: arguments, toolCallID: toolCallID, planStepID: planStepID)
    }

    func proposeChanges(
        arguments: [String: Any],
        toolCallID: String? = nil,
        planStepID: String? = nil
    ) throws -> AgentCanvasProposal {
        let requestedWorkflowID = (arguments["workflow_id"] as? String).flatMap(UUID.init(uuidString:))
        if let raw = arguments["workflow_id"] as? String, requestedWorkflowID == nil {
            throw AgentCanvasError.invalidArguments("workflow_id 不是有效 UUID")
        }
        if let fixed = workflowID, let requested = requestedWorkflowID, fixed != requested {
            throw AgentCanvasError.invalidArguments("workflow_id 与当前画布不一致")
        }
        let workflow = try resolveWorkflow(id: requestedWorkflowID)
        let callID = nonEmpty(toolCallID)
            ?? nonEmpty(arguments["tool_call_id"] as? String)
            ?? nonEmpty(arguments["toolCallID"] as? String)
            ?? "canvas-\(UUID().uuidString)"
        let stepID = nonEmpty(planStepID)
            ?? nonEmpty(arguments["plan_step_id"] as? String)
            ?? nonEmpty(arguments["planStepID"] as? String)

        var graph = workflow
        let originalIDs = Set(graph.nodes.map(\.id))
        var referenceMap: [String: UUID] = [:]
        for node in graph.nodes {
            referenceMap[node.id.uuidString.lowercased()] = node.id
        }
        var operations: [AgentCanvasOperation] = []
        var addedNodeIDs = Set<UUID>()
        var changedNodeIDs = Set<UUID>()
        var typeCheckedNodeIDs = Set<UUID>()
        var addedEdgeIDs = Set<UUID>()
        var addedCount = 0
        var updatedCount = 0

        var nodeInputs: [(raw: [String: Any], forcedAction: String?)] = []
        try appendObjectArray(arguments["nodes"], to: &nodeInputs, forcedAction: nil, key: "nodes")
        try appendObjectArray(arguments["add_nodes"], to: &nodeInputs, forcedAction: "add", key: "add_nodes")
        try appendObjectArray(arguments["update_nodes"], to: &nodeInputs, forcedAction: "update", key: "update_nodes")

        for (nodeIndex, nodeInput) in nodeInputs.enumerated() {
            let raw = nodeInput.raw
            let forcedAction = nodeInput.forcedAction
            let reference = firstString(raw, keys: ["id", "node_id", "nodeID", "client_id", "clientID", "name", "node", "title"])
            let action = (forcedAction ?? firstString(raw, keys: ["operation", "action", "op"]) ?? "").lowercased()
            let isUpdate = action == "update" || action == "edit" || (action.isEmpty && reference.flatMap { try? resolveNodeID(reference: $0, in: graph, referenceMap: referenceMap) } != nil)
            if action == "delete" || action == "remove" {
                throw AgentCanvasError.invalidArguments("本批次只支持新增和更新节点，不支持删除")
            }

            if isUpdate {
                guard let reference, let targetID = try? resolveNodeID(reference: reference, in: graph, referenceMap: referenceMap),
                      let index = graph.nodes.firstIndex(where: { $0.id == targetID }) else {
                    throw AgentCanvasError.unknownNode(reference ?? "")
                }
                let before = graph.nodes[index]
                var after = before
                let newKind = firstString(raw, keys: ["kind", "type"])
                if let newKind, newKind != before.kind {
                    let definition = try registeredDefinition(for: newKind)
                    after.kind = newKind
                    after.inputs = definition.inputs
                    after.outputs = definition.outputs
                    typeCheckedNodeIDs.insert(after.id)
                }
                if let title = firstString(raw, keys: ["title", "name"]) {
                    after.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if after.title.isEmpty { throw AgentCanvasError.invalidArguments("节点标题不能为空") }
                }
                if let value = optionalDouble(raw["x"]) { after.x = value }
                if let value = optionalDouble(raw["y"]) { after.y = value }
                if let value = optionalDouble(raw["width"]) { after.width = value }
                if let value = raw["is_collapsed"] as? Bool ?? raw["isCollapsed"] as? Bool { after.isCollapsed = value }
                if let parameterObject = raw["parameters"] as? [String: Any] {
                    for (key, rawValue) in parameterObject {
                        if rawValue is NSNull {
                            after.parameters.removeValue(forKey: key)
                        } else if let value = try parseParameter(rawValue) {
                            after.parameters[key] = value
                        }
                    }
                }
                guard after != before else { continue }
                graph.nodes[index] = after
                referenceMap[after.id.uuidString.lowercased()] = after.id
                operations.append(.updateNode(before: before, after: after))
                changedNodeIDs.insert(after.id)
                updatedCount += 1
                continue
            }

            let kind = firstString(raw, keys: ["kind", "type"]) ?? ""
            let definition = try registeredDefinition(for: kind)
            let explicitID = reference.flatMap(UUID.init(uuidString:))
            if let explicitID, graph.nodes.contains(where: { $0.id == explicitID }) {
                throw AgentCanvasError.duplicateNodeID(explicitID.uuidString)
            }
            if let reference, referenceMap[reference.lowercased()] != nil {
                throw AgentCanvasError.duplicateNodeID(reference)
            }
            let nodeID = explicitID ?? deterministicUUID("\(workflow.id.uuidString)|\(stepID ?? callID)|node|\(nodeIndex)|\(reference ?? "")")
            guard !graph.nodes.contains(where: { $0.id == nodeID }) else {
                throw AgentCanvasError.duplicateNodeID(nodeID.uuidString)
            }
            let rightEdge = graph.nodes.map { $0.x + $0.width }.max() ?? 80
            let x = optionalDouble(raw["x"]) ?? rightEdge + 80
            let y = optionalDouble(raw["y"]) ?? (80 + Double(addedCount * 40))
            let title = firstString(raw, keys: ["title", "name"]) ?? definition.title
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentCanvasError.invalidArguments("节点标题不能为空")
            }
            var node = definition.makeNode(x: x, y: y, title: title)
            node.id = nodeID
            if let width = optionalDouble(raw["width"]) { node.width = width }
            if let collapsed = raw["is_collapsed"] as? Bool ?? raw["isCollapsed"] as? Bool { node.isCollapsed = collapsed }
            if let parameterObject = raw["parameters"] as? [String: Any] {
                for (key, rawValue) in parameterObject {
                    if rawValue is NSNull {
                        node.parameters.removeValue(forKey: key)
                    } else if let value = try parseParameter(rawValue) {
                        node.parameters[key] = value
                    }
                }
            }
            graph.nodes.append(node)
            referenceMap[nodeID.uuidString.lowercased()] = nodeID
            if let reference { referenceMap[reference.lowercased()] = nodeID }
            operations.append(.addNode(node))
            addedNodeIDs.insert(nodeID)
            typeCheckedNodeIDs.insert(nodeID)
            addedCount += 1
        }

        var edgeInputs: [(raw: [String: Any], forcedAction: String?)] = []
        try appendObjectArray(arguments["edges"], to: &edgeInputs, key: "edges")
        try appendObjectArray(arguments["add_edges"], to: &edgeInputs, key: "add_edges")
        for edgeInput in edgeInputs {
            let raw = edgeInput.raw
            let sourceReference = firstString(raw, keys: ["source", "source_node", "source_node_id", "sourceNodeID", "from"]) ?? ""
            let targetReference = firstString(raw, keys: ["target", "target_node", "target_node_id", "targetNodeID", "to"]) ?? ""
            let sourcePort = firstString(raw, keys: ["source_port", "source_port_id", "sourcePortID", "output"]) ?? ""
            let targetPort = firstString(raw, keys: ["target_port", "target_port_id", "targetPortID", "input"]) ?? ""
            guard !sourceReference.isEmpty, !targetReference.isEmpty, !sourcePort.isEmpty, !targetPort.isEmpty else {
                throw AgentCanvasError.invalidArguments("每条边必须提供 source、source_port、target、target_port")
            }
            let sourceID = try resolveNodeID(reference: sourceReference, in: graph, referenceMap: referenceMap)
            let targetID = try resolveNodeID(reference: targetReference, in: graph, referenceMap: referenceMap)
            let providedID = firstString(raw, keys: ["id", "edge_id", "edgeID"])
            let edgeID = providedID.flatMap(UUID.init(uuidString:)) ?? deterministicUUID(
                "\(workflow.id.uuidString)|\(stepID ?? callID)|edge|\(sourceID)|\(sourcePort)|\(targetID)|\(targetPort)|\(providedID ?? "")"
            )
            guard !graph.edges.contains(where: { $0.id == edgeID }) else {
                throw AgentCanvasError.duplicateEdgeID(edgeID.uuidString)
            }
            let edge = WorkflowEdge(
                id: edgeID,
                sourceNodeID: sourceID,
                sourcePortID: sourcePort,
                targetNodeID: targetID,
                targetPortID: targetPort
            )
            graph.edges.append(edge)
            operations.append(.addEdge(edge))
            addedEdgeIDs.insert(edgeID)
        }

        guard !operations.isEmpty else { throw AgentCanvasError.noChanges }
        try validate(
            graph,
            typeCheckedNodeIDs: typeCheckedNodeIDs,
            affectedNodeIDs: changedNodeIDs.union(addedNodeIDs),
            addedEdgeIDs: addedEdgeIDs
        )

        let baseFingerprint = try fingerprint(workflow)
        graph.version = workflow.version + 1
        let updatedAt = Date()
        graph.updatedAt = updatedAt
        let afterFingerprint = try fingerprint(graph)
        let summary = "画布提案：新增 \(addedCount) 个节点，更新 \(updatedCount) 个节点，新增 \(addedEdgeIDs.count) 条边；尚未写入。"
        let requestFingerprint = try requestFingerprint(
            workflowID: workflow.id,
            baseVersion: workflow.version,
            baseFingerprint: baseFingerprint,
            afterFingerprint: afterFingerprint,
            operations: operations
        )
        return AgentCanvasProposal(
            id: UUID(),
            toolCallID: callID,
            planStepID: stepID,
            workflowID: workflow.id,
            baseVersion: workflow.version,
            baseFingerprint: baseFingerprint,
            afterFingerprint: afterFingerprint,
            afterUpdatedAt: updatedAt,
            requestFingerprint: requestFingerprint,
            operations: operations,
            summary: summary,
            createdAt: Date()
        )
    }

    // MARK: - Commit

    @discardableResult
    func commit(_ proposal: AgentCanvasProposal) throws -> String {
        let key = planStepKey(proposal)
        let expectedRequestFingerprint = try requestFingerprint(
            workflowID: proposal.workflowID,
            baseVersion: proposal.baseVersion,
            baseFingerprint: proposal.baseFingerprint,
            afterFingerprint: proposal.afterFingerprint,
            operations: proposal.operations
        )
        guard expectedRequestFingerprint == proposal.requestFingerprint else {
            throw AgentCanvasError.proposalMismatch
        }
        let operationFingerprint = try operationFingerprint(
            workflowID: proposal.workflowID,
            operations: proposal.operations
        )
        let previousProposalFingerprint = try ledger.proposalFingerprint(proposal.id)
        if let previous = previousProposalFingerprint {
            guard previous == proposal.requestFingerprint else { throw AgentCanvasError.proposalMismatch }
        }
        let previousPlanStepFingerprint = try key.flatMap { try ledger.planStepFingerprint($0) }
        if let stepID = proposal.planStepID,
           let previous = previousPlanStepFingerprint, previous != operationFingerprint {
            throw AgentCanvasError.planStepConflict(stepID)
        }

        guard let index = store.snapshot.workflows.firstIndex(where: { $0.id == proposal.workflowID }) else {
            throw AgentCanvasError.workflowNotFound(proposal.workflowID)
        }
        let current = store.snapshot.workflows[index]
        let currentFingerprint = try fingerprint(current)
        let isAtProposalBase = current.version == proposal.baseVersion
            && currentFingerprint == proposal.baseFingerprint

        if !isAtProposalBase {
            // A historical proposal remains idempotent after later edits; its
            // afterFingerprint describes only the version it originally wrote.
            if previousProposalFingerprint != nil {
                return "相同提案已提交；本次未重复写入。"
            }
            if let stepID = proposal.planStepID,
               let previous = previousPlanStepFingerprint, previous != operationFingerprint {
                throw AgentCanvasError.planStepConflict(stepID)
            }
            if currentFingerprint == proposal.afterFingerprint {
                if previousPlanStepFingerprint == operationFingerprint {
                    return "相同计划步骤已提交；本次未重复写入。"
                }
                try recordCommitted(proposal, key: key, operationFingerprint: operationFingerprint)
                return "相同提案已提交，当前画布已是目标状态；本次未重复写入。"
            }
            if previousPlanStepFingerprint == operationFingerprint {
                return "相同计划步骤已提交；本次未重复写入。"
            }
        }
        // If the graph is exactly back at this proposal's base, a retained
        // record is stale after a coupled rollback whose ledger removal failed.
        // Fall through and allow the approved operation to be committed again.
        guard isAtProposalBase else {
            throw AgentCanvasError.externalModification
        }
        try assertDiskMatches(current)

        var candidate = try apply(proposal.operations, to: current)
        let affected = affectedNodeIDs(in: proposal.operations)
        let typeChecked = Set(proposal.operations.compactMap { operation -> UUID? in
            switch operation {
            case .addNode(let node): return node.id
            case .updateNode(let before, let after): return before.kind == after.kind ? nil : after.id
            case .addEdge: return nil
            }
        })
        let addedEdges = Set(proposal.operations.compactMap { operation -> UUID? in
            if case .addEdge(let edge) = operation { return edge.id }
            return nil
        })
        try validate(candidate, typeCheckedNodeIDs: typeChecked, affectedNodeIDs: affected, addedEdgeIDs: addedEdges)
        candidate.version = current.version + 1
        candidate.updatedAt = proposal.afterUpdatedAt
        guard try fingerprint(candidate) == proposal.afterFingerprint else {
            throw AgentCanvasError.proposalMismatch
        }

        guard store.writeGate?.isActive != false else {
            throw AgentCanvasError.storeUnavailable("WorkspaceWriteGate 已暂停")
        }
        if let saveFailure = store.saveFailure {
            throw AgentCanvasError.storeUnavailable(sanitized(saveFailure.localizedDescription))
        }
        do {
            try workspacePaths?.validateRootIdentity()
        } catch {
            throw AgentCanvasError.storeUnavailable(sanitized(error.localizedDescription))
        }

        let previousUpdatedAt = current.updatedAt
        _ = store.upsert(candidate)
        if store.lastError != nil {
            // upsert is the legacy nonthrowing API. Its JSON write is atomic;
            // restore the previous in-memory graph and best-effort durable
            // snapshot, then surface failure instead of reporting success.
            var rollback = current
            rollback.updatedAt = previousUpdatedAt
            _ = store.upsert(rollback)
            throw AgentCanvasError.commitFailed(rollbackSaveSucceeded: store.lastError == nil)
        }

        do {
            try recordCommitted(proposal, key: key, operationFingerprint: operationFingerprint)
        } catch let ledgerError as AgentCanvasError {
            // The graph is already durable. Restore the exact previous graph
            // so a missing idempotency record cannot report a half-commit.
            let committed = store.snapshot.workflows[index]
            let rollbackSucceeded = (try? store.commitAgentCanvasWorkflow(current, expectedBase: committed)) != nil
            if !rollbackSucceeded {
                throw AgentCanvasError.commitLedgerFailed(rollbackSaveSucceeded: false)
            }
            throw ledgerError
        }
        return "已提交画布变更：\(proposal.summary.replacingOccurrences(of: "；尚未写入。", with: "。")) 当前版本 \(candidate.version)。"
    }

    /// Rolls back a just-committed proposal when a coupled operation (for
    /// example persisting conversation mappings) fails. The expected base
    /// prevents rolling back a later user edit.
    func rollbackCommit(_ proposal: AgentCanvasProposal, previous: ResearchWorkflow) throws {
        guard let current = store.snapshot.workflows.first(where: { $0.id == proposal.workflowID }) else {
            throw AgentCanvasError.workflowNotFound(proposal.workflowID)
        }
        guard try fingerprint(current) == proposal.afterFingerprint else {
            throw AgentCanvasError.storeUnavailable("画布在提交后又被修改，不能自动回滚；幂等记录保留以便核查")
        }
        // Remove idempotency first. If the process crashes before graph rollback,
        // retrying the same proposal recognizes afterFingerprint and re-records
        // it; removing after rollback could leave a stale record that suppresses
        // a necessary retry when mappings are saved again.
        var ledgerRemovalError: Error?
        do {
            try ledger.remove(proposalID: proposal.id, planStepKey: planStepKey(proposal))
        } catch {
            // Still restore the graph. Commit now verifies afterFingerprint
            // before treating a retained proposal record as a replay, so a
            // stale record cannot suppress a later retry.
            ledgerRemovalError = error
        }
        do {
            try store.commitAgentCanvasWorkflow(previous, expectedBase: current)
        } catch {
            throw AgentCanvasError.storeUnavailable("映射保存失败，且画布回滚失败：\(sanitized(error.localizedDescription))")
        }
        if let ledgerRemovalError { throw ledgerRemovalError }
    }

    private func assertDiskMatches(_ expected: ResearchWorkflow) throws {
        guard let workspacePaths else { throw AgentCanvasError.storeUnavailable("工作区路径不可用") }
        try workspacePaths.validateRootIdentity()
        let url = store.supportDirectory.appendingPathComponent("workflows.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            let snapshot = try WorkflowJSON.makeDecoder().decode(WorkflowStateSnapshot.self, from: data)
            guard let onDisk = snapshot.workflows.first(where: { $0.id == expected.id }),
                  try fingerprint(onDisk) == fingerprint(expected) else {
                throw AgentCanvasError.externalModification
            }
        } catch let error as AgentCanvasError {
            throw error
        } catch {
            throw AgentCanvasError.storeUnavailable("无法核对磁盘上的画布版本：\(sanitized(error.localizedDescription))")
        }
    }

    private func recordCommitted(_ proposal: AgentCanvasProposal, key: String?, operationFingerprint: String) throws {
        try ledger.record(proposal: proposal, planStepKey: key, operationFingerprint: operationFingerprint)
    }

    private func planStepKey(_ proposal: AgentCanvasProposal) -> String? {
        guard let stepID = proposal.planStepID, !stepID.isEmpty else { return nil }
        return "\(proposal.workflowID.uuidString)|\(stepID)"
    }

    private func apply(_ operations: [AgentCanvasOperation], to original: ResearchWorkflow) throws -> ResearchWorkflow {
        var result = original
        for operation in operations {
            switch operation {
            case .addNode(let node):
                guard !result.nodes.contains(where: { $0.id == node.id }) else {
                    throw AgentCanvasError.proposalMismatch
                }
                result.nodes.append(node)
            case .updateNode(let before, let after):
                guard let index = result.nodes.firstIndex(where: { $0.id == before.id }),
                      result.nodes[index] == before else {
                    throw AgentCanvasError.proposalMismatch
                }
                result.nodes[index] = after
            case .addEdge(let edge):
                guard !result.edges.contains(where: { $0.id == edge.id }),
                      !result.edges.contains(where: {
                          $0.sourceNodeID == edge.sourceNodeID && $0.sourcePortID == edge.sourcePortID &&
                          $0.targetNodeID == edge.targetNodeID && $0.targetPortID == edge.targetPortID
                      }) else {
                    throw AgentCanvasError.proposalMismatch
                }
                result.edges.append(edge)
            }
        }
        return result
    }

    // MARK: - Validation

    private func registeredDefinition(for kind: String) throws -> WorkflowNodeDefinition {
        guard !kind.isEmpty else { throw AgentCanvasError.invalidArguments("新增节点必须提供 kind/type") }
        guard let definition = registry.definition(for: kind) else {
            throw AgentCanvasError.unregisteredNodeType(kind)
        }
        guard definition.isAvailable else { throw AgentCanvasError.unavailableNodeType(kind) }
        return definition
    }

    private func validate(
        _ workflow: ResearchWorkflow,
        typeCheckedNodeIDs: Set<UUID>,
        affectedNodeIDs: Set<UUID>,
        addedEdgeIDs: Set<UUID>
    ) throws {
        let nodeIDs = workflow.nodes.map(\.id)
        guard Set(nodeIDs).count == nodeIDs.count else {
            throw AgentCanvasError.duplicateNodeID("结果画布存在重复节点")
        }
        let edgeIDs = workflow.edges.map(\.id)
        guard Set(edgeIDs).count == edgeIDs.count else {
            throw AgentCanvasError.duplicateEdgeID("结果画布存在重复连线")
        }
        let nodesByID = Dictionary(uniqueKeysWithValues: workflow.nodes.map { ($0.id, $0) })
        for nodeID in typeCheckedNodeIDs {
            guard let node = nodesByID[nodeID] else { throw AgentCanvasError.missingNode(nodeID) }
            _ = try registeredDefinition(for: node.kind)
        }

        let edgesToCheck = workflow.edges.filter { edge in
            addedEdgeIDs.contains(edge.id) ||
            affectedNodeIDs.contains(edge.sourceNodeID) ||
            affectedNodeIDs.contains(edge.targetNodeID)
        }
        for edge in edgesToCheck {
            guard let source = nodesByID[edge.sourceNodeID] else {
                throw AgentCanvasError.missingNode(edge.sourceNodeID)
            }
            guard let target = nodesByID[edge.targetNodeID] else {
                throw AgentCanvasError.missingNode(edge.targetNodeID)
            }
            guard source.id != target.id else { throw AgentCanvasError.cycle }
            guard let output = source.outputs.first(where: { $0.id == edge.sourcePortID }) else {
                throw AgentCanvasError.missingPort(nodeID: source.id, portID: edge.sourcePortID, isOutput: true)
            }
            guard let input = target.inputs.first(where: { $0.id == edge.targetPortID }) else {
                throw AgentCanvasError.missingPort(nodeID: target.id, portID: edge.targetPortID, isOutput: false)
            }
            guard input.kind.accepts(output.kind) else {
                throw AgentCanvasError.portTypeMismatch("\(output.kind.rawValue) → \(input.kind.rawValue)")
            }
            if !input.allowsMultipleConnections {
                let count = workflow.edges.filter {
                    $0.targetNodeID == target.id && $0.targetPortID == input.id
                }.count
                if count > 1 {
                    throw AgentCanvasError.duplicateInputConnection("\(target.title).\(input.id)")
                }
            }
        }
        if WorkflowGraph.topologicalLevels(workflow: workflow) == nil {
            throw AgentCanvasError.cycle
        }
    }

    // MARK: - Workflow/run resolution

    private func resolveWorkflow(id: UUID?) throws -> ResearchWorkflow {
        if let id = id ?? workflowID {
            guard let workflow = store.snapshot.workflows.first(where: { $0.id == id }) else {
                throw AgentCanvasError.workflowNotFound(id)
            }
            return workflow
        }
        if let selectedID = store.snapshot.selectedWorkflowID,
           let workflow = store.snapshot.workflows.first(where: { $0.id == selectedID }) {
            return workflow
        }
        if store.snapshot.workflows.count == 1, let workflow = store.snapshot.workflows.first {
            return workflow
        }
        if store.snapshot.workflows.isEmpty { throw AgentCanvasError.noWorkflow }
        throw AgentCanvasError.workflowSelectionRequired
    }

    private func resolveNodeID(reference: String, in workflow: ResearchWorkflow, referenceMap: [String: UUID]) throws -> UUID {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentCanvasError.unknownNode(reference) }
        if let uuid = UUID(uuidString: trimmed), workflow.node(uuid) != nil { return uuid }
        if let mapped = referenceMap[trimmed.lowercased()], workflow.node(mapped) != nil { return mapped }
        let matches = workflow.nodes.filter { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }
        if matches.count == 1, let id = matches.first?.id { return id }
        if matches.count > 1 { throw AgentCanvasError.ambiguousNode(trimmed) }
        let prefixMatches = workflow.nodes.filter { $0.id.uuidString.lowercased().hasPrefix(trimmed.lowercased()) }
        if prefixMatches.count == 1, let id = prefixMatches.first?.id { return id }
        if prefixMatches.count > 1 { throw AgentCanvasError.ambiguousNode(trimmed) }
        throw AgentCanvasError.unknownNode(trimmed)
    }

    private func resolveNode(reference: String, in workflow: ResearchWorkflow) throws -> WorkflowNode {
        let id = try resolveNodeID(
            reference: reference,
            in: workflow,
            referenceMap: Dictionary(uniqueKeysWithValues: workflow.nodes.map { ($0.id.uuidString.lowercased(), $0.id) })
        )
        guard let node = workflow.node(id) else { throw AgentCanvasError.unknownNode(reference) }
        return node
    }

    private func latestRun(for workflow: ResearchWorkflow) -> WorkflowRun? {
        if let currentRun, currentRun.workflowID == workflow.id,
           currentRunID == nil || currentRun.id == currentRunID {
            return currentRun
        }
        let summaries = store.snapshot.runSummaries
            .filter { $0.workflowID == workflow.id }
            .sorted { $0.startedAt > $1.startedAt }
        let requestedID = currentRunID ?? summaries.first?.id
        if let requestedID, let run = try? store.loadRun(id: requestedID), run.workflowID == workflow.id {
            return run
        }
        if let currentRun, currentRun.workflowID == workflow.id { return currentRun }
        return nil
    }

    private func latestRunJSON(workflow: ResearchWorkflow, run: WorkflowRun?) -> [String: Any]? {
        let summary = store.snapshot.runSummaries
            .filter { $0.workflowID == workflow.id }
            .sorted { $0.startedAt > $1.startedAt }
            .first
        guard let run else {
            guard let summary else { return nil }
            return [
                "id": summary.id.uuidString,
                "status": summary.status.rawValue,
                "started_at": iso(summary.startedAt) ?? NSNull(),
                "finished_at": iso(summary.finishedAt) ?? NSNull(),
                "detail_available": false
            ]
        }
        return [
            "id": run.id.uuidString,
            "status": run.status.rawValue,
            "started_at": iso(run.startedAt) ?? NSNull(),
            "finished_at": iso(run.finishedAt) ?? NSNull(),
            "error": clip(run.error ?? "", limit: 1_000).text,
            "detail_available": true
        ]
    }

    // MARK: - Serialization helpers

    private func portJSON(_ port: WorkflowPort) -> [String: Any] {
        [
            "id": port.id,
            "name": port.name,
            "kind": port.kind.rawValue,
            "required": port.isRequired,
            "multiple_connections": port.allowsMultipleConnections
        ]
    }

    private func edgeJSON(_ edge: WorkflowEdge, workflow: ResearchWorkflow, direction: String) -> [String: Any] {
        let otherID = direction == "incoming" ? edge.sourceNodeID : edge.targetNodeID
        return [
            "id": edge.id.uuidString,
            "direction": direction,
            "other_node_id": otherID.uuidString,
            "other_node_title": workflow.node(otherID)?.title ?? "",
            "source_node_id": edge.sourceNodeID.uuidString,
            "source_port": edge.sourcePortID,
            "target_node_id": edge.targetNodeID.uuidString,
            "target_port": edge.targetPortID
        ]
    }

    private func valueJSON(_ value: WorkflowValue, runID: UUID?) -> [String: Any] {
        var result: [String: Any] = [
            "kind": value.kind.rawValue,
            "summary": value.summary
        ]
        if let text = value.payload.textContent {
            let clipped = clip(text, limit: maxTextOutputCharacters)
            result["text"] = clipped.text
            result["text_truncated"] = clipped.truncated
        }
        let files = fileRefs(in: value.payload).map { ref in
            artifactJSON(ref, runID: runID)
        }
        if !files.isEmpty { result["files"] = files }
        return result
    }

    private func artifactJSON(state: WorkflowNodeRunState?, runID: UUID?) -> [[String: Any]] {
        guard let state else { return [] }
        var result: [[String: Any]] = []
        for (portID, value) in state.outputs.sorted(by: { $0.key < $1.key }) {
            for ref in fileRefs(in: value.payload).prefix(maxArtifactsPerNode) {
                var item = artifactJSON(ref, runID: runID)
                item["port_id"] = portID
                result.append(item)
                if result.count >= maxArtifactsPerNode { return result }
            }
        }
        return result
    }

    private func artifactJSON(_ ref: WorkflowFileRef, runID: UUID?) -> [String: Any] {
        [
            "path": portableArtifactPath(ref.relativePath, fileName: ref.fileName, runID: runID),
            "file_name": ref.fileName,
            "byte_count": ref.byteCount,
            "uniform_type_identifier": ref.uniformTypeIdentifier ?? NSNull()
        ]
    }

    private func fileRefs(in payload: WorkflowPayload) -> [WorkflowFileRef] {
        if case .fileRefs(let refs) = payload { return refs }
        return []
    }

    private func portableArtifactPath(_ raw: String, fileName: String, runID: UUID?) -> String {
        var normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let dangerous = normalized.hasPrefix("/") || normalized.split(separator: "/").contains("..")
        if dangerous {
            normalized = fileName
        }
        if normalized.hasPrefix("Artifacts/") || normalized.hasPrefix("Exports/") ||
            normalized.hasPrefix("Papers/") || normalized.hasPrefix("Datasets/") ||
            normalized.hasPrefix("Missions/") || normalized.hasPrefix("browser/") ||
            normalized.contains("/") {
            return normalized
        }
        if let runID {
            return "Artifacts/\(runID.uuidString)/\(normalized)"
        }
        return normalized
    }

    private func parameterJSON(_ value: WorkflowParameterValue) -> Any {
        switch value {
        case .string(let value): value
        case .int(let value): value
        case .double(let value): value
        case .bool(let value): value
        case .stringArray(let value): value
        }
    }

    private func encodeBounded(_ object: [String: Any], fallback: [String: Any]) throws -> String {
        if let text = try encodeObject(object), text.count <= maxOutputCharacters {
            return text
        }
        if let text = try encodeObject(fallback), text.count <= maxOutputCharacters {
            return text
        }
        let compact = try encodeObject(["truncated": true, "notice": "结果过大，请按节点读取。"]) ?? "{\"truncated\":true}"
        return compact
    }

    private func encodeObject(_ object: [String: Any]) throws -> String? {
        let data = try JSONSerialization.data(withJSONObject: redactingPaths(in: object), options: [.sortedKeys, .withoutEscapingSlashes])
        return String(data: data, encoding: .utf8)
    }

    private func redactingPaths(in value: Any) -> Any {
        if let string = value as? String { return sanitized(string) }
        if let array = value as? [Any] { return array.map(redactingPaths) }
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, item) in dictionary { result[key] = redactingPaths(in: item) }
            return result
        }
        return value
    }

    private func iso(_ date: Date?) -> String? {
        guard let date else { return nil }
        return ISO8601DateFormatter().string(from: date)
    }

    private func clip(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)) + "…[截断]", true)
    }

    private func sanitized(_ text: String) -> String {
        text.replacingOccurrences(of: store.supportDirectory.path, with: "<workspace>")
    }

    // MARK: - Arguments and fingerprints

    private func appendObjectArray(
        _ raw: Any?,
        to inputs: inout [(raw: [String: Any], forcedAction: String?)],
        forcedAction: String? = nil,
        key: String
    ) throws {
        guard let raw else { return }
        guard let values = raw as? [Any] else {
            throw AgentCanvasError.invalidArguments("\(key) 必须是数组")
        }
        for value in values {
            guard let object = value as? [String: Any] else {
                throw AgentCanvasError.invalidArguments("\(key) 的每一项必须是对象")
            }
            inputs.append((object, forcedAction))
        }
    }

    private func firstString(_ dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dictionary[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func optionalDouble(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? Int { return Double(value) }
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        if let text = raw as? String { return Double(text) }
        return nil
    }

    private func parseParameter(_ raw: Any) throws -> WorkflowParameterValue? {
        if let value = raw as? WorkflowParameterValue { return value }
        if raw is NSNull { return nil }
        if let value = raw as? String { return .string(value) }
        if let value = raw as? [String] { return .stringArray(value) }
        if let value = raw as? [Any] {
            let strings = value.compactMap { $0 as? String }
            guard strings.count == value.count else {
                throw AgentCanvasError.invalidArguments("字符串数组参数只能包含字符串")
            }
            return .stringArray(strings)
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() || String(cString: number.objCType) == "c" {
                return .bool(number.boolValue)
            }
            let double = number.doubleValue
            if double.isFinite && double.rounded() == double && double >= Double(Int.min) && double <= Double(Int.max) {
                return .int(number.intValue)
            }
            return .double(double)
        }
        throw AgentCanvasError.invalidArguments("参数只支持字符串、整数、小数、布尔值和字符串数组")
    }

    private func affectedNodeIDs(in operations: [AgentCanvasOperation]) -> Set<UUID> {
        var ids = Set<UUID>()
        for operation in operations {
            switch operation {
            case .addNode(let node): ids.insert(node.id)
            case .updateNode(_, let after): ids.insert(after.id)
            case .addEdge(let edge):
                ids.insert(edge.sourceNodeID)
                ids.insert(edge.targetNodeID)
            }
        }
        return ids
    }

    private func fingerprint(_ workflow: ResearchWorkflow) throws -> String {
        struct Graph: Codable {
            let id: UUID
            let name: String
            let projectID: UUID?
            let nodes: [WorkflowNode]
            let edges: [WorkflowEdge]
            let groups: [WorkflowGroup]
            let annotations: [WorkflowAnnotation]
            let viewport: WorkflowViewport
            let createdAt: Date
            let version: Int
        }
        // updatedAt is intentionally excluded: the legacy Store.upsert mutates
        // it on every save, while optimistic concurrency needs semantic content.
        let graph = Graph(
            id: workflow.id,
            name: workflow.name,
            projectID: workflow.projectID,
            nodes: workflow.nodes,
            edges: workflow.edges,
            groups: workflow.groups,
            annotations: workflow.annotations,
            viewport: workflow.viewport,
            createdAt: workflow.createdAt,
            version: workflow.version
        )
        // Normalize through the same ISO8601 millisecond representation used by
        // workflows.json. Otherwise Date's sub-millisecond memory precision
        // makes afterFingerprint differ after a restart, and a legitimate
        // idempotent replay is misreported as an external modification.
        let encoded = try WorkflowJSON.makeEncoder().encode(graph)
        let normalized = try WorkflowJSON.makeDecoder().decode(Graph.self, from: encoded)
        let data = try WorkflowJSON.makeEncoder().encode(normalized)
        return sha256(data)
    }

    private func requestFingerprint(
        workflowID: UUID,
        baseVersion: Int,
        baseFingerprint: String,
        afterFingerprint: String,
        operations: [AgentCanvasOperation]
    ) throws -> String {
        struct Request: Encodable {
            let workflowID: UUID
            let baseVersion: Int
            let baseFingerprint: String
            let afterFingerprint: String
            let operations: [AgentCanvasOperation]
        }
        let request = Request(
            workflowID: workflowID,
            baseVersion: baseVersion,
            baseFingerprint: baseFingerprint,
            afterFingerprint: afterFingerprint,
            operations: operations
        )
        return sha256(try WorkflowJSON.makeEncoder().encode(request))
    }

    private func operationFingerprint(workflowID: UUID, operations: [AgentCanvasOperation]) throws -> String {
        struct Request: Encodable {
            let workflowID: UUID
            let operations: [AgentCanvasOperation]
        }
        let request = Request(workflowID: workflowID, operations: operations)
        return sha256(try WorkflowJSON.makeEncoder().encode(request))
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func deterministicUUID(_ text: String) -> UUID {
        let hex = sha256(Data(text.utf8)).prefix(32)
        var formatted = ""
        for (index, character) in hex.enumerated() {
            if index == 8 || index == 12 || index == 16 || index == 20 { formatted.append("-") }
            formatted.append(character)
        }
        return UUID(uuidString: formatted) ?? UUID()
    }
}
