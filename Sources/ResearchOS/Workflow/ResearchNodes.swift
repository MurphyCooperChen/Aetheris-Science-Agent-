import Foundation

enum ResearchNodes {
    @MainActor
    static func makeExecutor(kind: String) -> (any WorkflowNodeExecutor)? {
        switch kind {
        case "project_input", "read_papers", "read_dataset", "agent_analysis",
             "report_output", "note_approval", "condition", "checkpoint",
             "dataset_analysis", "chemistry_descriptors", "literature_search",
             "text_input":
            return ResearchNodeExecutor(kind: kind)
        default:
            return nil
        }
    }
}

@MainActor
private struct ResearchNodeExecutor: WorkflowNodeExecutor {
    let kind: String

    func execute(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        switch kind {
        case "project_input":
            return try executeProjectInput(node: node, context: context)
        case "read_papers":
            return try await executeReadPapers(node: node, context: context)
        case "read_dataset":
            return try await executeReadDataset(node: node, context: context)
        case "agent_analysis":
            return try await executeAgentAnalysis(node: node, context: context)
        case "report_output":
            return try executeReportOutput(node: node, context: context)
        case "note_approval":
            return try await executeNoteApproval(node: node, context: context)
        case "condition":
            return try executeCondition(node: node, context: context)
        case "checkpoint":
            return try await executeCheckpoint(node: node, context: context)
        case "dataset_analysis":
            return try await executeDatasetAnalysis(node: node, context: context)
        case "chemistry_descriptors":
            return try await executeChemistryDescriptors(node: node, context: context)
        case "literature_search":
            let instruction = resolvedInstruction(node: node, context: context)
            if context.missionBrowserController != nil,
               Self.shouldUseMissionBrowser(node: node, instruction: instruction) {
                var outputs = try await executeAgentAnalysis(node: node, context: context)
                if let directory = context.missionDirectory,
                   case .markdown(let report)? = outputs["report"]?.payload {
                    let browserDirectory = directory.appendingPathComponent("browser", isDirectory: true)
                    try? FileManager.default.createDirectory(at: browserDirectory, withIntermediateDirectories: true)
                    let url = browserDirectory.appendingPathComponent("literature-\(node.id.uuidString.prefix(8)).md")
                    try? report.write(to: url, atomically: true, encoding: .utf8)
                    let ref = WorkflowFileRef(
                        relativePath: "browser/\(url.lastPathComponent)",
                        fileName: url.lastPathComponent,
                        byteCount: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    )
                    outputs["files"] = WorkflowValue(payload: .fileRefs([ref]))
                }
                return outputs
            }
            return try await executeLiteratureSearch(node: node, context: context)
        case "text_input":
            return try executeTextInput(node: node, context: context)
        default:
            throw WorkflowExecutionError.unsupported(kind)
        }
    }

    // MARK: - Text input

    /// A literal-text source node: lets chat reports and hand-written context
    /// flow into downstream canvas nodes (agent analysis documents port).
    private func executeTextInput(node: WorkflowNode, context: WorkflowExecutionContext) throws -> [String: WorkflowValue] {
        let text = node.parameters["text"]?.stringValue ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkflowExecutionError.invalidParameter("文本输入节点还没有内容")
        }
        context.log(node.id, "提供文本输入（\(text.count) 字）")
        return ["text": WorkflowValue(payload: .markdown(text))]
    }

    // MARK: - Project input

    private func executeProjectInput(node: WorkflowNode, context: WorkflowExecutionContext) throws -> [String: WorkflowValue] {
        let project = try resolveProject(context: context)
        let store = context.workspaceStore
        let papers = store.papers.filter { $0.projectID == project.id }.map(\.id)
        let datasets = store.datasets.filter { $0.projectID == project.id }.map(\.id)
        let info = ProjectInfo(id: project.id, name: project.name, summary: project.summary)
        let json = try ResearchNodeJSON.string(from: info)

        context.log(node.id, "项目边界：\(project.name)；\(papers.count) 篇论文，\(datasets.count) 个数据集")
        return [
            "papers": WorkflowValue(payload: .paperRefs(papers)),
            "datasets": WorkflowValue(payload: .datasetRefs(datasets)),
            "project": WorkflowValue(payload: .json(json))
        ]
    }

    // MARK: - Paper reading

    private func executeReadPapers(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let projectID = try resolveProject(context: context).id
        let store = context.workspaceStore
        let requested = try uuidInputs(for: "papers", node: node, context: context, expected: "论文 ID 集合") { value in
            if case .paperRefs(let ids) = value.payload { return ids }
            return nil
        }

        var uniqueIDs: [UUID] = []
        for id in requested where !uniqueIDs.contains(id) {
            uniqueIDs.append(id)
        }
        let selected = Array(uniqueIDs.prefix(8))
        if uniqueIDs.count > 8 {
            context.log(node.id, "最多读取 8 篇；本次忽略其余 \(uniqueIDs.count - 8) 篇")
        }

        let maxPages = min(max(node.parameters["max_pages"]?.intValue ?? 8, 1), 20)
        let tools = ResearchToolRegistry(store: store)
        var texts: [String] = []
        var citations: [Citation] = []

        for paperID in selected {
            try Task.checkCancellation()
            guard let paper = store.papers.first(where: { $0.id == paperID }) else {
                throw ResearchToolError.invalidArguments("找不到论文 \(paperID.uuidString)")
            }
            guard paper.projectID == projectID else {
                throw ResearchToolError.notAuthorized("论文《\(paper.title)》不属于当前研究项目")
            }

            context.log(node.id, "读取《\(paper.title)》，最多 \(maxPages) 页")
            let arguments = try ResearchNodeJSON.string(from: [
                "paper_id": paperID.uuidString,
                "start_page": 1,
                "max_pages": maxPages
            ])
            let result = try await tools.execute(
                name: "read_paper",
                argumentsJSON: arguments,
                context: AgentContext(projectID: projectID, paperIDs: [paperID])
            )
            texts.append("## \(paper.title)\n\n\(result.content)")
            citations = ResearchNodeEvidence.merge(citations, result.citations)
        }

        if selected.isEmpty {
            context.log(node.id, "没有需要读取的论文")
        } else {
            context.log(node.id, "完成 \(selected.count) 篇论文读取，获得 \(citations.count) 条真实页码引用")
        }

        return [
            "text": WorkflowValue(payload: .text(texts.joined(separator: "\n\n---\n\n"))),
            "citations": WorkflowValue(payload: .citations(citations))
        ]
    }

    // MARK: - Dataset reading

    private func executeReadDataset(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let projectID = try resolveProject(context: context).id
        let store = context.workspaceStore
        let datasetIDs = try uuidInputs(for: "dataset", node: node, context: context, expected: "数据集 ID 集合") { value in
            if case .datasetRefs(let ids) = value.payload { return ids }
            return nil
        }
        guard let datasetID = datasetIDs.first else {
            throw WorkflowExecutionError.missingInput("dataset")
        }
        guard let dataset = store.datasets.first(where: { $0.id == datasetID }) else {
            throw ResearchToolError.invalidArguments("找不到数据集 \(datasetID.uuidString)")
        }
        guard dataset.projectID == projectID else {
            throw ResearchToolError.notAuthorized("数据集《\(dataset.name)》不属于当前研究项目")
        }

        context.log(node.id, "读取数据集《\(dataset.name)》")
        let arguments = try ResearchNodeJSON.string(from: ["dataset_id": datasetID.uuidString])
        let tools = ResearchToolRegistry(store: store)
        let result = try await tools.execute(
            name: "read_dataset_summary",
            argumentsJSON: arguments,
            context: AgentContext(projectID: projectID, datasetIDs: [datasetID])
        )

        let fullTable = try store.fullTable(for: dataset)
        let previewLimit = 100
        let previewRows = Array(fullTable.rows.prefix(previewLimit))
        let table = WorkflowTable(
            headers: fullTable.headers,
            rows: previewRows,
            totalRowCount: fullTable.rows.count,
            truncated: fullTable.rows.count > previewLimit
        )

        var emptyCells = 0
        var seenRows = Set<[String]>()
        var duplicateRows = 0
        for row in fullTable.rows {
            for index in 0..<fullTable.headers.count {
                let value = index < row.count ? row[index] : ""
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emptyCells += 1
                }
            }
            if !seenRows.insert(row).inserted {
                duplicateRows += 1
            }
        }

        let quality = """
        \(result.content)

        ## 工作流质量检查

        - 总行数：\(fullTable.rows.count)
        - 列数：\(fullTable.headers.count)
        - 空单元格：\(emptyCells)
        - 重复行（不计首次出现）：\(duplicateRows)
        - 表格输出：最多 \(previewLimit) 行；\(table.truncated ? "已截断" : "未截断")

        以上检查仅读取原始数据，不会修改数据集。
        """
        context.log(node.id, "数据检查完成：\(fullTable.rows.count) 行，空单元格 \(emptyCells)，重复行 \(duplicateRows)")

        return [
            "table": WorkflowValue(payload: .table(table)),
            "quality": WorkflowValue(payload: .markdown(quality))
        ]
    }

    // MARK: - Agent analysis

    private func executeAgentAnalysis(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let client = try await makeModelClient(node: node, context: context)
        let instruction = resolvedInstruction(node: node, context: context)
        let explicitParameterInstruction = node.parameters["instruction"]?.stringValue ?? ""
        let hasConnectedInstruction = context.workflow.edges.contains {
            $0.targetNodeID == node.id && $0.targetPortID == "instruction"
        }
        let inputs = ResearchNodeInputs.all(context.inputs)
        let citations = ResearchNodeEvidence.allCitations(inputs)
        let rules = """
        你是 Aetheris 的科研分析节点。请使用简体中文完成分析。
        只能依据用户提供的资料，不得编造论文、作者、DOI、数据、页码或引用。
        区分资料事实、基于资料的推断与仍不确定的内容；资料不足时明确说明，不得用外部知识补齐。
        引用只能使用资料中已有的真实引用，格式为 [citation:论文UUID:第N页]；没有对应 UUID 或页码时不要伪造引用标记。
        本轮只进行一次文本分析，不调用任何工具，也不要声称读取了未提供的全文或数据。
        如果任务是研究报告或综述，按问题性质组织为：摘要、研究问题、方法/材料、结果或证据综合、讨论与局限、结论、参考文献；没有真实数据的章节明确写“不适用/未获得”，不得编造。
        事实性结论必须能回到上游证据与引文；区分支持、反对、单一来源和仍待核验的主张，并保留证据缺口。
        """
        let constraintRules = context.executionConstraints
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .enumerated()
            .map { index, text in "约束 \(index + 1)：\(text)" }
            .joined(separator: "\n")
        let combinedRules = constraintRules.isEmpty ? rules : rules + "\n\n## 画布执行约束（用户启用）\n" + constraintRules
        let packet = WorkflowNodeContextBuilder.make(
            node: node,
            workflow: context.workflow,
            upstream: context.inputs,
            instruction: instruction,
            runID: context.runID,
            attemptID: context.attemptID,
            modelID: context.modelProfile?.modelID,
            project: context.project,
            rules: combinedRules
        )
        context.recordNodeContext(node.id, packet)
        let hasInjectedEvidence = packet.blocks.contains { block in
            block.kind == "upstream"
                && block.access == .injected
                && !block.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let hasExplicitInstruction = !explicitParameterInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (hasConnectedInstruction && ResearchNodeInputs.value(for: "instruction", node: node, context: context)
                .flatMap { ResearchNodeEvidence.plainText($0.payload) }?
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        guard hasExplicitInstruction || hasInjectedEvidence else {
            throw WorkflowExecutionError.missingInput("任务说明或上游资料")
        }
        let browserEnabled = context.missionBrowserController != nil
            && Self.shouldUseMissionBrowser(node: node, instruction: instruction)
        if browserEnabled {
            context.log(node.id, "开始受控浏览器检索；最多 5 轮工具调用，登录/验证码由用户手动处理")
        } else {
            context.log(node.id, "开始单次模型分析；上下文包含 \(packet.blocks.count) 个块、\(citations.count) 条已有引用\(packet.truncated ? "，存在截断" : "")")
        }
        let report: String
        if browserEnabled, let browser = context.missionBrowserController {
            report = try await runMissionBrowserAnalysis(
                client: client,
                systemPrompt: packet.systemPrompt + "\n\n" + BrowserAgentTools.systemPromptAddendum,
                userMessage: packet.userMessage,
                node: node,
                context: context,
                browser: browser
            )
        } else {
            let turn = try await client.streamTurn(
                systemPrompt: packet.systemPrompt,
                messages: [ModelWireMessage(role: "user", content: packet.userMessage)],
                tools: [],
                onText: { _ in }
            )
            report = turn.text
            context.log(node.id, "模型返回 \(turn.text.count) 个字符；未执行模型工具调用")
        }

        guard !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkflowExecutionError.invalidParameter("模型未返回有效分析内容；本节点未生成报告，请重试或检查模型响应")
        }
        return [
            "report": WorkflowValue(payload: .markdown(report)),
            "citations": WorkflowValue(payload: .citations(citations))
        ]
    }

    private static func shouldUseMissionBrowser(node: WorkflowNode, instruction: String) -> Bool {
        let text = "\(node.title)\n\(instruction)".lowercased()
        let signals = ["browser_", "知网", "cnki", "浏览器", "网页检索", "在线检索", "打开网页", "登录数据库"]
        return signals.contains { text.contains($0) }
    }

    private func runMissionBrowserAnalysis(
        client: any AgentModelClient,
        systemPrompt: String,
        userMessage: String,
        node: WorkflowNode,
        context: WorkflowExecutionContext,
        browser: MissionBrowserController
    ) async throws -> String {
        var messages = [ModelWireMessage(role: "user", content: userMessage)]
        var logText = ""
        var finalText = ""
        for step in 0..<5 {
            try Task.checkCancellation()
            let turn = try await client.streamTurn(
                systemPrompt: systemPrompt,
                messages: messages,
                tools: BrowserAgentTools.definitions,
                onText: { _ in }
            )
            if turn.toolCalls.isEmpty {
                finalText = turn.text
                break
            }
            messages.append(ModelWireMessage(
                role: "assistant",
                content: turn.text,
                toolCalls: turn.toolCalls,
                reasoningContent: turn.reasoning
            ))
            for call in turn.toolCalls {
                try Task.checkCancellation()
                guard BrowserAgentTools.isBrowserTool(call.name) else {
                    throw ResearchToolError.unknownTool(call.name)
                }
                context.log(node.id, "浏览器步骤 \(step + 1)：\(call.name)")
                var result = ""
                var shouldExecute = true
                if ["browser_navigate", "browser_click", "browser_type"].contains(call.name),
                   let approvalGate = context.missionBrowserApproval {
                    let arguments = (try? BrowserAgentTools.arguments(from: call.argumentsJSON)) ?? [:]
                    var action = "操作网页"
                    var summary = "将执行 \(call.name)。"
                    var destination: String? = browser.domain
                    if call.name == "browser_navigate", let url = arguments["url"] as? String {
                        action = "打开网页"
                        summary = "将访问 \(url)。不会上传任务文件、Cookie 或 API Key；登录、验证码和付费墙需手动处理。"
                        destination = URL(string: url)?.host ?? url
                    } else if let ref = try? BrowserAgentTools.ref(arguments) {
                        let info = try? await browser.inspectElement(ref)
                        let label = info?.label.isEmpty == false ? info!.label : (info?.role ?? "页面元素")
                        if call.name == "browser_type" {
                            let text = (try? BrowserAgentTools.text(arguments)) ?? ""
                            let submit = arguments["submit"] as? Bool ?? false
                            action = submit ? "输入并提交网页表单" : "在网页输入框填写文本"
                            summary = "将在 [\(ref)] \(label) 输入：\(text.prefix(300))\(submit ? "，并请求提交表单" : "，暂不提交")。"
                        } else {
                            action = "点击网页元素"
                            summary = "将点击 [\(ref)] \(label)，可能提交表单或进入外部网站。"
                        }
                    }
                    let request = BrowserApprovalRequest(
                        id: UUID(),
                        conversationID: context.workflow.id,
                        toolCallID: call.id,
                        title: "允许 Agent \(action)？",
                        summary: summary,
                        destination: destination
                    )
                    let decision = await approvalGate(request)
                    if decision != true {
                        shouldExecute = false
                        result = decision == nil
                            ? "任务已取消，浏览器操作未执行。不要声称已打开网页或完成检索。"
                            : "用户拒绝了这次浏览器操作；没有执行导航、点击或输入。不要绕过审批，可请用户手动完成。"
                    }
                }
                if shouldExecute {
                    do {
                        result = try await MissionBrowserToolRunner.execute(
                            call: call,
                            controller: browser,
                            directory: context.missionDirectory
                        )
                    } catch {
                        result = "浏览器操作失败：\(error.localizedDescription)。请重新 snapshot；不要声称已取得未读取的资料。"
                    }
                }
                logText += "\n\n## \(call.name)\n\n\(result)"
                messages.append(ModelWireMessage(
                    role: "tool",
                    content: String(result.prefix(18_000)),
                    toolCallID: call.id,
                    name: call.name
                ))
            }
            if step == 4 {
                let synthesis = try await client.streamTurn(
                    systemPrompt: systemPrompt + "\n工具步骤已达上限。仅根据已经读取的页面结果整理；资料不足处明确标注，不得继续请求工具。",
                    messages: messages,
                    tools: [],
                    onText: { _ in }
                )
                finalText = synthesis.text
            }
        }
        if let directory = context.missionDirectory, !logText.isEmpty {
            let browserDirectory = directory.appendingPathComponent("browser", isDirectory: true)
            try? FileManager.default.createDirectory(at: browserDirectory, withIntermediateDirectories: true)
            let url = browserDirectory.appendingPathComponent("node-\(node.id.uuidString.prefix(8))-research.md")
            let header = "# 浏览器检索记录\n\n节点：\(node.title)\n时间：\(ISO8601DateFormatter().string(from: Date()))\n"
            try? (header + logText).write(to: url, atomically: true, encoding: .utf8)
        }
        context.log(node.id, "浏览器检索结束；整理文本 \(finalText.count) 字符，原始页面摘录已存入 browser/")
        return finalText
    }

    private func makeModelClient(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> any AgentModelClient {
        if let provider = context.missionClientProvider {
            return try await provider(node)
        }
        if let client = context.modelClient {
            return client
        }
        guard let profile = context.modelProfile else {
            throw WorkflowExecutionError.noModel
        }
        guard context.workspaceStore.settings.modelRoutingPolicy.allows(profile) else {
            throw AgentModelError.invalidConfiguration("当前隐私路由不允许该模型；已在发送上下文前阻止。")
        }
        let requestedID = node.parameters["model_profile_id"]?.stringValue ?? ""
        if !requestedID.isEmpty, requestedID != profile.id.uuidString {
            context.log(node.id, "节点指定的模型配置需由调度器解析；本次使用执行上下文提供的模型")
        }
        let apiKey: String
        if profile.provider == .aetherisCloud {
            // 普通画布节点同样优先账户令牌，未登录时使用匿名试用。
            apiKey = (try? await CloudSessionCoordinator.shared.validAccessToken()) ?? ""
        } else {
            apiKey = try KeychainStore.shared.read(for: profile.id) ?? ""
        }
        if apiKey.isEmpty && profile.provider == .anthropic {
            throw AgentModelError.missingAPIKey
        }
        return AgentClientFactory.make(profile: profile, apiKey: apiKey)
    }

    private func resolvedInstruction(node: WorkflowNode, context: WorkflowExecutionContext) -> String {
        let instructionEdges = context.workflow.edges.filter {
            $0.targetNodeID == node.id && $0.targetPortID == "instruction"
        }
        let resolved: String
        if !instructionEdges.isEmpty,
           let connected = ResearchNodeInputs.value(for: "instruction", node: node, context: context),
           let text = ResearchNodeEvidence.plainText(connected.payload),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolved = text
        } else {
            let parameter = node.parameters["instruction"]?.stringValue ?? ""
            resolved = parameter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "比较方法、数据与局限；保留真实页码引用。"
                : parameter
        }
        let constraints = context.executionConstraints
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !constraints.isEmpty else { return resolved }
        return resolved + "\n\n必须遵守以下画布执行约束：\n" + constraints.enumerated().map { index, text in
            "\(index + 1). \(text)"
        }.joined(separator: "\n")
    }

    // MARK: - Outputs and approval

    private func executeReportOutput(node: WorkflowNode, context: WorkflowExecutionContext) throws -> [String: WorkflowValue] {
        guard let reportValue = ResearchNodeInputs.value(for: "report", node: node, context: context) else {
            throw WorkflowExecutionError.missingInput("report")
        }
        guard let rawReport = ResearchNodeEvidence.plainText(reportValue.payload) else {
            throw WorkflowExecutionError.invalidParameter("report 需要文本或 Markdown")
        }
        let report = rawReport.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !report.isEmpty else {
            throw WorkflowExecutionError.invalidParameter("报告内容为空；未生成交付物或成功 manifest")
        }
        let title = node.parameters["title"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let deliveryTitle = title.isEmpty ? "研究报告" : title
        let type = WorkflowDeliveryType(rawValue: node.parameters["delivery_type"]?.stringValue ?? "") ?? .researchReport
        let requirements = WorkflowDeliveryBuilder.requirements(from: node)

        let citationInputs = context.workflow.edges
            .filter { $0.targetNodeID == node.id && $0.targetPortID == "citations" }
            .compactMap { context.inputs[$0.sourceNodeID]?[$0.sourcePortID] }
        let citations = ResearchNodeEvidence.allCitations(
            Dictionary(uniqueKeysWithValues: citationInputs.enumerated().map { ("citations.\($0.offset)", $0.element) })
        )

        var attachments: [WorkflowFileRef] = []
        var attachmentSources: [UUID: (nodeID: UUID, portID: String)] = [:]
        var tables: [WorkflowTable] = []
        var sourceRunIDs = Set<UUID>()
        for (sourceID, outputs) in context.inputs {
            for (portID, value) in outputs {
                sourceRunIDs.insert(value.source?.runID ?? context.runID)
                guard context.workflow.edges.contains(where: {
                    $0.targetNodeID == node.id
                        && $0.sourceNodeID == sourceID && $0.sourcePortID == portID
                }) else { continue }
                if case .fileRefs(let files) = value.payload,
                   context.workflow.edges.contains(where: {
                       $0.targetNodeID == node.id && $0.targetPortID == "attachments"
                           && $0.sourceNodeID == sourceID && $0.sourcePortID == portID
                   }) {
                    attachments.append(contentsOf: files)
                    for file in files {
                        attachmentSources[file.id] = (sourceID, portID)
                    }
                }
                if case .table(let table) = value.payload,
                   context.workflow.edges.contains(where: {
                       $0.targetNodeID == node.id && $0.targetPortID == "tables"
                           && $0.sourceNodeID == sourceID && $0.sourcePortID == portID
                   }) {
                    tables.append(table)
                }
            }
        }

        let markdown = WorkflowDeliveryBuilder.renderMarkdown(
            report: report,
            title: deliveryTitle,
            type: type,
            requirements: requirements,
            citations: citations,
            tables: tables,
            attachments: attachments
        )
        let main = try context.valueStore.saveText(markdown, title: deliveryTitle, ext: "md")
        var files = [main]

        if let pdf = try? MarkdownPDFRenderer.render(markdown: markdown, title: deliveryTitle) {
            files.append(try context.valueStore.saveData(pdf, title: deliveryTitle, ext: "pdf"))
        }
        let html = MarkdownHTMLRenderer.render(markdown: markdown, title: deliveryTitle)
        files.append(try context.valueStore.saveData(Data(html.utf8), title: deliveryTitle, ext: "html"))
        if let roadmap = RoadmapParser.parse(markdown: report),
           let roadmapPDF = try? RoadmapPDFRenderer.render(roadmap, title: deliveryTitle) {
            files.append(try context.valueStore.saveData(roadmapPDF, title: "\(deliveryTitle)-路线图", ext: "pdf"))
            context.log(node.id, "检测到逆合成路线，已生成路线图 PDF（\(roadmap.steps.count) 步）")
        }

        let deliveryID = UUID()
        let manifest = WorkflowDeliveryManifest(
            deliveryID: deliveryID,
            type: type,
            title: deliveryTitle,
            generatedAt: Date(),
            projectID: context.workflow.projectID,
            workflowID: context.workflow.id,
            workflowRunID: context.runID,
            nodeID: node.id,
            sourceRunIDs: sourceRunIDs.sorted(),
            mainFile: main.relativePath,
            attachments: attachments.map { file in
                WorkflowDeliveryAttachment(
                    fileName: file.fileName,
                    relativePath: file.relativePath,
                    byteCount: file.byteCount,
                    uniformTypeIdentifier: file.uniformTypeIdentifier,
                    sourceNodeID: attachmentSources[file.id]?.nodeID,
                    sourcePortID: attachmentSources[file.id]?.portID
                )
            },
            citationCount: citations.count,
            status: "succeeded",
            requirements: requirements.isEmpty ? nil : requirements
        )
        let manifestData = try WorkflowJSON.makeEncoder().encode(manifest)
        let manifestFile = try context.valueStore.saveData(manifestData, title: "manifest", ext: "json")
        files.append(manifestFile)
        let manifestJSON = String(decoding: manifestData, as: UTF8.self)
        context.log(node.id, "已生成\(type.displayName)：主文档、\(citations.count) 条引用、\(attachments.count) 个附件、manifest")
        return [
            "file": WorkflowValue(payload: .fileRefs(files)),
            "manifest": WorkflowValue(payload: .json(manifestJSON))
        ]
    }

    private func executeNoteApproval(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let noteValue = ResearchNodeInputs.value(for: "note", node: node, context: context) else {
            throw WorkflowExecutionError.missingInput("note")
        }
        guard let content = ResearchNodeEvidence.plainText(noteValue.payload) else {
            throw WorkflowExecutionError.invalidParameter("note 需要文本或 Markdown")
        }
        let rawTitle = node.parameters["title"]?.stringValue ?? "工作流研究笔记"
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw WorkflowExecutionError.invalidParameter("笔记标题不能为空")
        }

        let projectID = try resolveProject(context: context).id
        let proposed = ProposedNote(title: title, content: content, projectID: projectID)
        context.log(node.id, "等待用户批准笔记《\(title)》")
        let approved = await context.approval(node.id, proposed)
        guard approved else {
            context.log(node.id, "用户拒绝写入，未修改项目")
            throw WorkflowExecutionError.rejected
        }

        let artifact = ApprovedNote(approved: true, title: title, content: content, projectID: projectID)
        let json = try ResearchNodeJSON.string(from: artifact)
        context.log(node.id, "用户已批准；笔记正文交由调度器写入项目")
        return ["artifact": WorkflowValue(payload: .json(json))]
    }

    // MARK: - Approved research execution

    private func executeDatasetAnalysis(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let service = context.analysisService else {
            throw WorkflowExecutionError.unsupported("dataset_analysis")
        }
        let ids: [UUID]
        if ResearchNodeInputs.value(for: "dataset", node: node, context: context) != nil {
            ids = try uuidInputs(for: "dataset", node: node, context: context, expected: "数据集") { value in
                if case .datasetRefs(let ids) = value.payload { return ids }
                return nil
            }
        } else {
            ids = []
        }
        guard let datasetID = ids.first ?? UUID(uuidString: node.parameters["dataset_id"]?.stringValue ?? "") else {
            throw WorkflowExecutionError.missingInput("dataset")
        }
        let agentContext = AgentContext(projectID: context.project?.id ?? context.workflow.projectID)
        let prepared = try await service.prepareDatasetAnalysis(
            datasetID: datasetID,
            context: agentContext,
            workflowID: context.workflow.id,
            nodeID: node.id,
            attemptID: context.attemptID.uuidString
        )
        let action = ResearchApprovalAction(
            kind: .datasetAnalysis,
            executionID: prepared.record.id,
            inputSummary: prepared.record.inputSummary,
            destination: nil,
            scriptVersion: prepared.record.scriptVersion
        )
        let approved = await context.executionApproval(
            node.id,
            action: action,
            summary: "允许只读分析该数据集并保存统计 JSON、Markdown 和图表？本次节点仅批准一次。"
        )
        guard approved else {
            try? context.executionStore?.deny(id: prepared.record.id, reason: "工作流用户拒绝")
            throw WorkflowExecutionError.rejected
        }
        let process = try await service.run(prepared, timeout: min(max(nodeTimeout(node), 10), TimeInterval(WorkflowNodePolicy.maxTimeout)))
        guard process.status == .succeeded else {
            throw WorkflowExecutionError.invalidParameter(process.combinedLog.prefix(1_000).description)
        }
        let result = try service.datasetAnalysisResult(from: process, prepared: prepared)
        let files = executionFileRefs(paths: [result.jsonRelativePath, result.markdownRelativePath, result.chartRelativePath].compactMap { $0 }, context: context)
        var outputs: [String: WorkflowValue] = [
            "report": WorkflowValue(payload: .markdown(result.summary)),
            "json": WorkflowValue(payload: .json(result.json ?? "{}")),
            "files": WorkflowValue(payload: .fileRefs(files)),
        ]
        outputs["table"] = WorkflowValue(payload: .table(WorkflowTable(headers: ["指标"], rows: [["行数", "\(result.rowCount)"], ["列数", "\(result.columnCount)"]])))
        context.log(node.id, "数据集分析完成：\(result.rowCount) 行、\(result.columnCount) 列")
        return outputs
    }

    private func executeChemistryDescriptors(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        guard let service = context.analysisService else {
            throw WorkflowExecutionError.unsupported("chemistry_descriptors")
        }
        let input = ResearchNodeInputs.value(for: "smiles", node: node, context: context)
        let upstreamSMILES = input.flatMap { ResearchNodeEvidence.plainText($0.payload) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let smiles = upstreamSMILES ?? node.parameters["smiles"]?.stringValue ?? ""
        let prepared = try await service.prepareChemistry(
            smiles: smiles,
            workflowID: context.workflow.id,
            nodeID: node.id,
            attemptID: context.attemptID.uuidString
        )
        let action = ResearchApprovalAction(
            kind: .chemistry,
            executionID: prepared.record.id,
            inputSummary: prepared.record.inputSummary,
            destination: nil,
            scriptVersion: prepared.record.scriptVersion
        )
        let approved = await context.executionApproval(
            node.id,
            action: action,
            summary: "允许使用本机 RDKit 计算该 SMILES 的固定分子描述符？不会访问网络。"
        )
        guard approved else {
            try? context.executionStore?.deny(id: prepared.record.id, reason: "工作流用户拒绝")
            throw WorkflowExecutionError.rejected
        }
        let process = try await service.run(prepared, timeout: 30)
        guard process.status == .succeeded else {
            throw WorkflowExecutionError.invalidParameter(process.combinedLog.prefix(1_000).description)
        }
        let result = try service.molecularResult(from: process)
        let json = try ResearchNodeJSON.string(from: result)
        let relative = "Artifacts/Executions/\(prepared.record.id.uuidString)/molecular-descriptors.json"
        let files = executionFileRefs(paths: [relative], context: context)
        context.log(node.id, "RDKit 描述符完成：\(result.formula)")
        return [
            "json": WorkflowValue(payload: .json(json)),
            "report": WorkflowValue(payload: .markdown(result.markdownSummary)),
            "files": WorkflowValue(payload: .fileRefs(files)),
        ]
    }

    private func executeLiteratureSearch(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let input = ResearchNodeInputs.value(for: "query", node: node, context: context)
        let upstream = input.flatMap { ResearchNodeEvidence.plainText($0.payload) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let connectedDocuments = ResearchNodeInputs.value(for: "documents", node: node, context: context)
            .flatMap { ResearchNodeEvidence.plainText($0.payload) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawQuery = upstream ?? node.parameters["query"]?.stringValue
            ?? (connectedDocuments?.isEmpty == false ? connectedDocuments : nil) ?? ""
        guard !rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkflowExecutionError.missingInput("query")
        }
        guard let executionStore = context.executionStore else {
            throw WorkflowExecutionError.unsupported("literature_search")
        }
        var queries = [rawQuery]
        if let provider = context.missionClientProvider {
            let planningNode = node
            if let client = try? await provider(planningNode) {
                let system = """
                你是文献检索式规划器。把研究任务拆成 2–4 条适合 Crossref 的精准检索式。
                只输出 JSON：{"queries":["..."]}。每条 2–8 个关键词，可使用英文同义词、化合物名、方法名；
                不要把整段研究说明当作检索式，不要编造 DOI 或文献。
                """
                let turn = try? await client.streamTurn(
                    systemPrompt: system,
                    messages: [ModelWireMessage(role: "user", content: String(rawQuery.prefix(10_000)))],
                    tools: [], onText: { _ in }
                )
                if let text = turn?.text, let planned = ResearchNodeExecutor.parseSearchQueries(text), !planned.isEmpty {
                    queries = Array(planned.prefix(4))
                }
            }
        }
        let query = queries.joined(separator: "\n")
        let client = context.literatureClient ?? LiteratureSearchClient()
        let record = try executionStore.createLiterature(
            query: query,
            workflowID: context.workflow.id,
            nodeID: node.id,
            attemptID: context.attemptID.uuidString
        )
        let action = ResearchApprovalAction(
            kind: .literatureSearch, executionID: record.id, inputSummary: query,
            destination: "api.crossref.org", scriptVersion: "crossref-v1"
        )
        let approved = await context.executionApproval(
            node.id,
            action: action,
            summary: "允许向 api.crossref.org 发送“\(query)”并保存公开题录？不会上传工作区资料或下载 PDF。"
        )
        guard approved else {
            try? executionStore.deny(id: record.id, reason: "工作流用户拒绝，未发送请求")
            throw WorkflowExecutionError.rejected
        }
        guard try executionStore.markRunning(id: record.id) else {
            throw WorkflowExecutionError.cancelled
        }
        let started = Date()
        do {
            let maxResults = min(max(node.parameters["max_results"]?.intValue ?? 8, 1), 20)
            var references: [LiteratureReference] = []
            var seen = Set<String>()
            for search in queries {
                let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                var hits: [LiteratureReference] = []
                for attempt in 0..<3 {
                    do {
                        hits = try await client.search(query: trimmed, maxResults: maxResults)
                        break
                    } catch LiteratureSearchError.rateLimited(let seconds) where attempt < 2 {
                        try await Task.sleep(nanoseconds: UInt64(min(max(seconds, 2), 20) * 1_000_000_000))
                    }
                }
                for reference in hits {
                    let doi = reference.doi.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let key = doi.isEmpty ? reference.title.lowercased() : doi
                    if seen.insert(key).inserted { references.append(reference) }
                }
            }
            try Task.checkCancellation()
            guard executionStore.record(id: record.id)?.status == .running else {
                throw WorkflowExecutionError.cancelled
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonData = try encoder.encode(references)
            let markdown = references.map { "- \($0.citationLine)" }.joined(separator: "\n")
            let directoryFD = try executionStore.openDirectory(for: record.id)
            defer { close(directoryFD) }
            let relativeJSON = try executionStore.writeArtifact(
                named: "literature-search.json", data: jsonData,
                directoryFD: directoryFD, executionID: record.id
            )
            let relativeMarkdown = try executionStore.writeArtifact(
                named: "literature-search.md", data: Data(markdown.utf8),
                directoryFD: directoryFD, executionID: record.id
            )
            try executionStore.finishLiterature(
                id: record.id, status: .succeeded, duration: Date().timeIntervalSince(started),
                resultSummary: "\(references.count) 条题录", log: nil,
                artifacts: [relativeJSON, relativeMarkdown]
            )
            let json = String(decoding: jsonData, as: UTF8.self)
            let files = executionFileRefs(paths: [relativeJSON, relativeMarkdown], context: context)
            context.log(node.id, "Crossref 返回 \(references.count) 条题录")
            return [
                "papers": WorkflowValue(payload: .json(json)),
                "report": WorkflowValue(payload: .markdown(markdown)),
                "files": WorkflowValue(payload: .fileRefs(files)),
            ]
        } catch is CancellationError {
            try? executionStore.cancel(id: record.id, reason: "节点取消，未保存检索结果")
            throw CancellationError()
        } catch WorkflowExecutionError.cancelled {
            throw WorkflowExecutionError.cancelled
        } catch {
            if executionStore.record(id: record.id)?.status.isTerminal == true {
                throw WorkflowExecutionError.cancelled
            }
            let message = ModelErrorSanitizer.displayMessage(for: error)
            try? executionStore.finishLiterature(
                id: record.id, status: .failed, duration: Date().timeIntervalSince(started),
                resultSummary: nil, log: message, errorMessage: message
            )
            throw error
        }
    }

    private static func parseSearchQueries(_ text: String) -> [String]? {
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}") else { return nil }
        let data = Data(text[first...last].utf8)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = object["queries"] as? [Any] else { return nil }
        let queries = raw.compactMap { value -> String? in
            guard let query = value as? String else { return nil }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return (2...300).contains(trimmed.count) ? trimmed : nil
        }
        return Array(Set(queries)).sorted()
    }

    private func nodeTimeout(_ node: WorkflowNode) -> TimeInterval {
        TimeInterval(node.parameters[WorkflowNodePolicy.timeoutSeconds]?.intValue ?? WorkflowNodePolicy.defaultTimeout)
    }

    private func executionFileRefs(paths: [String], context: WorkflowExecutionContext) -> [WorkflowFileRef] {
        paths.compactMap { relative in
            let url = context.workspaceStore.supportDirectory.appendingPathComponent(relative)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return WorkflowFileRef(relativePath: relative, fileName: url.lastPathComponent, byteCount: size)
        }
    }

    // MARK: - Human checkpoint

    private func executeCheckpoint(node: WorkflowNode, context: WorkflowExecutionContext) async throws -> [String: WorkflowValue] {
        let prompt = node.parameters["prompt"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let allowed = Set(node.parameters["allowed_materials"]?.stringArrayValue?.compactMap {
            WorkflowCheckpointMaterialKind(rawValue: $0)
        } ?? WorkflowCheckpointMaterialKind.allCases)
        let upstream = ResearchNodeInputs.all(context.inputs)
        let upstreamSummary = ResearchNodeEvidence.render(upstream)
        context.log(node.id, "检查点等待人工决定；上游 \(context.inputs.values.reduce(0) { $0 + $1.count }) 个端口值已保留")

        guard let decision = await context.checkpointDecision(
            WorkflowCheckpointRequest(
                runID: context.runID,
                nodeID: node.id,
                attemptID: context.attemptID,
                title: node.title,
                prompt: prompt.isEmpty ? "请核对上游结果，补充必要资料或填写下一步指导。" : prompt,
                upstreamSummary: String(upstreamSummary.prefix(16_000)),
                allowedMaterialKinds: WorkflowCheckpointMaterialKind.allCases.filter { allowed.contains($0) },
                projectID: context.workflow.projectID
            )
        ) else {
            throw WorkflowExecutionError.checkpointUnavailable
        }
        guard decision.runID == context.runID,
              decision.nodeID == node.id,
              decision.attemptID == context.attemptID else {
            throw WorkflowExecutionError.checkpointUnavailable
        }
        if decision.stopped {
            context.log(node.id, "用户停止检查点；下游不再调度，已完成上游产物保留")
            throw WorkflowExecutionError.checkpointStopped
        }

        let projectID = try requireProjectID(context: context)
        let validated = try decision.materials.map { material -> WorkflowCheckpointMaterial in
            guard allowed.contains(material.kind) else {
                throw WorkflowExecutionError.invalidCheckpointMaterial("不允许的资料类型：\(material.kind.displayName)")
            }
            return try validate(material: material, projectID: projectID, store: context.workspaceStore)
        }
        var storedDecision = decision
        storedDecision.materials = validated
        context.recordCheckpointDecision(node.id, storedDecision)
        let data = try JSONEncoder().encode(storedDecision)
        let json = String(decoding: data, as: UTF8.self)
        let guidance = decision.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        context.log(node.id, "检查点已继续：指导 \(guidance.count) 字，资料 \(validated.count) 项")
        return [
            "guidance": WorkflowValue(payload: .markdown(guidance)),
            "materials": WorkflowValue(payload: .json(json)),
            "continue": WorkflowValue(payload: .boolean(true))
        ]
    }

    private func validate(
        material: WorkflowCheckpointMaterial,
        projectID: UUID,
        store: WorkspaceStore
    ) throws -> WorkflowCheckpointMaterial {
        var resolved = material
        if let paperID = material.paperID {
            guard let paper = store.papers.first(where: { $0.id == paperID }),
                  paper.projectID == projectID else {
                throw WorkflowExecutionError.invalidCheckpointMaterial("论文不属于当前项目")
            }
            resolved.title = paper.title
            resolved.relativePath = paper.fileName
            resolved.locator = "paper:\(paperID.uuidString)"
        }
        if let datasetID = material.datasetID {
            guard let dataset = store.datasets.first(where: { $0.id == datasetID }),
                  dataset.projectID == projectID else {
                throw WorkflowExecutionError.invalidCheckpointMaterial("数据集不属于当前项目")
            }
            resolved.title = dataset.name
            resolved.relativePath = dataset.fileName
            resolved.locator = "dataset:\(datasetID.uuidString)"
        }
        if let path = material.relativePath, !path.isEmpty {
            let directory = path.hasPrefix("Datasets/") ? store.paths.datasets : store.paths.papers
            let url = try store.paths.resolveResource(path, in: directory)
            resolved.relativePath = path.contains("/") ? path : "\(directory.lastPathComponent)/\(path)"
            resolved.locator = resolved.locator ?? url.lastPathComponent
        }
        return resolved
    }

    // MARK: - Condition

    private func executeCondition(node: WorkflowNode, context: WorkflowExecutionContext) throws -> [String: WorkflowValue] {
        let input = ResearchNodeInputs.value(for: "value", node: node, context: context)
        let operation = node.parameters["operator"]?.stringValue ?? "notEmpty"
        let expected = node.parameters["expected"]?.stringValue ?? ""
        let result = try evaluateCondition(input: input, operation: operation, expected: expected)
        context.log(node.id, "条件 \(operation) 结果为 \(result ? "true" : "false")")

        var outputs: [String: WorkflowValue] = [
            "branch": WorkflowValue(payload: .text(result ? "true" : "false"))
        ]
        if result {
            outputs["true"] = WorkflowValue(payload: .boolean(true))
        } else {
            outputs["false"] = WorkflowValue(payload: .boolean(true))
        }
        return outputs
    }

    private func evaluateCondition(input: WorkflowValue?, operation: String, expected: String) throws -> Bool {
        switch operation {
        case "notEmpty":
            return !ResearchNodeEvidence.isEmpty(input)
        case "missing":
            return ResearchNodeEvidence.isEmpty(input)
        case "equals":
            guard let input else { return false }
            let actual = ResearchNodeEvidence.comparableText(input.payload)
            if let actualNumber = Double(actual), let expectedNumber = Double(expected),
               actualNumber.isFinite, expectedNumber.isFinite {
                return actualNumber == expectedNumber
            }
            return actual == expected
        case "greaterThan":
            guard let input else {
                throw WorkflowExecutionError.invalidParameter("greaterThan 缺少数值输入")
            }
            let actualText = ResearchNodeEvidence.comparableText(input.payload)
            guard let actual = Double(actualText), actual.isFinite,
                  let threshold = Double(expected), threshold.isFinite else {
                throw WorkflowExecutionError.invalidParameter("greaterThan 需要可解析的数值输入和 expected")
            }
            return actual > threshold
        default:
            throw WorkflowExecutionError.invalidParameter("不支持的条件操作符：\(operation)")
        }
    }

    // MARK: - Helpers

    private func resolveProject(context: WorkflowExecutionContext) throws -> ResearchProject {
        let projectID = try requireProjectID(context: context)
        if let project = context.workspaceStore.projects.first(where: { $0.id == projectID }) {
            return project
        }
        if let project = context.project, project.id == projectID {
            return project
        }
        throw WorkflowExecutionError.noProject
    }

    private func requireProjectID(context: WorkflowExecutionContext) throws -> UUID {
        if let id = context.workflow.projectID ?? context.project?.id {
            return id
        }
        throw WorkflowExecutionError.noProject
    }

    private func uuidInputs(
        for port: String,
        node: WorkflowNode,
        context: WorkflowExecutionContext,
        expected: String,
        extract: (WorkflowValue) -> [UUID]?
    ) throws -> [UUID] {
        guard let input = ResearchNodeInputs.value(for: port, node: node, context: context) else {
            throw WorkflowExecutionError.missingInput(port)
        }
        guard let ids = extract(input) else {
            throw WorkflowExecutionError.invalidParameter("\(port) 需要\(expected)")
        }
        return ids
    }

}

private struct ProjectInfo: Encodable {
    let id: UUID
    let name: String
    let summary: String
}

private struct ApprovedNote: Encodable {
    let approved: Bool
    let title: String
    let content: String
    let projectID: UUID
}

enum ResearchNodeInputs {
    static func value(for port: String, node: WorkflowNode, context: WorkflowExecutionContext) -> WorkflowValue? {
        lookup(context.inputs, port: port, node: node, workflow: context.workflow)
    }

    static func all(_ inputs: [String: WorkflowValue]) -> [String: WorkflowValue] {
        inputs
    }

    static func all(_ inputs: [UUID: [String: WorkflowValue]]) -> [String: WorkflowValue] {
        var flattened: [String: WorkflowValue] = [:]
        for nodeID in inputs.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let values = inputs[nodeID] else { continue }
            for (port, value) in values {
                flattened["\(nodeID.uuidString.prefix(8)).\(port)"] = value
            }
        }
        return flattened
    }

    private static func lookup(
        _ inputs: [String: WorkflowValue],
        port: String,
        node: WorkflowNode,
        workflow: ResearchWorkflow
    ) -> WorkflowValue? {
        inputs[port]
    }

    private static func lookup(
        _ inputs: [UUID: [String: WorkflowValue]],
        port: String,
        node: WorkflowNode,
        workflow: ResearchWorkflow
    ) -> WorkflowValue? {
        for edge in workflow.edges where edge.targetNodeID == node.id && edge.targetPortID == port {
            if let value = inputs[edge.sourceNodeID]?[edge.sourcePortID] {
                return value
            }
        }
        if let value = inputs[node.id]?[port] {
            return value
        }
        // Also support schedulers keyed by source node when edge metadata is unavailable.
        let candidates = inputs.values.compactMap { $0[port] }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

private enum ResearchNodeJSON {
    static func string<T: Encodable>(from value: T) throws -> String {
        let data = try WorkflowJSON.makeEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw WorkflowExecutionError.invalidParameter("无法生成 JSON")
        }
        return text
    }

    static func string(from object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let text = String(data: data, encoding: .utf8) else {
            throw WorkflowExecutionError.invalidParameter("无法生成工具参数 JSON")
        }
        return text
    }
}

private enum ResearchNodeEvidence {
    static func merge(_ first: [Citation], _ second: [Citation]) -> [Citation] {
        var result = first
        var seen = Set(result.map(dedupeKey))
        for citation in second {
            let key = dedupeKey(citation)
            if seen.insert(key).inserted {
                result.append(citation)
            }
        }
        return result
    }

    static func allCitations(_ inputs: [String: WorkflowValue]) -> [Citation] {
        var result: [Citation] = []
        for key in inputs.keys.sorted() {
            if case .citations(let citations) = inputs[key]?.payload {
                result = merge(result, citations)
            }
        }
        return result
    }

    static func render(_ inputs: [String: WorkflowValue]) -> String {
        guard !inputs.isEmpty else { return "（没有上游资料）" }
        return inputs.keys.sorted().map { port in
            let value = inputs[port]!
            return "### 输入端口：\(port)（\(value.kind.displayName)）\n摘要：\(value.summary)\n\(render(payload: value.payload))"
        }.joined(separator: "\n\n")
    }

    static func plainText(_ payload: WorkflowPayload) -> String? {
        switch payload {
        case .text(let text), .markdown(let text), .json(let text):
            return text
        case .boolean(let value):
            return value ? "true" : "false"
        case .number(let value):
            return String(value)
        case .none, .table, .citations, .paperRefs, .datasetRefs, .fileRefs:
            return nil
        }
    }

    static func comparableText(_ payload: WorkflowPayload) -> String {
        if let text = plainText(payload) { return text }
        switch payload {
        case .table(let table): return String(table.totalRowCount)
        case .citations(let items): return String(items.count)
        case .paperRefs(let ids): return String(ids.count)
        case .datasetRefs(let ids): return String(ids.count)
        case .fileRefs(let files): return String(files.count)
        case .none: return ""
        case .text, .markdown, .json, .boolean, .number: return ""
        }
    }

    static func isEmpty(_ value: WorkflowValue?) -> Bool {
        guard let value else { return true }
        switch value.payload {
        case .none:
            return true
        case .text(let text), .markdown(let text), .json(let text):
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .citations(let items):
            return items.isEmpty
        case .paperRefs(let ids), .datasetRefs(let ids):
            return ids.isEmpty
        case .fileRefs(let files):
            return files.isEmpty
        case .table(let table):
            return table.totalRowCount == 0 && table.rows.isEmpty
        case .boolean, .number:
            return false
        }
    }

    private static func render(payload: WorkflowPayload) -> String {
        switch payload {
        case .text(let text), .markdown(let text), .json(let text):
            return clip(text, limit: 20_000)
        case .table(let table):
            var lines = ["表格共 \(table.totalRowCount) 行、\(table.headers.count) 列；以下提供 \(table.rows.count) 行。"]
            lines.append(table.headers.joined(separator: "\t"))
            lines += table.rows.prefix(100).map { $0.joined(separator: "\t") }
            if table.truncated {
                lines.append("[表格已截断，未提供完整数据。]")
            }
            return clip(lines.joined(separator: "\n"), limit: 20_000)
        case .citations(let citations):
            guard !citations.isEmpty else { return "（无引用）" }
            return citations.map { citation in
                let paper = citation.paperID?.uuidString ?? "无论文 UUID"
                return "[citation:\(paper):\(citation.locator)] \(citation.title)：\(citation.excerpt)"
            }.joined(separator: "\n")
        case .paperRefs(let ids):
            return "论文 ID：\(ids.map(\.uuidString).joined(separator: ", "))"
        case .datasetRefs(let ids):
            return "数据集 ID：\(ids.map(\.uuidString).joined(separator: ", "))"
        case .fileRefs(let files):
            return files.map { "\($0.fileName)（\($0.byteCount) 字节，\($0.relativePath)）" }.joined(separator: "\n")
        case .boolean(let value):
            return value ? "true" : "false"
        case .number(let value):
            return String(value)
        case .none:
            return "无输出"
        }
    }

    private static func dedupeKey(_ citation: Citation) -> String {
        [
            citation.paperID?.uuidString ?? "",
            citation.title,
            citation.locator,
            citation.excerpt
        ].joined(separator: "\u{1F}")
    }

    private static func clip(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[内容过长，已截断；不得声称看到了被省略的部分。]"
    }
}
