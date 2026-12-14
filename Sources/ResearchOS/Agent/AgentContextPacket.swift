import Foundation

enum AgentContextAccessState: String, Codable, Equatable {
    case accessible
    case selected
    case injected
    case read
    case omitted

    var displayName: String {
        switch self {
        case .accessible: "可访问"
        case .selected: "已选入"
        case .injected: "已注入"
        case .read: "工具已读取"
        case .omitted: "未注入"
        }
    }
}

struct AgentContextSource: Codable, Equatable {
    var projectID: UUID?
    var paperID: UUID?
    var datasetID: UUID?
    var workflowID: UUID?
    var nodeID: UUID?
    var runID: UUID?
    var portID: String?
    var locator: String?
}

struct AgentContextBlock: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var kind: String
    var content: String
    var access: AgentContextAccessState
    var source: AgentContextSource?
    var truncated: Bool = false
    var characterCount: Int { content.count }
    var estimatedTokens: Int { max(1, Int(ceil(Double(content.count) / 3.0))) }
}

struct AgentContextRead: Identifiable, Codable, Equatable {
    var id = UUID()
    var date = Date()
    var toolCallID: String?
    var title: String
    var detail: String
    var source: AgentContextSource?

    func redactingSecrets(_ secrets: [String] = []) -> AgentContextRead {
        var copy = self
        copy.title = AgentEventSanitizer.sanitize(title, secrets: secrets, limit: .max).text
        copy.detail = AgentEventSanitizer.sanitize(detail, secrets: secrets, limit: .max).text
        if var source = copy.source, let locator = source.locator {
            source.locator = AgentEventSanitizer.sanitize(locator, secrets: secrets, limit: .max).text
            copy.source = source
        }
        return copy
    }
}

struct AgentContextPacket: Identifiable, Codable, Equatable {
    var id = UUID()
    var conversationID: UUID?
    var projectID: UUID?
    var runID: UUID?
    var createdAt = Date()
    var blocks: [AgentContextBlock]
    var reads: [AgentContextRead] = []
    var characterBudget: Int
    var truncated: Bool
    var systemPrompt: String
    var userMessage: String

    var characterCount: Int { blocks.reduce(0) { $0 + $1.characterCount } }
    var estimatedTokens: Int { blocks.reduce(0) { $0 + $1.estimatedTokens } }

    func block(_ id: String) -> AgentContextBlock? {
        blocks.first { $0.id == id }
    }

    /// Privacy boundary for both persisted packets and specialized callers.
    /// No length limit is applied here; budgeting/truncation happens earlier.
    func redactingSecrets(_ secrets: [String] = []) -> AgentContextPacket {
        var copy = self
        copy.blocks = blocks.map { block in
            var block = block
            block.title = AgentEventSanitizer.sanitize(block.title, secrets: secrets, limit: .max).text
            block.content = AgentEventSanitizer.sanitize(block.content, secrets: secrets, limit: .max).text
            if var source = block.source, let locator = source.locator {
                source.locator = AgentEventSanitizer.sanitize(locator, secrets: secrets, limit: .max).text
                block.source = source
            }
            return block
        }
        copy.reads = reads.map { read in
            var read = read
            read.title = AgentEventSanitizer.sanitize(read.title, secrets: secrets, limit: .max).text
            read.detail = AgentEventSanitizer.sanitize(read.detail, secrets: secrets, limit: .max).text
            if var source = read.source, let locator = source.locator {
                source.locator = AgentEventSanitizer.sanitize(locator, secrets: secrets, limit: .max).text
                read.source = source
            }
            return read
        }
        copy.systemPrompt = AgentEventSanitizer.sanitize(systemPrompt, secrets: secrets, limit: .max).text
        copy.userMessage = AgentEventSanitizer.sanitize(userMessage, secrets: secrets, limit: .max).text
        return copy
    }
}

enum AgentContextBuilder {
    static let defaultBudget = 24_000

    @MainActor
    static func make(
        context: AgentContext,
        prompt: String,
        store: WorkspaceStore,
        conversationID: UUID? = nil,
        runID: UUID? = nil,
        budget: Int? = nil,
        canvasReferences: [CanvasContextReference]? = nil
    ) -> AgentContextPacket {
        let resolvedBudget = budget ?? context.reasoningEffort?.contextCharacterBudget ?? defaultBudget
        let project = store.projects.first { $0.id == context.projectID } ?? store.projects.first
        var blocks: [AgentContextBlock] = []
        let rules = systemRules(project: project, context: context, paperCount: store.papers.count, datasetCount: store.datasets.count)
        blocks.append(AgentContextBlock(
            id: "system.rules", title: "科研助手规则", kind: "system",
            content: rules, access: .injected
        ))

        let selectedPapers = store.papers.filter { context.paperIDs.contains($0.id) }
        let selectedDatasets = store.datasets.filter { context.datasetIDs.contains($0.id) }
        if !selectedPapers.isEmpty {
            let text = selectedPapers.map { "- \($0.title)（ID：\($0.id.uuidString)；题录可访问，全文需调用阅读工具）" }.joined(separator: "\n")
            blocks.append(AgentContextBlock(
                id: "resources.papers", title: "已选论文 · \(selectedPapers.count)", kind: "resource-list",
                content: text, access: .selected,
                source: AgentContextSource(projectID: project?.id)
            ))
        }
        if !selectedDatasets.isEmpty {
            let text = selectedDatasets.map { "- \($0.name)（ID：\($0.id.uuidString)；需调用数据摘要工具读取）" }.joined(separator: "\n")
            blocks.append(AgentContextBlock(
                id: "resources.datasets", title: "已选数据集 · \(selectedDatasets.count)", kind: "resource-list",
                content: text, access: .selected,
                source: AgentContextSource(projectID: project?.id)
            ))
        }
        if let missionContext = context.missionContext?
            .trimmingCharacters(in: .whitespacesAndNewlines), !missionContext.isEmpty {
            blocks.append(AgentContextBlock(
                id: "mission.current", title: "当前研究任务与证据状态", kind: "mission",
                content: String(missionContext.prefix(10_000)), access: .injected,
                source: AgentContextSource(projectID: project?.id)
            ))
        }
        if let memory = context.projectMemoryContext?
            .trimmingCharacters(in: .whitespacesAndNewlines), !memory.isEmpty {
            blocks.append(AgentContextBlock(
                id: "mission.project-memory", title: "项目接力记忆 PROJECT_MEMORY.md", kind: "mission",
                content: String(memory.prefix(8_000)), access: .injected,
                source: AgentContextSource(projectID: project?.id, locator: MissionMemory.fileName)
            ))
        }

        if let canvas = context.canvasSnapshot ?? context.canvasBridge?.snapshot() {
            blocks.append(AgentContextBlock(
                id: "canvas.state",
                title: "当前画布",
                kind: "canvas-state",
                content: canvas.digest(),
                access: .injected,
                source: AgentContextSource(projectID: canvas.projectID, workflowID: canvas.workflowID)
            ))
            for (index, annotation) in canvas.annotations.enumerated() {
                let text = annotation.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                blocks.append(AgentContextBlock(
                    id: "canvas.annotation.\(annotation.id.uuidString)",
                    title: "画布注释 \(index + 1) · 人类注入的思路",
                    kind: "canvas-annotation",
                    content: text,
                    access: .injected,
                    source: AgentContextSource(workflowID: canvas.workflowID, locator: "annotation:\(annotation.id.uuidString)")
                ))
            }
        }

        let user = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let fixedCharacters = blocks.reduce(0) { $0 + $1.content.count } + user.count
        let wrappingReserve = 1_200
        let referenceBudget = max(0, resolvedBudget - fixedCharacters - wrappingReserve)
        var used = 0
        var anyTruncated = false
        var omittedReferences: [CanvasContextReference] = []
        for (index, reference) in (canvasReferences ?? context.canvasReferences).enumerated() {
            // Once the shared budget is exhausted, aggregate omissions rather
            // than appending unlimited per-reference marker text.
            let remaining = max(0, referenceBudget - used)
            let limit = min(reference.characterLimit, remaining)
            if limit == 0 && !reference.content.isEmpty {
                omittedReferences.append(reference)
                anyTruncated = true
                continue
            }
            let clipped = clip(reference.content, limit: limit)
            anyTruncated = anyTruncated || clipped.truncated
            used += clipped.text.count
            blocks.append(AgentContextBlock(
                id: "canvas.reference.\(index + 1)",
                title: reference.title,
                kind: "canvas-reference",
                content: clipped.text,
                access: .injected,
                source: reference.source,
                truncated: clipped.truncated
            ))
        }
        if !omittedReferences.isEmpty {
            let list = omittedReferences.prefix(20).map { reference in
                "- \(reference.title) · 节点 \(reference.source.nodeID?.uuidString ?? "未知")"
            }.joined(separator: "\n")
            blocks.append(AgentContextBlock(
                id: "canvas.references.omitted",
                title: "未注入的画布引用 · \(omittedReferences.count)",
                kind: "canvas-reference",
                content: "\(list)\n这些引用因共享字符预算耗尽未注入；请在节点产物中单独查看。",
                access: .omitted,
                truncated: true
            ))
        }

        blocks.append(AgentContextBlock(
            id: "user.request", title: "本轮用户请求", kind: "user",
            content: user, access: .injected
        ))

        let systemBlocks = blocks.filter { $0.kind != "user" }
        let systemPrompt = render(systemBlocks, includeUser: false)
        let userMessage = render(blocks.filter { $0.kind == "user" }, includeUser: true)
        let packet = AgentContextPacket(
            conversationID: conversationID,
            projectID: project?.id,
            runID: runID,
            blocks: blocks,
            characterBudget: max(4_000, resolvedBudget),
            truncated: anyTruncated,
            systemPrompt: systemPrompt,
            userMessage: userMessage
        )
        // Redact once, before either model transport or persistence. The
        // stored packet therefore exactly matches what the model receives.
        return packet.redactingSecrets()
    }

    static func render(_ blocks: [AgentContextBlock], includeUser: Bool) -> String {
        blocks.map { block in
            """
            <context-block id="\(block.id)" kind="\(block.kind)" access="\(block.access.rawValue)">
            \(block.content)
            </context-block>
            """
        }.joined(separator: "\n\n")
    }

    static func userWireContent(for packet: AgentContextPacket, original: String) -> String {
        packet.userMessage.isEmpty ? original : packet.userMessage
    }

    private static func clip(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        let marker = "\n…[画布内容已截断；完整内容请在节点产物中查看]"
        guard limit > marker.count else {
            return (String(text.prefix(max(0, limit))), true)
        }
        return (String(text.prefix(limit - marker.count)) + marker, true)
    }

    private static func systemRules(project: ResearchProject?, context: AgentContext, paperCount: Int, datasetCount: Int) -> String {
        """
        你是 Aetheris 的科研助理，帮助用户完成文献研读、证据比较、数据检查和研究记录。
        今天是 \(Date.now.formatted(date: .long, time: .omitted))。

        工作规则：
        1. 回答使用简体中文，区分事实、推断和不确定之处。不要编造论文、作者、DOI、页码、数据或引用。
        2. 需要资料时调用工具；优先盘点资源，再读取相关论文或数据。没有 PDF 全文时，只能依据题录并明确说明。
        3. 引用必须来自工具返回的真实内容。使用 [citation:论文UUID:页码] 格式；无法定位页码时使用工具提供的位置。
        4. 不读取未授权的文件，不声称执行了未执行的操作。工具结果被截断时要说明。
        5. 需要保存报告或笔记时，调用 propose_research_note 生成草稿。该工具不会写入；必须等用户批准。
        6. 单次任务最多 8 个工具步骤。不要重复读取相同内容；先制定简短计划，再执行。
        7. analyze_dataset、chemistry_descriptors 和 search_literature 都必须先获得用户一次性批准；被拒绝或取消后不要声称已经执行。不要传入文件路径、脚本、命令或环境变量。
        8. 不执行任意 Shell/Python 代码、不安装依赖，也不修改项目原始资料；文献检索只返回题录，不会自动下载 PDF。
        9. 可使用 browser_navigate / browser_snapshot / browser_click / browser_type / browser_scroll / browser_extract_references 操作当前研究任务浏览器。元素编号只来自最新快照；导航或提交后必须重新快照，不得凭旧编号操作。
        10. 知网等网站的登录、验证码、人机验证和付费墙必须交给用户手动完成；不得向密码框输入、不得绕过限制，不得声称已下载无权访问的全文。浏览器检索到的题录与结论同样需要真实来源和核验状态。
        11. 画布可用 read_canvas 读取节点、连线、annotation、选中节点与运行状态；用户写在画布上的 annotation 是人工注入的思路，优先级高于模型自行假设。需要把计划交给用户查看时，用 write_canvas_plan 写成节点与边；推进步骤时用 update_canvas_node_status 标注状态。画布工具只修改协作标注，不替代危险操作审批。

        当前项目：\(project?.name ?? "未选择")（ID：\(project?.id.uuidString ?? "无")）
        工作区共有 \(paperCount) 篇论文、\(datasetCount) 个数据集；“可访问”不等于已注入或已阅读。
        指定论文 ID：\(context.paperIDs.isEmpty ? "无显式选择；可先盘点项目资源" : context.paperIDs.map(\.uuidString).joined(separator: ", "))
        指定数据集 ID：\(context.datasetIDs.isEmpty ? "无显式选择；可先盘点项目资源" : context.datasetIDs.map(\.uuidString).joined(separator: ", "))
        """
    }
}

struct CanvasContextReference: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var content: String
    var source: AgentContextSource
    var characterLimit: Int = 12_000
}

enum CanvasReferenceBuilder {
    /// Builds a bounded reference for exactly one output port. Binary files
    /// are represented by metadata and a locator, never by reading arbitrary
    /// paths outside the workspace.
    static func make(
        title: String,
        value: WorkflowValue,
        source: AgentContextSource,
        readableText: String? = nil
    ) -> CanvasContextReference {
        let content: String
        switch value.payload {
        case .fileRefs(let files):
            var sections: [String] = []
            if let readableText, !readableText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sections.append(readableText)
            }
            let manifest = files.map { file in
                "- \(file.fileName) · \(file.byteCount) bytes · \(file.relativePath)"
            }.joined(separator: "\n")
            sections.append("附件清单（仅注入定位信息）：\n\(manifest)")
            if readableText == nil {
                sections.append("未注入二进制或未读取文件的完整内容；如需正文，请让 Agent 使用项目资料读取工具，或在节点中读取该文件。")
            }
            content = sections.joined(separator: "\n\n")
        case .table(let table):
            var text = WorkflowValueText.render(value)
            if table.truncated || table.totalRowCount > table.rows.count {
                text += "\n[仅注入预览行；完整表格共 \(table.totalRowCount) 行，未注入全部数据。]"
            }
            content = text
        default:
            content = WorkflowValueText.render(value)
        }
        return CanvasContextReference(title: title, content: content, source: source)
    }
}
