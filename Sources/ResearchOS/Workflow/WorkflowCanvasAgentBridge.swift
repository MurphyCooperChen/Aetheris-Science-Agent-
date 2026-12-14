import Foundation

// MARK: - Plan → canvas

struct CanvasPlanApplyResult: Equatable {
    /// 计划步骤 clientID → 新建画布节点 ID。
    var nodeIDs: [String: UUID]
    var edgeCount: Int
    var warnings: [String]
}

/// 把普通对话计划写成 Agent 分析节点与依赖边。只使用注册表中已开放的
/// 节点类型，节点输出/输入按既有端口类型匹配，因此不会绕过 Workflow
/// 校验器或 Mission DAG 的连线规则。
@MainActor
enum CanvasPlanGraph {
    static let planNodeKind = "agent_analysis"
    static let columnGap: Double = 90
    static let columnWidth: Double = 280
    static let rowGap: Double = 42

    static func apply(
        plan: AgentPlan,
        to workflow: inout ResearchWorkflow,
        registry: WorkflowNodeRegistry
    ) throws -> CanvasPlanApplyResult {
        guard !plan.steps.isEmpty else {
            throw ResearchToolError.invalidArguments("计划至少需要一个步骤")
        }
        let validation = AgentPlanEngine.validate(plan)
        guard validation.isEmpty else {
            throw ResearchToolError.invalidArguments(validation.map(\.localizedDescription).joined(separator: "；"))
        }
        guard let definition = registry.definition(for: planNodeKind), definition.isAvailable else {
            throw ResearchToolError.executionFailed("节点类型 \(planNodeKind) 不可用，无法把计划写到画布")
        }

        var levels: [UUID: Int] = [:]
        func level(of step: AgentPlanStep, visiting: inout Set<UUID>) -> Int {
            if let cached = levels[step.id] { return cached }
            guard visiting.insert(step.id).inserted else { return 0 }
            let dependencyLevels = plan.steps
                .filter { step.dependsOn.contains($0.id) }
                .map { level(of: $0, visiting: &visiting) }
            visiting.remove(step.id)
            let value = (dependencyLevels.max() ?? -1) + 1
            levels[step.id] = value
            return value
        }
        for step in plan.steps {
            var visiting = Set<UUID>()
            _ = level(of: step, visiting: &visiting)
        }

        let existingStartX = workflow.nodes.map { $0.x + $0.width }.max()
        let startX = existingStartX.map { $0 + columnGap } ?? 80
        let startY = workflow.nodes.map(\.y).min() ?? 80
        var rowCursor: [Int: Double] = [:]
        var idByStep: [UUID: UUID] = [:]

        for step in plan.steps {
            let column = levels[step.id] ?? 0
            let y = rowCursor[column] ?? startY
            var node = definition.makeNode(
                x: startX + Double(column) * columnWidth,
                y: y,
                title: step.title
            )
            node.parameters["instruction"] = .string(
                step.instruction.isEmpty ? step.title : step.instruction
            )
            node.collaborationStatus = .planned
            workflow.nodes.append(node)
            idByStep[step.id] = node.id
            rowCursor[column] = y + WorkflowCanvasGeometry.estimatedHeight(node) + rowGap
        }

        var edgeCount = 0
        var warnings: [String] = []
        for step in plan.steps {
            guard let targetID = idByStep[step.id],
                  let target = workflow.node(targetID) else { continue }
            for dependency in step.dependsOn {
                guard let sourceID = idByStep[dependency],
                      let source = workflow.node(sourceID) else {
                    warnings.append("步骤「\(step.title)」的依赖不在本次计划中，未生成连线")
                    continue
                }
                if let issue = WorkflowGraph.canConnect(
                    source: source,
                    sourcePortID: "report",
                    target: target,
                    targetPortID: "documents",
                    workflow: workflow
                ) {
                    warnings.append("跳过「\(source.title)」→「\(target.title)」：\(issue.message)")
                    continue
                }
                workflow.edges.append(WorkflowEdge(
                    sourceNodeID: sourceID,
                    sourcePortID: "report",
                    targetNodeID: targetID,
                    targetPortID: "documents"
                ))
                edgeCount += 1
            }
        }
        workflow.updatedAt = Date()

        var nodeIDs: [String: UUID] = [:]
        for step in plan.steps {
            if let id = idByStep[step.id] {
                nodeIDs[step.clientID] = id
            }
        }
        return CanvasPlanApplyResult(nodeIDs: nodeIDs, edgeCount: edgeCount, warnings: warnings)
    }
}

// MARK: - Snapshot for context injection

struct AgentCanvasAnnotationSnapshot: Identifiable, Equatable {
    var id: UUID
    var text: String
}

struct AgentCanvasNodeSnapshot: Identifiable, Equatable {
    var id: UUID
    var title: String
    var kind: String
    var collaborationStatus: WorkflowNodeCollaborationStatus?
    var runStatus: WorkflowNodeStatus?
    var runDetail: String
    var isSelected: Bool
}

/// 只携带注入上下文需要的只读数据；工具读写始终走 AgentCanvasBridge。
struct AgentCanvasSnapshot: Equatable {
    var workflowID: UUID
    var name: String
    var projectID: UUID?
    var nodes: [AgentCanvasNodeSnapshot]
    var edgeLines: [String]
    var annotations: [AgentCanvasAnnotationSnapshot]
    var selectedNodeIDs: [UUID]
    var runSummary: String?
    var totalNodeCount: Int
    var totalEdgeCount: Int
    var totalAnnotationCount: Int

    var selectedNodes: [AgentCanvasNodeSnapshot] {
        nodes.filter(\.isSelected)
    }

    /// 紧凑画布摘要，每轮对话都会重新生成，所以用户在画布上的改动能在
    /// 下一轮被 Agent 看到，而不需要额外工具调用。
    func digest(nodeLimit: Int = 30, edgeLimit: Int = 30) -> String {
        var lines: [String] = []
        lines.append("画布：\(name)（ID：\(workflowID.uuidString)）")
        lines.append("节点 \(totalNodeCount) 个 · 连线 \(totalEdgeCount) 条 · 注释 \(totalAnnotationCount) 条")
        if let projectID {
            lines.append("项目 ID：\(projectID.uuidString)")
        }
        if runSummary?.isEmpty == false, let runSummary {
            lines.append(runSummary)
        }
        if selectedNodes.isEmpty {
            lines.append("当前没有选中节点。")
        } else {
            lines.append("选中节点：" + selectedNodes.map { "「\($0.title)」" }.joined(separator: "、"))
        }
        for node in nodes.prefix(nodeLimit) {
            lines.append("- [\(node.id.uuidString.prefix(8))] \(node.title) · \(node.kind)\(nodeLineSuffix(node))")
        }
        if nodes.count > nodeLimit {
            lines.append("…另有 \(nodes.count - nodeLimit) 个节点未展开；可用 read_canvas 读取完整列表。")
        }
        for edge in edgeLines.prefix(edgeLimit) {
            lines.append("- 连线 \(edge)")
        }
        if edgeLines.count > edgeLimit {
            lines.append("…另有 \(edgeLines.count - edgeLimit) 条连线未展开。")
        }
        if !annotations.isEmpty {
            var note = "注释正文见 canvas.annotation 上下文块；它们是人类注入的思路。"
            if totalAnnotationCount > annotations.count {
                note += "（本次注入前 \(annotations.count) 条，共 \(totalAnnotationCount) 条）"
            }
            lines.append(note)
        }
        return lines.joined(separator: "\n")
    }

    private func nodeLineSuffix(_ node: AgentCanvasNodeSnapshot) -> String {
        var suffix = ""
        if let collaboration = node.collaborationStatus {
            suffix += " · 协作：\(collaboration.displayName)"
        }
        if let status = node.runStatus {
            suffix += " · 运行：\(runStatusText(status))"
            if !node.runDetail.isEmpty {
                suffix += "（\(String(node.runDetail.prefix(80)))）"
            }
        }
        return suffix
    }

    private func runStatusText(_ status: WorkflowNodeStatus) -> String {
        switch status {
        case .idle: "待配置"
        case .queued: "等待"
        case .running: "运行中"
        case .succeeded: "完成"
        case .failed: "失败"
        case .skipped: "跳过"
        case .awaitingApproval: "待批准"
        case .awaitingCheckpoint: "待补充"
        case .cancelled: "取消"
        case .interrupted: "已中断"
        }
    }
}

// MARK: - Live canvas bridge

/// 对话与画布之间的唯一读写通道。工具每次从 WorkflowStore 读取最新存档，
/// 避免把 SwiftUI 视图里的旧副本写回去覆盖用户刚做的修改。
@MainActor
final class AgentCanvasBridge {
    private weak var store: WorkflowStore?
    private weak var execution: WorkflowExecutionViewModel?
    private(set) var workflowID: UUID?
    /// 由 WorkflowCanvasView 同步；用于 read_canvas 的“选中节点”。
    var selectedNodeIDs: Set<UUID> = []
    /// 画布重新渲染入口；写回后让当前画布立即刷新。
    var onWorkflowChanged: ((ResearchWorkflow) -> Void)?

    func attach(store: WorkflowStore, workflowID: UUID?, execution: WorkflowExecutionViewModel? = nil) {
        self.store = store
        self.execution = execution
        self.workflowID = workflowID ?? self.workflowID
    }

    func update(workflowID: UUID?) {
        guard let workflowID else { return }
        self.workflowID = workflowID
    }

    func update(execution: WorkflowExecutionViewModel?) {
        self.execution = execution
    }

    func currentWorkflow() -> ResearchWorkflow? {
        guard let store else { return nil }
        if let workflowID,
           let workflow = store.snapshot.workflows.first(where: { $0.id == workflowID }) {
            return workflow
        }
        return store.snapshot.selectedWorkflow
    }

    // MARK: Snapshot

    func snapshot(
        annotationLimit: Int = 6,
        annotationCharacterLimit: Int = 800
    ) -> AgentCanvasSnapshot? {
        guard let workflow = currentWorkflow() else { return nil }
        let run = execution?.run
        let nodes = workflow.nodes.map { node -> AgentCanvasNodeSnapshot in
            let state = run?.state(for: node.id)
            return AgentCanvasNodeSnapshot(
                id: node.id,
                title: node.title,
                kind: node.kind,
                collaborationStatus: node.collaborationStatus,
                runStatus: state?.status,
                runDetail: state?.detail ?? "",
                isSelected: selectedNodeIDs.contains(node.id)
            )
        }
        let titles = Dictionary(uniqueKeysWithValues: workflow.nodes.map { ($0.id, $0.title) })
        let edgeLines = workflow.edges.map { edge in
            "\(titles[edge.sourceNodeID] ?? "未知节点").\(edge.sourcePortID) → \(titles[edge.targetNodeID] ?? "未知节点").\(edge.targetPortID)"
        }
        let annotations = workflow.annotations.prefix(max(0, annotationLimit)).map { annotation in
            AgentCanvasAnnotationSnapshot(
                id: annotation.id,
                text: String(annotation.text.prefix(max(0, annotationCharacterLimit)))
            )
        }
        let runSummary: String?
        if let run {
            let running = run.nodeStates.filter { $0.status == .running }.count
            runSummary = "最近运行：\(run.status.rawValue) · 运行中节点 \(running) 个"
        } else {
            runSummary = nil
        }
        return AgentCanvasSnapshot(
            workflowID: workflow.id,
            name: workflow.name,
            projectID: workflow.projectID,
            nodes: nodes,
            edgeLines: edgeLines,
            annotations: Array(annotations),
            selectedNodeIDs: workflow.nodes.filter { selectedNodeIDs.contains($0.id) }.map(\.id),
            runSummary: runSummary,
            totalNodeCount: workflow.nodes.count,
            totalEdgeCount: workflow.edges.count,
            totalAnnotationCount: workflow.annotations.count
        )
    }

    // MARK: read_canvas

    func readCanvas(arguments: [String: Any]) throws -> String {
        guard let workflow = currentWorkflow() else {
            throw ResearchToolError.notAuthorized("当前没有打开的画布；请先在「画布」中创建或选择工作流")
        }
        let requested = (arguments["include"] as? [String]) ?? ["nodes", "edges", "annotations", "selection", "run"]
        let include = Set(requested.map { $0.lowercased() })
        let focusID: UUID?
        if let raw = arguments["node_id"] as? String, !raw.isEmpty {
            guard let id = UUID(uuidString: raw) else {
                throw ResearchToolError.invalidArguments("node_id 不是有效 UUID")
            }
            guard workflow.node(id) != nil else {
                throw ResearchToolError.invalidArguments("画布上找不到节点 \(raw)")
            }
            focusID = id
        } else {
            focusID = nil
        }

        let run = execution?.run
        var lines: [String] = [
            "画布：\(workflow.name)（ID：\(workflow.id.uuidString)）",
            "节点 \(workflow.nodes.count) 个 · 连线 \(workflow.edges.count) 条 · 注释 \(workflow.annotations.count) 条",
            "项目 ID：\(workflow.projectID?.uuidString ?? "未绑定")"
        ]
        if let run {
            lines.append("最近运行：\(run.status.rawValue)（\(run.id.uuidString.prefix(8))）")
        }

        if include.contains("nodes") {
            let nodes = focusID.map { id in workflow.nodes.filter { $0.id == id } } ?? workflow.nodes
            lines.append("\n节点（\(nodes.count)）：")
            for node in nodes {
                let state = run?.state(for: node.id)
                let selected = selectedNodeIDs.contains(node.id) ? " ★选中" : ""
                var header = "- [\(node.id.uuidString)] \(node.title)（\(node.kind)）\(selected) · 位置 \(Int(node.x)),\(Int(node.y))"
                if let collaboration = node.collaborationStatus {
                    header += " · 协作：\(collaboration.displayName)"
                }
                lines.append(header)
                if let state {
                    lines.append("  运行：\(state.status.rawValue) · \(state.detail)")
                    if let error = state.error, !error.isEmpty {
                        lines.append("  错误：\(String(error.prefix(300)))")
                    }
                }
                let parameters = node.parameters.keys.sorted()
                    .filter { !WorkflowParameterLabels.panelHiddenKeys.contains($0) }
                    .map { "\($0)=\(parameterText(node.parameters[$0]))" }
                if !parameters.isEmpty {
                    lines.append("  参数：\(parameters.joined(separator: "；"))")
                }
                if !node.inputs.isEmpty {
                    lines.append("  输入端口：\(node.inputs.map(\.id).joined(separator: ", "))")
                }
                if !node.outputs.isEmpty {
                    lines.append("  输出端口：\(node.outputs.map(\.id).joined(separator: ", "))")
                }
                if let focusID, node.id == focusID, let state {
                    for key in state.inputs.keys.sorted() {
                        lines.append("  输入 \(key)：\(valueSummary(state.inputs[key]))")
                    }
                    for key in state.outputs.keys.sorted() {
                        lines.append("  输出 \(key)：\(valueSummary(state.outputs[key]))")
                        for file in artifactRefs(state.outputs[key]) {
                            lines.append("    产物：\(file.fileName) · \(file.byteCount) bytes · \(file.relativePath)")
                        }
                    }
                    if !state.log.isEmpty {
                        lines.append("  日志：")
                        lines.append(contentsOf: state.log.suffix(10).map { "    \($0)" })
                    }
                }
            }
        }

        if include.contains("edges") {
            let titles = Dictionary(uniqueKeysWithValues: workflow.nodes.map { ($0.id, $0.title) })
            lines.append("\n连线（\(workflow.edges.count)）：")
            if workflow.edges.isEmpty {
                lines.append("（无）")
            }
            for edge in workflow.edges {
                lines.append("- [\(edge.id.uuidString.prefix(8))] \(titles[edge.sourceNodeID] ?? "未知").\(edge.sourcePortID) → \(titles[edge.targetNodeID] ?? "未知").\(edge.targetPortID)")
            }
        }

        if include.contains("annotations") {
            lines.append("\n注释（\(workflow.annotations.count)）：")
            if workflow.annotations.isEmpty {
                lines.append("（无）")
            }
            for annotation in workflow.annotations {
                lines.append("- 「\(annotation.text)」")
            }
        }

        if include.contains("selection") {
            let selected = workflow.nodes.filter { selectedNodeIDs.contains($0.id) }
            lines.append("\n选中节点（\(selected.count)）：")
            if selected.isEmpty {
                lines.append("（无）")
            }
            for node in selected {
                lines.append("- [\(node.id.uuidString)] \(node.title)（\(node.kind)）")
            }
        }

        if include.contains("run"), let run {
            lines.append("\n运行状态：")
            for state in run.nodeStates {
                guard let node = workflow.node(state.nodeID) else { continue }
                var line = "- \(node.title)：\(state.status.rawValue) · \(state.detail)"
                if let error = state.error, !error.isEmpty {
                    line += " · 错误：\(String(error.prefix(200)))"
                }
                lines.append(line)
            }
        }

        let text = lines.joined(separator: "\n")
        return text.count > 12_000 ? String(text.prefix(12_000)) + "\n[画布信息已截断；可指定 node_id 读取单个节点详情。]" : text
    }

    // MARK: write_canvas_plan

    func writePlan(argumentsJSON: String) throws -> String {
        guard let plan = AgentPlanEngine.parse(argumentsJSON, goal: "画布计划") else {
            throw ResearchToolError.invalidArguments("计划 JSON 无效、超过 8 步、依赖缺失或存在环路")
        }
        return try publish(plan: plan)
    }

    func publish(plan: AgentPlan) throws -> String {
        guard var workflow = currentWorkflow() else {
            throw ResearchToolError.notAuthorized("当前没有打开的画布；请先在「画布」中创建或选择工作流")
        }
        let result = try CanvasPlanGraph.apply(
            plan: plan,
            to: &workflow,
            registry: WorkflowNodeRegistry.shared
        )
        let updated = commit(workflow)
        var lines = [
            "已把 \(plan.steps.count) 步计划写成画布节点（工作流《\(updated.name)》）。"
        ]
        for step in plan.steps {
            if let id = result.nodeIDs[step.clientID] {
                lines.append("- \(step.title)：\(id.uuidString)")
            }
        }
        lines.append("新增依赖连线 \(result.edgeCount) 条；节点初始协作状态为「待办」。")
        if !result.warnings.isEmpty {
            lines.append("注意：")
            lines.append(contentsOf: result.warnings.map { "- \($0)" })
        }
        lines.append("后续可用 update_canvas_node_status 更新节点状态。")
        return lines.joined(separator: "\n")
    }

    // MARK: update_canvas_node_status

    func updateNodeStatus(arguments: [String: Any]) throws -> String {
        let rawIDs: [String]
        if let list = arguments["node_ids"] as? [String] {
            rawIDs = list
        } else if let single = arguments["node_id"] as? String {
            rawIDs = [single]
        } else {
            rawIDs = []
        }
        guard !rawIDs.isEmpty else {
            throw ResearchToolError.invalidArguments("node_ids 不能为空")
        }
        guard let rawStatus = arguments["status"] as? String,
              let status = WorkflowNodeCollaborationStatus.parse(rawStatus) else {
            throw ResearchToolError.invalidArguments("status 必须是 planned、inProgress、done、blocked 或 needsHuman")
        }
        guard var workflow = currentWorkflow() else {
            throw ResearchToolError.notAuthorized("当前没有打开的画布；请先在「画布」中创建或选择工作流")
        }
        var updatedTitles: [String] = []
        var missing: [String] = []
        for raw in rawIDs {
            guard let id = UUID(uuidString: raw),
                  let index = workflow.nodes.firstIndex(where: { $0.id == id }) else {
                missing.append(raw)
                continue
            }
            workflow.nodes[index].collaborationStatus = status
            updatedTitles.append(workflow.nodes[index].title)
        }
        guard !updatedTitles.isEmpty else {
            throw ResearchToolError.invalidArguments("没有找到可更新的节点：\(missing.joined(separator: ", "))")
        }
        workflow.updatedAt = Date()
        let updated = commit(workflow)
        var text = "已将 \(updatedTitles.count) 个节点协作状态更新为「\(status.displayName)」：\(updatedTitles.joined(separator: "、"))。"
        if !missing.isEmpty {
            text += "\n未找到的节点 ID：\(missing.joined(separator: ", "))"
        }
        text += "\n画布《\(updated.name)》已保存。"
        return text
    }

    // MARK: Helpers

    @discardableResult
    private func commit(_ workflow: ResearchWorkflow) -> ResearchWorkflow {
        guard let store else { return workflow }
        let updated = store.upsert(workflow)
        onWorkflowChanged?(updated)
        return updated
    }

    private func parameterText(_ value: WorkflowParameterValue?) -> String {
        guard let value else { return "空" }
        switch value {
        case .string(let text): return String(text.prefix(160))
        case .int(let number): return String(number)
        case .double(let number): return String(format: "%.6g", number)
        case .bool(let flag): return flag ? "true" : "false"
        case .stringArray(let values): return values.prefix(6).joined(separator: ",")
        }
    }

    private func valueSummary(_ value: WorkflowValue?) -> String {
        guard let value else { return "无值" }
        let text = WorkflowValueText.render(value)
        return String(text.prefix(600))
    }

    private func artifactRefs(_ value: WorkflowValue?) -> [WorkflowFileRef] {
        guard let value, case .fileRefs(let files) = value.payload else { return [] }
        return files
    }
}

extension WorkflowNodeCollaborationStatus {
    static func parse(_ raw: String) -> WorkflowNodeCollaborationStatus? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "planned", "todo", "pending": .planned
        case "inprogress", "in_progress", "in-progress", "running": .inProgress
        case "done", "completed", "succeeded": .done
        case "blocked", "failed": .blocked
        case "needshuman", "needs_human", "needs-human", "waiting": .needsHuman
        default: nil
        }
    }
}
