import Foundation

// MARK: - 规划 JSON

struct MissionPlanDraft: Equatable {
    var tasks: [MissionTask]
}

enum MissionPlanParser {
    /// 解析规划模型输出。支持 ```json 围栏、前后说明与 kind 别名。
    static func parse(_ text: String) -> MissionPlanDraft? {
        guard let json = extractJSON(text),
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let rawTasks = (object["tasks"] as? [Any]) ?? (object["steps"] as? [Any]) ?? []
        guard !rawTasks.isEmpty else { return nil }

        var tasks: [MissionTask] = []
        var idByClientID: [String: UUID] = [:]
        // 第一遍：建立 ID。
        for raw in rawTasks {
            guard let dict = raw as? [String: Any] else { return nil }
            let clientID = (dict["id"] as? String) ?? (dict["taskID"] as? String) ?? UUID().uuidString
            let title = (dict["title"] as? String) ?? (dict["name"] as? String) ?? "研究任务"
            let kindRaw = (dict["kind"] as? String) ?? (dict["type"] as? String) ?? "generic"
            let kind = MissionTaskKind(alias: kindRaw)
            let instruction = (dict["instruction"] as? String) ?? (dict["task"] as? String)
                ?? (dict["description"] as? String) ?? title
            let task = MissionTask(
                clientTaskID: clientID,
                title: title,
                kind: kind,
                instruction: instruction
            )
            tasks.append(task)
            idByClientID[clientID] = task.id
        }
        // 第二遍：依赖。
        for (index, raw) in rawTasks.enumerated() {
            guard let dict = raw as? [String: Any] else { return nil }
            let deps = (dict["dependsOn"] as? [Any]) ?? (dict["dependencies"] as? [Any]) ?? []
            var ids: [UUID] = []
            for dep in deps {
                guard let clientID = dep as? String, let uuid = idByClientID[clientID] else { return nil }
                if !ids.contains(uuid) { ids.append(uuid) }
            }
            tasks[index].dependsOn = ids
            if let capabilityRaw = dict["capability"] as? String,
               let capability = ModelCapability(rawValue: capabilityRaw) {
                tasks[index].requiredCapability = capability
            }
        }
        return MissionPlanDraft(tasks: tasks)
    }

    private static func extractJSON(_ text: String) -> String? {
        if let fenced = text.range(of: "```json"),
           let end = text.range(of: "```", range: fenced.upperBound..<text.endIndex) {
            return String(text[fenced.upperBound..<end.lowerBound])
        }
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first < last else { return nil }
        return String(text[first...last])
    }

    static let plannerPrompt = """
    你是自主研究任务编排器。把用户的研究问题拆成有依赖关系、可独立执行的任务图。
    只输出 JSON，格式：
    {"tasks":[{"id":"t1","title":"...","kind":"literature_search|evidence_synthesis|data_analysis|fit_model|make_figure|code|writing|report|website|slides|latex|generic","instruction":"具体、可交付的指令","dependsOn":[]}]}

    规则：
    1. 通常包含：文献/资料检索、证据综合（默认必需）、必要的数据分析/建模/绘图、研究正文与用户明确选择的呈现格式；不需要的步骤不要加。
    2. dependsOn 只能引用前面任务的 id；无依赖的任务可并行；不要让所有节点都依赖全部前置。
    3. 每个 instruction 写清输入、要做什么、产出什么文件或结论；不得要求编造文献、数据或结果。
    4. 涉及代码时明确输入数据与输出（results.json / figures）；不要假设不存在的数据集。
    5. 证据综合任务必须生成可追溯矩阵与参考文献；正文必须区分结果、推断、局限与结论，引用能回到真实来源。
    6. 最多 14 个任务；不要输出 JSON 以外的解释。
    """
}

extension MissionTaskKind {
    init(alias raw: String) {
        let value = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        switch value {
        case "search", "literature", "literature-search", "literature_search": self = .literatureSearch
        case "evidence", "synthesis", "evidence_synthesis": self = .evidenceSynthesis
        case "data", "data_analysis", "dataset_analysis", "statistics": self = .dataAnalysis
        case "model", "fit", "fit_model", "simulation": self = .fitModel
        case "figure", "chart", "plot", "make_figure": self = .makeFigure
        case "python", "script", "code", "code_task": self = .code
        case "write", "writing", "analysis", "agent_analysis": self = .writing
        case "report", "research_report": self = .report
        case "web", "website", "site": self = .website
        case "slides", "ppt", "pptx", "keynote": self = .slides
        case "latex", "pdf", "tex": self = .latex
        default: self = .generic
        }
    }
}

// MARK: - DAG 校验与 Workflow 映射

struct MissionGraphIssue: Equatable {
    var taskID: UUID?
    var message: String
}

enum MissionGraphBuilder {
    static func validate(_ tasks: [MissionTask]) -> [MissionGraphIssue] {
        guard !tasks.isEmpty else { return [MissionGraphIssue(taskID: nil, message: "任务图为空")] }
        var issues: [MissionGraphIssue] = []
        let ids = Set(tasks.map(\.id))
        if ids.count != tasks.count {
            issues.append(MissionGraphIssue(taskID: nil, message: "存在重复任务 ID"))
        }
        for task in tasks {
            if task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(.init(taskID: task.id, message: "任务标题为空"))
            }
            if task.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(.init(taskID: task.id, message: "任务指令为空"))
            }
            for dep in task.dependsOn where !ids.contains(dep) {
                issues.append(.init(taskID: task.id, message: "依赖了不存在的任务"))
            }
            if task.dependsOn.contains(task.id) {
                issues.append(.init(taskID: task.id, message: "任务不能依赖自己"))
            }
        }
        if hasCycle(tasks) {
            issues.append(.init(taskID: nil, message: "任务依赖存在环路"))
        }
        return issues
    }

    static func hasCycle(_ tasks: [MissionTask]) -> Bool {
        var indegree: [UUID: Int] = [:]
        var outgoing: [UUID: [UUID]] = [:]
        for task in tasks {
            indegree[task.id, default: 0] += task.dependsOn.count
            for dep in task.dependsOn { outgoing[dep, default: []].append(task.id) }
        }
        var queue = tasks.filter { indegree[$0.id, default: 0] == 0 }.map(\.id)
        var visited = 0
        while !queue.isEmpty {
            let id = queue.removeFirst()
            visited += 1
            for next in outgoing[id, default: []] {
                indegree[next, default: 0] -= 1
                if indegree[next, default: 0] == 0 { queue.append(next) }
            }
        }
        return visited != tasks.count
    }

    /// 确定性裁掉未选择的交付分支，并把被删节点的上游依赖转接到下游。
    static func filtering(_ tasks: [MissionTask], deliverables: MissionDeliverableSelection) -> [MissionTask] {
        let selected = deliverables.items
        var removed = Set<UUID>()
        for task in tasks {
            switch task.kind {
            case .website where !selected.contains(.website),
                 .slides where !selected.contains(.slides),
                 .latex where !selected.contains(.report):
                removed.insert(task.id)
            case .report where !selected.contains(.report) && !selected.contains(.website) && !selected.contains(.slides):
                removed.insert(task.id)
            case .writing where !selected.contains(.report) && !selected.contains(.website) && !selected.contains(.slides):
                let title = task.title.lowercased()
                let reportWords = ["报告", "综述", "正文", "论文", "研究总览", "report", "review", "draft"]
                if reportWords.contains(where: { title.contains($0) }) {
                    removed.insert(task.id)
                }
            default:
                break
            }
        }
        guard !removed.isEmpty else { return tasks }
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        func replacements(_ id: UUID, visiting: inout Set<UUID>) -> [UUID] {
            guard removed.contains(id), let task = byID[id], !visiting.contains(id) else { return [id] }
            visiting.insert(id)
            var result: [UUID] = []
            for dependency in task.dependsOn {
                for replacement in replacements(dependency, visiting: &visiting) where replacement != id {
                    if !result.contains(replacement) { result.append(replacement) }
                }
            }
            visiting.remove(id)
            return result
        }
        return tasks.compactMap { original in
            guard !removed.contains(original.id) else { return nil }
            var task = original
            if task.kind == .report, !selected.contains(.report) {
                task.kind = .writing
            }
            var dependencies: [UUID] = []
            for dependency in task.dependsOn {
                var visiting = Set<UUID>()
                for replacement in replacements(dependency, visiting: &visiting) where replacement != task.id {
                    if !dependencies.contains(replacement) { dependencies.append(replacement) }
                }
            }
            task.dependsOn = dependencies
            return task
        }
    }

    /// 证据链不可被模型或交付物开关删掉：缺少证据综合时补建一个真实阶段。
    static func ensuringEvidenceChain(_ tasks: [MissionTask]) -> [MissionTask] {
        guard !tasks.contains(where: { $0.kind == .evidenceSynthesis }) else { return tasks }
        let searches = tasks.filter { $0.kind == .literatureSearch }
        let evidence = MissionTask(
            title: "证据综合与来源核验",
            kind: .evidenceSynthesis,
            instruction: "汇总检索与阅读结果，生成主张—来源—立场—核验状态矩阵、真实参考文献、冲突与缺口；不得编造 DOI、引文或结论。",
            dependsOn: searches.map(\.id)
        )
        var result = tasks + [evidence]

        // 找出检索任务的祖先，避免给“反向被检索依赖”的节点加边而形成环。
        var ancestorsOfSearch = Set<UUID>()
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        func visitAncestors(_ id: UUID) {
            for dependency in byID[id]?.dependsOn ?? [] where ancestorsOfSearch.insert(dependency).inserted {
                visitAncestors(dependency)
            }
        }
        for search in searches { visitAncestors(search.id) }

        for index in result.indices where result[index].id != evidence.id {
            let kind = result[index].kind
            guard [.writing, .report, .website, .slides, .latex, .generic].contains(kind),
                  !ancestorsOfSearch.contains(result[index].id),
                  !result[index].dependsOn.contains(evidence.id) else { continue }
            result[index].dependsOn.append(evidence.id)
        }
        return validate(result).isEmpty ? result : tasks
    }

    static let deliverablesPromptPrefix = """
    证据链是所有研究任务的默认组成，不是可选交付物：必须保留检索式与来源、真实题录/引文、主张—证据矩阵、支持/反对/单一来源/待核验状态、关键局限。
    科研成果通常包含：研究问题与目标、方法/材料或数据、结果、讨论与局限、结论、参考文献；综述还应说明检索范围、筛选标准与证据综合方法。根据任务类型取舍，不要机械套用空章节。
    用户选择的最终呈现格式必须严格遵守：只规划被勾选的报告、网站、幻灯片、代码与结果包。
    即使没有勾选报告，也必须保留证据矩阵与参考来源；不要为了“完整”额外规划网页、PPT、PDF 或无关代码。
    只有用户明确要求知网/CNKI/浏览器检索或登录特定数据库时，才在文献检索任务 instruction 中写明“使用浏览器访问知网”；普通公开题录调研优先 Crossref，不要默认要求操作网页。
    """

    /// 按依赖深度分层，供 UI 与布局使用。
    static func levels(_ tasks: [MissionTask]) -> [[MissionTask]] {
        var depth: [UUID: Int] = [:]
        func depthOf(_ task: MissionTask, visiting: inout Set<UUID>) -> Int {
            if let value = depth[task.id] { return value }
            guard !visiting.contains(task.id) else { return 0 }
            visiting.insert(task.id)
            let deps = tasks.filter { task.dependsOn.contains($0.id) }
            let value = deps.isEmpty ? 0 : deps.map { depthOf($0, visiting: &visiting) + 1 }.max() ?? 0
            visiting.remove(task.id)
            depth[task.id] = value
            return value
        }
        for task in tasks {
            var visiting = Set<UUID>()
            _ = depthOf(task, visiting: &visiting)
        }
        let maxDepth = depth.values.max() ?? 0
        return (0...maxDepth).map { level in
            tasks.filter { depth[$0.id] == level }
        }.filter { !$0.isEmpty }
    }

    @MainActor
    static func makeWorkflow(mission: ResearchMission, registry: WorkflowNodeRegistry) -> ResearchWorkflow {
        // 画布卡片是可执行步骤，不是任务清单的副本。一个阶段可能拆成
        // “正文撰写 + 文件导出”等多个节点，最后还有无任务归属的清单汇总节点；
        // missionTaskID 只负责把多个执行节点的状态聚合回高层阶段。
        var nodes: [WorkflowNode] = []
        var nodeIDsByTask: [UUID: [UUID]] = [:]
        var internalEdges: [(source: UUID, target: UUID)] = []
        let selectedKinds = mission.deliverables.exportKinds

        @discardableResult
        func appendNode(
            taskID: UUID?,
            kind: String,
            title: String,
            instruction: String,
            profileID: UUID?,
            exportKinds: Set<String>? = nil
        ) -> UUID {
            var node = registry.definition(for: kind)?.makeNode(x: 60, y: 60)
                ?? WorkflowNode(
                    kind: "agent_analysis", title: title, x: 60, y: 60,
                    inputs: [.input("documents", "资料", .markdown, required: false, multiple: true)],
                    outputs: [.output("report", "结果", .markdown)]
                )
            node.missionTaskID = taskID
            node.title = title
            node.parameters["instruction"] = .string(instruction)
            node.parameters["title"] = .string(title)
            if !instruction.isEmpty { node.parameters["query"] = .string(instruction) }
            node.parameters["mission_id"] = .string(mission.id.uuidString)
            node.parameters["deliverables"] = .stringArray(mission.deliverables.items.map(\.rawValue).sorted())
            if let exportKinds {
                node.parameters["export_kinds"] = .stringArray(exportKinds.sorted())
            }
            if let profileID {
                node.parameters["model_profile_id"] = .string(profileID.uuidString)
            }
            nodes.append(node)
            if let taskID { nodeIDsByTask[taskID, default: []].append(node.id) }
            return node.id
        }

        let reportFileKinds = selectedKinds.intersection(["markdown", "html", "tex", "pdf"])
        for task in mission.tasks {
            switch task.kind {
            case .report where mission.deliverables.items.contains(.report):
                let writingID = appendNode(
                    taskID: task.id, kind: "agent_analysis",
                    title: task.title, instruction: task.instruction,
                    profileID: task.forcedProfileID
                )
                if !reportFileKinds.isEmpty {
                    let exportID = appendNode(
                        taskID: nil, kind: "mission_export",
                        title: "导出研究报告", instruction: task.instruction,
                        profileID: task.forcedProfileID, exportKinds: reportFileKinds
                    )
                    internalEdges.append((writingID, exportID))
                }
            case .report:
                // 未勾选研究报告时，报告任务只作为网站/幻灯片的正文来源，不生成报告文件。
                appendNode(
                    taskID: task.id, kind: "agent_analysis", title: task.title,
                    instruction: task.instruction, profileID: task.forcedProfileID
                )
            case .latex:
                appendNode(
                    taskID: task.id, kind: "mission_export", title: task.title,
                    instruction: task.instruction, profileID: task.forcedProfileID,
                    exportKinds: selectedKinds.intersection(["tex", "pdf"])
                )
            case .website:
                appendNode(
                    taskID: task.id, kind: "mission_export", title: task.title,
                    instruction: task.instruction, profileID: task.forcedProfileID,
                    exportKinds: ["web"]
                )
            case .slides:
                appendNode(
                    taskID: task.id, kind: "mission_export", title: task.title,
                    instruction: task.instruction, profileID: task.forcedProfileID,
                    exportKinds: ["pptx", "keynote"]
                )
            default:
                appendNode(
                    taskID: task.id, kind: workflowKind(for: task.kind, deliverables: mission.deliverables),
                    title: task.title, instruction: task.instruction,
                    profileID: task.forcedProfileID
                )
            }
        }

        var edges: [WorkflowEdge] = []
        func connect(sourceID: UUID, targetID: UUID) {
            guard let source = nodes.first(where: { $0.id == sourceID }),
                  let target = nodes.first(where: { $0.id == targetID }) else { return }
            for pair in preferredConnections(source: source, target: target) {
                // 多资料端口允许多路汇入；单连接端口被占用时跳过该条，避免校验失败。
                let occupiedPorts = Set(edges.filter { $0.targetNodeID == targetID }.map(\.targetPortID))
                guard pair.target.allowsMultipleConnections || !occupiedPorts.contains(pair.target.id) else { continue }
                let alreadyConnected = edges.contains {
                    $0.sourceNodeID == sourceID && $0.sourcePortID == pair.source.id
                        && $0.targetNodeID == targetID && $0.targetPortID == pair.target.id
                }
                guard !alreadyConnected else { continue }
                edges.append(WorkflowEdge(
                    sourceNodeID: sourceID,
                    sourcePortID: pair.source.id,
                    targetNodeID: targetID,
                    targetPortID: pair.target.id
                ))
            }
        }

        for task in mission.tasks {
            let targetIDs = nodeIDsByTask[task.id] ?? []
            for dependency in task.dependsOn {
                for sourceID in nodeIDsByTask[dependency] ?? [] {
                    for targetID in targetIDs { connect(sourceID: sourceID, targetID: targetID) }
                }
            }
        }
        // The planner occasionally returns an empty dependency list for a
        // logically ordered research plan. Do not render a pile of unrelated
        // cards: preserve array order as a conservative linear backbone only
        // when the graph has no dependency edges at all.
        if edges.isEmpty, mission.tasks.count > 1 {
            for (previous, current) in zip(mission.tasks, mission.tasks.dropFirst()) {
                for sourceID in nodeIDsByTask[previous.id] ?? [] {
                    for targetID in nodeIDsByTask[current.id] ?? [] {
                        connect(sourceID: sourceID, targetID: targetID)
                    }
                }
            }
        }
        for edge in internalEdges { connect(sourceID: edge.source, targetID: edge.target) }

        if mission.deliverables.items.contains(.codeAndData) {
            let archiveID = appendNode(
                taskID: nil, kind: "mission_archive", title: "打包代码与结果",
                instruction: "归档 code、data、figures、models、logs 与证据/清单文件", profileID: nil
            )
            let producers = nodes.filter {
                $0.id != archiveID && ["mission_code", "mission_evidence", "literature_search"].contains($0.kind)
            }.map(\.id)
            for sourceID in producers { connect(sourceID: sourceID, targetID: archiveID) }
        }

        // 最终清单节点不属于任何高层任务：它只汇总所有末端执行节点的文件。
        let manifestID = appendNode(
            taskID: nil, kind: "mission_manifest", title: "汇总交付清单",
            instruction: "核对并登记本次 Mission 的全部交付文件", profileID: nil
        )
        let outgoing = Set(edges.map(\.sourceNodeID))
        let sinks = nodes.filter { $0.id != manifestID && !outgoing.contains($0.id) }.map(\.id)
        for sourceID in sinks { connect(sourceID: sourceID, targetID: manifestID) }

        var workflow = ResearchWorkflow(
            name: "Mission · \(mission.question.prefix(40))",
            projectID: mission.projectID,
            nodes: nodes,
            edges: edges
        )
        layout(&workflow)
        return workflow
    }

    /// Repairs older Mission graphs whose planner returned no dependencies or
    /// whose nodes lost `missionTaskID` across versions. Matching by task title
    /// is only a compatibility fallback for local archives.
    @MainActor
    static func repairedWorkflow(_ workflow: ResearchWorkflow, mission: ResearchMission) -> ResearchWorkflow {
        guard !mission.tasks.isEmpty else { return workflow }
        var repaired = workflow
        let nodesByTask: [UUID: [WorkflowNode]] = mission.tasks.reduce(into: [:]) { result, task in
            let linked = repaired.nodes.filter {
                $0.missionTaskID == task.id || $0.title == task.title
            }
            if !linked.isEmpty { result[task.id] = linked }
        }
        guard !nodesByTask.isEmpty else { return workflow }

        func append(from sourceID: UUID, to targetID: UUID) {
            guard let source = repaired.nodes.first(where: { $0.id == sourceID }),
                  let target = repaired.nodes.first(where: { $0.id == targetID }) else { return }
            for pair in preferredConnections(source: source, target: target) {
                let occupied = Set(repaired.edges.filter { $0.targetNodeID == targetID }.map(\.targetPortID))
                guard pair.target.allowsMultipleConnections || !occupied.contains(pair.target.id) else { continue }
                guard !repaired.edges.contains(where: {
                    $0.sourceNodeID == sourceID && $0.sourcePortID == pair.source.id
                        && $0.targetNodeID == targetID && $0.targetPortID == pair.target.id
                }) else { continue }
                repaired.edges.append(WorkflowEdge(
                    sourceNodeID: sourceID,
                    sourcePortID: pair.source.id,
                    targetNodeID: targetID,
                    targetPortID: pair.target.id
                ))
            }
        }

        for task in mission.tasks {
            for dependency in task.dependsOn {
                for source in nodesByTask[dependency] ?? [] {
                    for target in nodesByTask[task.id] ?? [] {
                        append(from: source.id, to: target.id)
                    }
                }
            }
        }
        if repaired.edges.isEmpty {
            for (previous, current) in zip(mission.tasks, mission.tasks.dropFirst()) {
                for source in nodesByTask[previous.id] ?? [] {
                    for target in nodesByTask[current.id] ?? [] {
                        append(from: source.id, to: target.id)
                    }
                }
            }
        }
        if repaired.edges.count != workflow.edges.count {
            layout(&repaired)
        }
        return repaired
    }

    /// 每个依赖最多连接“主文本 + 文件”两条语义边，避免同一内容灌入多个端口。
    static func preferredConnections(source: WorkflowNode, target: WorkflowNode) -> [(source: WorkflowPort, target: WorkflowPort)] {
        func connect(inputID: String, outputIDs: [String]) -> (source: WorkflowPort, target: WorkflowPort)? {
            guard let input = target.inputs.first(where: { $0.id == inputID && $0.id != "when" }) else { return nil }
            let compatible = source.outputs.filter { input.kind.accepts($0.kind) }
            guard let output = outputIDs.compactMap({ id in compatible.first { $0.id == id } }).first
                ?? compatible.first else { return nil }
            return (output, input)
        }

        var result: [(source: WorkflowPort, target: WorkflowPort)] = []
        if let files = connect(inputID: "files", outputIDs: ["files", "file", "attachments"])
            ?? connect(inputID: "attachments", outputIDs: ["files", "file", "attachments"]) {
            result.append(files)
        }

        let textTargetIDs = source.kind == "mission_evidence"
            ? ["evidence", "documents", "report", "text"]
            : ["documents", "report", "text", "evidence"]
        let textOutputIDs = ["report", "text", "guidance", "materials", "result"]
        for inputID in textTargetIDs {
            if let text = connect(inputID: inputID, outputIDs: textOutputIDs) {
                result.append(text)
                break
            }
        }
        return result
    }

    /// 首次自动布局：按真实节点连线的拓扑深度分层，使用实际端口高度与列宽。
    static func layout(_ workflow: inout ResearchWorkflow) {
        let ids = Set(workflow.nodes.map(\.id))
        var indegree = Dictionary(uniqueKeysWithValues: workflow.nodes.map { ($0.id, 0) })
        var outgoing: [UUID: [UUID]] = [:]
        for edge in workflow.edges where ids.contains(edge.sourceNodeID) && ids.contains(edge.targetNodeID) {
            // 同一对节点的文本/文件两条边只计一次拓扑依赖。
            if outgoing[edge.sourceNodeID, default: []].contains(edge.targetNodeID) { continue }
            indegree[edge.targetNodeID, default: 0] += 1
            outgoing[edge.sourceNodeID, default: []].append(edge.targetNodeID)
        }
        var level: [UUID: Int] = [:]
        var queue = workflow.nodes.filter { indegree[$0.id] == 0 }.map(\.id)
        for id in queue { level[id] = 0 }
        var processed = 0
        while !queue.isEmpty {
            let id = queue.removeFirst()
            processed += 1
            for target in outgoing[id] ?? [] {
                level[target] = max(level[target] ?? 0, (level[id] ?? 0) + 1)
                indegree[target, default: 0] -= 1
                if indegree[target] == 0 { queue.append(target) }
            }
        }
        if processed < workflow.nodes.count {
            for node in workflow.nodes where level[node.id] == nil { level[node.id] = 0 }
        }

        let columns = Dictionary(grouping: workflow.nodes, by: { level[$0.id] ?? 0 })
        let columnGap: Double = 104
        let rowGap: Double = 42
        var x: Double = 56
        for depth in columns.keys.sorted() {
            let nodes = columns[depth] ?? []
            let width = nodes.map(\.width).max() ?? 214
            var y: Double = 56
            for node in nodes {
                guard let index = workflow.nodes.firstIndex(where: { $0.id == node.id }) else { continue }
                workflow.nodes[index].x = x
                workflow.nodes[index].y = y
                let height = WorkflowCanvasGeometry.estimatedHeight(workflow.nodes[index])
                y += max(150, Double(height)) + rowGap
            }
            x += width + columnGap
        }
        workflow.viewport = .initial
    }

    static func workflowKind(for kind: MissionTaskKind, deliverables: MissionDeliverableSelection = .init()) -> String {
        switch kind {
        case .literatureSearch: "literature_search"
        case .evidenceSynthesis: "mission_evidence"
        case .dataAnalysis, .fitModel, .makeFigure, .code: "mission_code"
        case .report, .website, .slides, .latex: "mission_export"
        case .writing, .generic, .plan: "agent_analysis"
        }
    }
}

// MARK: - 模板（学科无关）

enum MissionTemplate: String, CaseIterable, Identifiable {
    case literatureReview, dataStudy, modeling, fullDelivery

    var id: String { rawValue }
    var title: String {
        switch self {
        case .literatureReview: "文献综述"
        case .dataStudy: "数据研究"
        case .modeling: "建模/仿真"
        case .fullDelivery: "完整研究与交付"
        }
    }

    @MainActor
    func tasks(question: String) -> [MissionTask] {
        func make(_ title: String, _ kind: MissionTaskKind, _ instruction: String, deps: [UUID] = []) -> MissionTask {
            MissionTask(title: title, kind: kind, instruction: instruction, dependsOn: deps)
        }
        let search = make("检索相关文献", .literatureSearch, "围绕阿司匹林及目标问题生成多组中英文检索式，优先获取合成路线、工艺改进与比较研究的真实题录并去重：\(question)")
        let evidence = make("交叉论证与证据矩阵", .evidenceSynthesis, "核验题录与已有摘要/全文，区分支持/反对/单一来源，生成证据矩阵；不得把标题推测写成论文结论。", deps: [search.id])
        switch self {
        case .literatureReview:
            let report = make("撰写综述", .writing, "基于证据矩阵撰写综述，明确共识、分歧、缺口与限制。", deps: [evidence.id])
            let export = make("生成报告与幻灯片", .report, "汇总为 Markdown/HTML/LaTeX/PDF、网站与 PPTX。", deps: [report.id, evidence.id])
            return [search, evidence, report, export]
        case .dataStudy, .modeling:
            let data = make("数据检查与分析", .dataAnalysis, "检查可用数据，完成统计/拟合，输出 results.json 与图表。", deps: [search.id])
            let report = make("撰写研究报告", .writing, "结合证据与真实分析结果撰写报告，数字必须来自 results.json。", deps: [evidence.id, data.id])
            let export = make("完整交付物", .report, "生成报告、网站、PPTX 与复现记录。", deps: [report.id])
            return [search, evidence, data, report, export]
        case .fullDelivery:
            let data = make("数据/模型与图表", .fitModel, "根据问题选择合适的数据或模型方法，生成可复现代码、results.json 与图表；无数据时明确说明并仅做文献综合。", deps: [search.id])
            let report = make("综合论证与撰写", .writing, "整合文献证据、数据与模型结果，形成结论、局限与下一步。", deps: [evidence.id, data.id])
            let export = make("报告/网站/幻灯片", .report, "生成全部交付格式与 manifest。", deps: [report.id])
            return [search, evidence, data, report, export]
        }
    }
}
