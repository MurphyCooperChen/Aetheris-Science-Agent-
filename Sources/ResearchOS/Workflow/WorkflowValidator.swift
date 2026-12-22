import Foundation

enum WorkflowGraph {
    static func sourcePort(node: WorkflowNode, edge: WorkflowEdge) -> WorkflowPort? {
        node.outputs.first { $0.id == edge.sourcePortID }
    }

    static func targetPort(node: WorkflowNode, edge: WorkflowEdge) -> WorkflowPort? {
        node.inputs.first { $0.id == edge.targetPortID }
    }

    static func canConnect(
        source: WorkflowNode,
        sourcePortID: String,
        target: WorkflowNode,
        targetPortID: String,
        workflow: ResearchWorkflow
    ) -> WorkflowValidationIssue? {
        guard source.id != target.id else {
            return WorkflowValidationIssue(nodeID: target.id, message: "不能将节点连接到自身")
        }
        guard let output = source.outputs.first(where: { $0.id == sourcePortID }) else {
            return WorkflowValidationIssue(nodeID: source.id, message: "源输出端口不存在")
        }
        guard let input = target.inputs.first(where: { $0.id == targetPortID }) else {
            return WorkflowValidationIssue(nodeID: target.id, message: "目标输入端口不存在")
        }
        guard input.kind.accepts(output.kind) else {
            return WorkflowValidationIssue(
                nodeID: target.id,
                message: "端口类型不匹配：\(output.kind.displayName) → \(input.kind.displayName)"
            )
        }
        if !input.allowsMultipleConnections && workflow.edges.contains(where: { $0.targetNodeID == target.id && $0.targetPortID == targetPortID }) {
            return WorkflowValidationIssue(nodeID: target.id, message: "输入端口 \(input.name) 已有连线；第一版每个输入只接受一个上游")
        }
        if wouldCreateCycle(sourceID: source.id, targetID: target.id, edges: workflow.edges) {
            return WorkflowValidationIssue(nodeID: target.id, message: "这条连线会形成环路")
        }
        return nil
    }

    static func wouldCreateCycle(sourceID: UUID, targetID: UUID, edges: [WorkflowEdge]) -> Bool {
        guard sourceID != targetID else { return true }
        var adjacency: [UUID: [UUID]] = [:]
        for edge in edges {
            adjacency[edge.sourceNodeID, default: []].append(edge.targetNodeID)
        }
        adjacency[sourceID, default: []].append(targetID)
        var visited = Set<UUID>()
        var stack: [UUID] = [targetID]
        while let node = stack.popLast() {
            if node == sourceID { return true }
            guard visited.insert(node).inserted else { continue }
            stack.append(contentsOf: adjacency[node] ?? [])
        }
        return false
    }

    static func cycleNodeIDs(in workflow: ResearchWorkflow) -> Set<UUID> {
        let nodeIDs = Set(workflow.nodes.map(\.id))
        var adjacency: [UUID: [UUID]] = [:]
        for edge in workflow.edges where nodeIDs.contains(edge.sourceNodeID) && nodeIDs.contains(edge.targetNodeID) {
            adjacency[edge.sourceNodeID, default: []].append(edge.targetNodeID)
        }

        var visited = Set<UUID>()
        var active = Set<UUID>()
        var stack: [(node: UUID, nextEdge: Int)] = []
        var cyclic = Set<UUID>()

        func visit(_ root: UUID) {
            guard !visited.contains(root) else { return }
            stack = [(root, 0)]
            active.insert(root)
            while var frame = stack.popLast() {
                let neighbors = adjacency[frame.node] ?? []
                if frame.nextEdge < neighbors.count {
                    let next = neighbors[frame.nextEdge]
                    frame.nextEdge += 1
                    stack.append(frame)
                    if active.contains(next) {
                        cyclic.insert(next)
                        for item in stack where item.node == next || cyclic.contains(item.node) {
                            cyclic.insert(item.node)
                        }
                        cyclic.insert(frame.node)
                    } else if !visited.contains(next) {
                        active.insert(next)
                        stack.append((next, 0))
                    }
                } else {
                    visited.insert(frame.node)
                    active.remove(frame.node)
                }
            }
        }

        for node in workflow.nodes where !visited.contains(node.id) {
            visit(node.id)
        }
        return cyclic
    }

    static func topologicalLevels(workflow: ResearchWorkflow) -> [[WorkflowNode]]? {
        let nodeIDs = Set(workflow.nodes.map(\.id))
        var indegree = Dictionary(uniqueKeysWithValues: workflow.nodes.map { ($0.id, 0) })
        var adjacency: [UUID: [UUID]] = [:]
        for edge in workflow.edges where nodeIDs.contains(edge.sourceNodeID) && nodeIDs.contains(edge.targetNodeID) {
            indegree[edge.targetNodeID, default: 0] += 1
            adjacency[edge.sourceNodeID, default: []].append(edge.targetNodeID)
        }

        var current = workflow.nodes.filter { indegree[$0.id] == 0 }
        var levels: [[WorkflowNode]] = []
        var processed = 0
        while !current.isEmpty {
            levels.append(current)
            processed += current.count
            let currentIDs = Set(current.map(\.id))
            var next: [WorkflowNode] = []
            for node in current {
                for targetID in adjacency[node.id] ?? [] {
                    indegree[targetID, default: 0] -= 1
                    if indegree[targetID] == 0,
                       let target = workflow.nodes.first(where: { $0.id == targetID }) {
                        next.append(target)
                    }
                }
            }
            current = next
            _ = currentIDs
        }
        return processed == workflow.nodes.count ? levels : nil
    }
}

@MainActor
struct WorkflowValidator {
    let registry: WorkflowNodeRegistry
    let store: WorkspaceStore

    func validate(_ workflow: ResearchWorkflow, requiresProject: Bool = true) -> [WorkflowValidationIssue] {
        var issues: [WorkflowValidationIssue] = []
        let nodeIDs = workflow.nodes.map(\.id)
        if Set(nodeIDs).count != nodeIDs.count {
            issues.append(WorkflowValidationIssue(message: "工作流包含重复节点 ID"))
        }
        if workflow.nodes.isEmpty {
            issues.append(WorkflowValidationIssue(message: "画布为空，请先添加节点"))
        }
        if requiresProject {
            if let projectID = workflow.projectID {
                if !store.projects.contains(where: { $0.id == projectID }) {
                    issues.append(WorkflowValidationIssue(message: "所选项目不存在，请重新选择项目"))
                }
            } else {
                issues.append(WorkflowValidationIssue(message: "请先为工作流选择研究项目"))
            }
        }

        var nodesByID: [UUID: WorkflowNode] = [:]
        for node in workflow.nodes {
            nodesByID[node.id] = node
            guard let definition = registry.definition(for: node.kind) else {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "未知节点类型：\(node.kind)"))
                continue
            }
            if !definition.isAvailable {
                issues.append(WorkflowValidationIssue(
                    nodeID: node.id,
                    message: "\(definition.title)当前不可用：\(definition.availabilityNote ?? "当前版本不支持该节点")"
                ))
            }
            for input in node.inputs where input.isRequired {
                let hasConnection = workflow.edges.contains { $0.targetNodeID == node.id && $0.targetPortID == input.id }
                if !hasConnection {
                    issues.append(WorkflowValidationIssue(
                        nodeID: node.id,
                        message: "缺少必需输入“\(input.name)”（\(input.kind.displayName)）"
                    ))
                }
            }
            func parameter(_ key: String) -> WorkflowParameterValue? {
                node.parameters[key] ?? definition.defaultParameters[key]
            }

            if node.kind == "condition" {
                let operation = parameter("operator")?.stringValue ?? "notEmpty"
                let expected = parameter("expected")?.stringValue ?? ""
                if ["equals", "greaterThan"].contains(operation) && expected.trimmingCharacters(in: .whitespaces).isEmpty {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "条件 \(operation) 缺少比较值 expected"))
                }
                if operation == "greaterThan" && Double(expected) == nil {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "greaterThan 的比较值必须是数值"))
                }
                if !["notEmpty", "missing", "equals", "greaterThan"].contains(operation) {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "不支持的条件运算：\(operation)"))
                }
            }
            if node.kind == "read_papers", let maxPages = parameter("max_pages")?.intValue,
               !(1...20).contains(maxPages) {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "PDF 页数范围必须为 1–20"))
            }
            if node.kind == "read_papers" || node.kind == "read_dataset" || node.kind == "dataset_analysis" {
                validateResourceReferences(node: node, workflow: workflow, issues: &issues)
                if node.kind == "read_dataset" || node.kind == "dataset_analysis",
                   let datasetID = node.parameters["dataset_id"]?.stringValue,
                   !datasetID.isEmpty,
                   UUID(uuidString: datasetID) == nil {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "dataset_id 不是有效 UUID"))
                }
            }
            if node.kind == "dataset_analysis" {
                let hasDatasetEdge = workflow.edges.contains { $0.targetNodeID == node.id && $0.targetPortID == "dataset" }
                let datasetID = node.parameters["dataset_id"]?.stringValue ?? ""
                if !hasDatasetEdge && datasetID.isEmpty {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "请连接数据集输入或选择数据集 ID"))
                }
            }
            if node.kind == "chemistry_descriptors" {
                let hasSMILESEdge = workflow.edges.contains { $0.targetNodeID == node.id && $0.targetPortID == "smiles" }
                let smiles = node.parameters["smiles"]?.stringValue ?? ""
                if !hasSMILESEdge && smiles.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "请输入 SMILES 或连接上游文本"))
                }
                if smiles.count > 4_096 {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "SMILES 不得超过 4096 字符"))
                }
            }
            if node.kind == "literature_search" {
                let hasQueryEdge = workflow.edges.contains { $0.targetNodeID == node.id && $0.targetPortID == "query" }
                let query = node.parameters["query"]?.stringValue ?? ""
                if !hasQueryEdge && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "请输入文献查询词或连接上游文本"))
                }
                if query.count > 500 {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "查询词不得超过 500 字符"))
                }
            }
            if node.kind == "agent_analysis" {
                let profileID = node.parameters["model_profile_id"]?.stringValue ?? ""
                if !profileID.isEmpty,
                   UUID(uuidString: profileID) == nil {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "模型配置 ID 无效"))
                }
            }
            if let timeout = parameter(WorkflowNodePolicy.timeoutSeconds)?.intValue,
               !(1...WorkflowNodePolicy.maxTimeout).contains(timeout) {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "超时时间必须为 1–\(WorkflowNodePolicy.maxTimeout) 秒"))
            }
            if let retries = parameter(WorkflowNodePolicy.retryCount)?.intValue,
               !(0...WorkflowNodePolicy.maxRetryCount).contains(retries) {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "失败重试次数必须为 0–\(WorkflowNodePolicy.maxRetryCount)"))
            }
            if let policy = parameter(WorkflowNodePolicy.failurePolicy)?.stringValue,
               ![WorkflowNodePolicy.failureContinue, WorkflowNodePolicy.failureStop].contains(policy) {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "未知的失败策略：\(policy)"))
            }
            if node.kind == "note_approval" {
                let title = parameter("title")?.stringValue ?? "工作流研究笔记"
                if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "笔记标题不能为空"))
                }
            }
        }

        for edge in workflow.edges {
            guard let source = nodesByID[edge.sourceNodeID], let target = nodesByID[edge.targetNodeID] else {
                issues.append(WorkflowValidationIssue(edgeID: edge.id, message: "连线的一端节点已不存在"))
                continue
            }
            guard let output = WorkflowGraph.sourcePort(node: source, edge: edge) else {
                issues.append(WorkflowValidationIssue(nodeID: source.id, edgeID: edge.id, message: "连线引用了不存在的输出端口"))
                continue
            }
            guard let input = WorkflowGraph.targetPort(node: target, edge: edge) else {
                issues.append(WorkflowValidationIssue(nodeID: target.id, edgeID: edge.id, message: "连线引用了不存在的输入端口"))
                continue
            }
            if !input.kind.accepts(output.kind) {
                issues.append(WorkflowValidationIssue(
                    nodeID: target.id,
                    edgeID: edge.id,
                    message: "类型不匹配：\(output.kind.displayName) → \(input.kind.displayName)"
                ))
            }
            let duplicates = workflow.edges.filter { $0.targetNodeID == edge.targetNodeID && $0.targetPortID == edge.targetPortID }
            if duplicates.count > 1 && !input.allowsMultipleConnections {
                issues.append(WorkflowValidationIssue(
                    nodeID: target.id,
                    edgeID: edge.id,
                    message: "输入端口“\(input.name)”有多个上游，请只保留一条连线"
                ))
            }
        }

        if WorkflowGraph.topologicalLevels(workflow: workflow) == nil {
            let cyclicIDs = WorkflowGraph.cycleNodeIDs(in: workflow)
            for nodeID in cyclicIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                issues.append(WorkflowValidationIssue(nodeID: nodeID, message: "节点位于环路中，无法确定执行顺序；请断开一条回边"))
            }
            if cyclicIDs.isEmpty {
                issues.append(WorkflowValidationIssue(message: "工作流包含无效环路或连线"))
            }
        }
        return issues
    }

    private func validateResourceReferences(node: WorkflowNode, workflow: ResearchWorkflow, issues: inout [WorkflowValidationIssue]) {
        let projectID = workflow.projectID
        let incoming = workflow.edges.filter { $0.targetNodeID == node.id }

        for edge in incoming {
            guard let source = workflow.node(edge.sourceNodeID) else { continue }
            if source.kind == "read_papers" && edge.sourcePortID == "citations" {
                continue
            }
        }

        if node.kind == "read_papers" {
            let directIDs = resourceIDs(in: node)
            for id in directIDs {
                guard let paper = store.papers.first(where: { $0.id == id }) else {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "论文 \(id.uuidString.prefix(8)) 不存在，请重新选择项目资料"))
                    continue
                }
                guard paper.projectID == projectID else {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "论文《\(paper.title)》不属于当前项目"))
                    continue
                }
                guard let fileName = paper.fileName, !fileName.isEmpty,
                      FileManager.default.fileExists(atPath: store.paperFileURL(paper)?.path ?? "") else {
                    issues.append(WorkflowValidationIssue(nodeID: node.id, message: "论文《\(paper.title)》的 PDF 文件缺失"))
                    continue
                }
            }
        }

        if node.kind == "read_dataset" || node.kind == "dataset_analysis",
           let datasetIDText = node.parameters["dataset_id"]?.stringValue,
           !datasetIDText.isEmpty,
           let datasetID = UUID(uuidString: datasetIDText) {
            guard let dataset = store.datasets.first(where: { $0.id == datasetID }) else {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "所选数据集不存在，请重新选择"))
                return
            }
            guard dataset.projectID == projectID else {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "数据集《\(dataset.name)》不属于当前项目"))
                return
            }
            guard FileManager.default.fileExists(atPath: store.datasetFileURL(dataset).path) else {
                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "数据集《\(dataset.name)》的源文件缺失"))
                return
            }
        }

        for edge in incoming {
            guard let source = workflow.node(edge.sourceNodeID) else { continue }
            if source.kind == "project_input",
               (edge.sourcePortID == "papers" || edge.sourcePortID == "datasets") {
                if let projectID, store.projects.contains(where: { $0.id == projectID }) {
                    if edge.sourcePortID == "papers" {
                        let projectPapers = store.papers.filter { $0.projectID == projectID }
                        if projectPapers.isEmpty {
                            issues.append(WorkflowValidationIssue(nodeID: node.id, message: "当前项目没有可读取的 PDF；请先导入论文"))
                        }
                        for paper in projectPapers {
                            guard let fileName = paper.fileName, !fileName.isEmpty,
                                  FileManager.default.fileExists(atPath: store.paperFileURL(paper)?.path ?? "") else {
                                issues.append(WorkflowValidationIssue(nodeID: node.id, message: "论文《\(paper.title)》的 PDF 文件缺失"))
                                continue
                            }
                        }
                    }
                    if edge.sourcePortID == "datasets" {
                        let projectDatasets = store.datasets.filter { $0.projectID == projectID }
                        if projectDatasets.isEmpty {
                            issues.append(WorkflowValidationIssue(nodeID: node.id, message: "当前项目没有可检查的数据集；请先导入 CSV"))
                        }
                        for dataset in projectDatasets where !FileManager.default.fileExists(atPath: store.datasetFileURL(dataset).path) {
                            issues.append(WorkflowValidationIssue(nodeID: node.id, message: "数据集《\(dataset.name)》的源文件缺失"))
                        }
                    }
                }
                continue
            }
            if edge.sourcePortID == "papers" || edge.sourcePortID == "dataset" {
                // Values from other nodes are checked at execution time because their IDs are produced dynamically.
                continue
            }
        }
    }

    private func resourceIDs(in node: WorkflowNode) -> [UUID] {
        guard node.kind == "read_papers",
              let raw = node.parameters["paper_ids"]?.stringArrayValue else { return [] }
        return raw.compactMap(UUID.init(uuidString:))
    }
}
