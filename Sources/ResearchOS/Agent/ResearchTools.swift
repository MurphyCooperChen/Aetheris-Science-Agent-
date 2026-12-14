import Foundation
import PDFKit

struct ResearchToolResult {
    var content: String
    var citations: [Citation] = []
    var proposedNote: ProposedNote?
    /// Present for write/exec tools. Nothing has been committed until the
    /// Runtime obtains an approval matching this proposal's tool call.
    var workspaceProposal: AgentWorkspaceToolProposal?
    var updatedPlan: AgentPlan?
    var artifactPaths: [String] = []
}

@MainActor
final class ResearchToolRegistry {
    private let store: WorkspaceStore
    private let maxCharacters = 24_000
    private var workspace: AgentWorkspaceTools {
        AgentWorkspaceTools(rootURL: store.supportDirectory, writeGate: store.writeGate)
    }

    init(store: WorkspaceStore) {
        self.store = store
    }

    var definitions: [ModelToolDefinition] {
        [
            ModelToolDefinition(
                name: "list_project_resources",
                description: "列出当前研究项目的概况、任务、关联文献和数据集。只读取本地数据。",
                parametersJSON: #"{"type":"object","properties":{"project_id":{"type":"string","description":"可选，项目 UUID；省略时使用当前项目"}},"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "read_project_notes",
                description: "读取研究项目的概述与实验笔记。",
                parametersJSON: #"{"type":"object","properties":{"project_id":{"type":"string"}},"required":[],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "read_paper",
                description: "读取已导入 PDF 的题录与可提取文本，按页返回部分内容；扫描版 PDF 可能没有文本。可用 start_page 继续读取后续页。",
                parametersJSON: #"{"type":"object","properties":{"paper_id":{"type":"string"},"start_page":{"type":"integer","minimum":1,"description":"起始页码，从 1 开始；默认 1"},"max_pages":{"type":"integer","minimum":1,"maximum":20}},"required":["paper_id"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "read_dataset_summary",
                description: "读取 CSV/TSV 的字段、行数、前若干行和数值列描述统计，不返回完整大文件。",
                parametersJSON: #"{"type":"object","properties":{"dataset_id":{"type":"string"}},"required":["dataset_id"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "analyze_dataset",
                description: "对已授权数据集运行内置、只读的统计分析，输出缺失值、数值统计和图表。执行前必须由用户批准；不能传入文件路径或代码。",
                parametersJSON: #"{"type":"object","properties":{"dataset_id":{"type":"string","description":"当前项目或会话中已授权的数据集 UUID"}},"required":["dataset_id"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "chemistry_descriptors",
                description: "用本机 RDKit 计算一个 SMILES 的固定分子描述符。执行前必须由用户批准；不能传入代码、文件路径或 URL。",
                parametersJSON: #"{"type":"object","properties":{"smiles":{"type":"string","maxLength":4096,"description":"单个分子的 SMILES"}},"required":["smiles"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "search_literature",
                description: "检索 Crossref 公开文献元数据。查询发送到外部服务前必须由用户批准；不会自动下载 PDF 或写入文献库。",
                parametersJSON: #"{"type":"object","properties":{"query":{"type":"string","maxLength":500},"max_results":{"type":"integer","minimum":1,"maximum":20}},"required":["query"],"additionalProperties":false}"#
            ),
        ] + ResearchToolRegistry.workspaceToolDefinitions + ResearchToolRegistry.canvasToolDefinitions + [
            ModelToolDefinition(
                name: "propose_research_note",
                description: "提出一份新建研究笔记或报告的草稿。此工具不会直接写入；必须等待用户审批。content 使用 Markdown，引用使用 [citation:论文UUID:页码或位置]。",
                parametersJSON: #"{"type":"object","properties":{"title":{"type":"string"},"content":{"type":"string"},"project_id":{"type":"string"}},"required":["title","content"],"additionalProperties":false}"#
            )
        ]
    }

    func execute(name: String, argumentsJSON: String, context: AgentContext) async throws -> ResearchToolResult {
        let arguments = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) as? [String: Any] ?? [:]
        switch name {
        case "list_project_resources":
            return try listResources(arguments: arguments, context: context)
        case "read_project_notes":
            return try readNotes(arguments: arguments, context: context)
        case "read_paper":
            return try readPaper(arguments: arguments, context: context)
        case "read_dataset_summary":
            return try readDataset(arguments: arguments, context: context)
        case "propose_research_note":
            return try proposeNote(arguments: arguments, context: context)
        case "read_file":
            return ResearchToolResult(content: try workspace.readFile(arguments: arguments))
        case "list_dir":
            return ResearchToolResult(content: try workspace.listDirectory(arguments: arguments))
        case "glob":
            return ResearchToolResult(content: try workspace.glob(arguments: arguments))
        case "grep":
            return ResearchToolResult(content: try workspace.grep(arguments: arguments))
        case "write_file":
            let path = try requiredPath(arguments)
            let content = arguments["content"] as? String ?? ""
            guard content.count <= 2_000_000 else { throw ResearchToolError.invalidArguments("单次写入不得超过 2,000,000 字符") }
            var proposal = try workspace.proposeWrite(path: path, content: content, callID: context.toolCallID)
            if case .fileChange(let change) = proposal.kind, change.operation == .update {
                proposal.dangerous = true
            }
            return proposalResult(proposal)
        case "apply_patch":
            let path = try requiredPath(arguments)
            let patch = arguments["patch"] as? String ?? ""
            var proposal = try workspace.proposePatch(path: path, patch: patch, callID: context.toolCallID)
            proposal.dangerous = true
            return proposalResult(proposal)
        case "delete_file":
            let path = try requiredPath(arguments)
            let proposal = try workspace.proposeDelete(path: path, callID: context.toolCallID)
            return proposalResult(proposal)
        case "update_plan":
            guard let plan = AgentPlanEngine.parse(argumentsJSON, goal: context.missionContext ?? "当前任务") else {
                throw ResearchToolError.invalidArguments("计划 JSON 无效、超过 8 步、依赖缺失或存在环路")
            }
            return ResearchToolResult(content: "计划已更新为 \(plan.steps.count) 步，等待执行或用户编辑。计划本身不替代危险工具审批。", updatedPlan: plan)
        case "read_canvas":
            guard let canvas = context.canvasBridge else {
                throw ResearchToolError.notAuthorized("当前没有打开的画布；画布工具只在应用内画布会话中可用")
            }
            return ResearchToolResult(content: try canvas.readCanvas(arguments: arguments))
        case "write_canvas_plan":
            guard let canvas = context.canvasBridge else {
                throw ResearchToolError.notAuthorized("当前没有打开的画布；画布工具只在应用内画布会话中可用")
            }
            return ResearchToolResult(content: try canvas.writePlan(argumentsJSON: argumentsJSON))
        case "update_canvas_node_status":
            guard let canvas = context.canvasBridge else {
                throw ResearchToolError.notAuthorized("当前没有打开的画布；画布工具只在应用内画布会话中可用")
            }
            return ResearchToolResult(content: try canvas.updateNodeStatus(arguments: arguments))
        case "exec_command":
            let command: [String]
            if let argv = arguments["command"] as? [String] {
                command = argv
            } else if let executable = arguments["executable"] as? String,
                      let argv = arguments["arguments"] as? [String] {
                command = [executable] + argv
            } else {
                throw ResearchToolError.invalidArguments("command 必须是 argv 字符串数组；也可使用 executable + arguments")
            }
            let timeout = arguments["timeout_seconds"] as? Double ?? 30
            let executable = try AgentCommandRunner.validate(command: command)
            guard (1...120).contains(timeout) else { throw ResearchToolError.invalidArguments("timeout_seconds 必须在 1...120 之间") }
            let workingDirectory = try arguments["working_directory"].map { value -> String in
                guard let path = value as? String else { throw ResearchToolError.invalidArguments("working_directory 必须是字符串") }
                return path
            } ?? "."
            _ = try workspace.resolveDirectory(workingDirectory, mustExist: true)
            let resolvedCommand = [executable] + Array(command.dropFirst())
            let displayCommand = resolvedCommand.joined(separator: " ")
            let proposal = AgentWorkspaceToolProposal(
                toolCallID: context.toolCallID,
                kind: .command(AgentCommandProposal(
                    command: resolvedCommand, workingDirectory: workingDirectory, timeout: timeout,
                    networkAllowed: false,
                    summary: displayCommand
                )),
                summary: "在 \(workingDirectory) 执行：\(displayCommand)",
                targetPath: workingDirectory,
                dangerous: AgentCommandRunner.isDestructive(resolvedCommand)
            )
            return ResearchToolResult(
                content: "命令已通过静态校验，等待用户审批；尚未执行。",
                workspaceProposal: proposal
            )
        default:
            throw ResearchToolError.unknownTool(name)
        }
    }

    private func listResources(arguments: [String: Any], context: AgentContext) throws -> ResearchToolResult {
        let project = try resolveProject(arguments: arguments, context: context)
        var lines: [String] = []
        if let project {
            lines.append("项目：\(project.name)（\(project.id.uuidString)）")
            lines.append("方向：\(project.field)")
            lines.append("状态：\(project.status.rawValue)")
            lines.append("概述：\(project.summary)")
            lines.append("任务：")
            lines += project.tasks.map { "- [\($0.isDone ? "x" : " ")] \($0.title)" }
        } else {
            lines.append("未选择项目。现有项目：")
            lines += store.projects.map { "- \($0.name)（\($0.id.uuidString)）" }
        }

        let papers = context.paperIDs.isEmpty
            ? store.papers.filter { $0.projectID == project?.id }
            : store.papers.filter { context.paperIDs.contains($0.id) }
        lines.append("\n文献（\(papers.count)）：")
        lines += papers.map { paper in
            let attachment = paper.fileName == nil ? "无 PDF" : "有 PDF"
            return "- \(paper.title)｜\(paper.authors)｜\(paper.year)｜\(attachment)｜ID \(paper.id.uuidString)"
        }

        let datasets = context.datasetIDs.isEmpty
            ? store.datasets.filter { $0.projectID == project?.id }
            : store.datasets.filter { context.datasetIDs.contains($0.id) }
        lines.append("\n数据集（\(datasets.count)）：")
        lines += datasets.map { "- \($0.name)｜\($0.rowCount) 行｜字段：\($0.headers.joined(separator: ", "))｜ID \($0.id.uuidString)" }
        return ResearchToolResult(content: lines.joined(separator: "\n"))
    }

    private func readNotes(arguments: [String: Any], context: AgentContext) throws -> ResearchToolResult {
        guard let project = try resolveProject(arguments: arguments, context: context) else {
            return ResearchToolResult(content: "没有可读取的项目。请要求用户先选择项目。")
        }
        let text = """
        项目：\(project.name)
        研究概述：
        \(project.summary)

        实验笔记：
        \(project.notes.isEmpty ? "（暂无笔记）" : project.notes)
        """
        return ResearchToolResult(content: clip(text))
    }

    private func readPaper(arguments: [String: Any], context: AgentContext) throws -> ResearchToolResult {
        guard let idString = arguments["paper_id"] as? String,
              let id = UUID(uuidString: idString),
              let paper = store.papers.first(where: { $0.id == id }) else {
            throw ResearchToolError.invalidArguments("找不到指定论文 ID")
        }
        if !context.paperIDs.isEmpty {
            guard context.paperIDs.contains(id) else {
                throw ResearchToolError.notAuthorized("该论文不在本次会话选择的资料上下文中")
            }
        } else {
            let projectID = context.projectID ?? store.projects.first?.id
            guard let projectID, paper.projectID == projectID else {
                throw ResearchToolError.notAuthorized("该论文不属于当前研究项目")
            }
        }
        guard let url = store.paperFileURL(paper) else {
            return ResearchToolResult(content: "《\(paper.title)》没有 PDF 附件。题录：作者 \(paper.authors)，年份 \(paper.year)，DOI \(paper.doi)。不能声称已阅读全文。")
        }
        guard let document = PDFDocument(url: url) else {
            throw ResearchToolError.pdfUnreadable
        }

        let requestedStart = arguments["start_page"] as? Int ?? 1
        let startPage = min(max(requestedStart, 1), max(document.pageCount, 1))
        let maxPages = min(max(arguments["max_pages"] as? Int ?? 8, 1), 20)
        let pageCount = document.pageCount
        let endPage = min(pageCount, startPage + maxPages - 1)
        var extracted: [String] = []
        var citations: [Citation] = []
        var characters = 0

        if startPage > pageCount {
            return ResearchToolResult(content: "PDF 共 \(pageCount) 页，请求从第 \(requestedStart) 页开始，已超出范围。请使用 1 到 \(pageCount) 之间的页码。")
        }

        for index in (startPage - 1)..<endPage {
            guard let page = document.page(at: index),
                  let text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { continue }
            let pageLabel = "第 \(index + 1) 页"
            let clipped = String(text.prefix(6_000))
            extracted.append("\n--- \(pageLabel)｜引用标记：[citation:\(paper.id.uuidString):\(pageLabel)] ---\n\(clipped)")
            characters += clipped.count
            citations.append(Citation(
                paperID: paper.id,
                title: paper.title,
                locator: pageLabel,
                excerpt: String(clipped.prefix(240))
            ))
            if characters >= maxCharacters { break }
        }

        if extracted.isEmpty {
            return ResearchToolResult(content: "PDF 共 \(pageCount) 页，但没有可提取文本，可能是扫描件。当前版本不支持 OCR；不要根据文件名推测论文内容。")
        }

        let header = "论文：\(paper.title)\n作者：\(paper.authors)\n年份：\(paper.year)\nDOI：\(paper.doi)\n总页数：\(pageCount)\n本次读取：第 \(startPage)–\(endPage) 页\n"
        let continuation: String
        if endPage < pageCount {
            continuation = "\n\n[本次读到第 \(endPage) 页，共 \(pageCount) 页。需要后续内容时，用 start_page=\(endPage + 1) 继续读取。]"
        } else {
            continuation = "\n\n[已到最后一页。]"
        }
        return ResearchToolResult(content: clip(header + extracted.joined() + continuation), citations: citations)
    }

    private func readDataset(arguments: [String: Any], context: AgentContext) throws -> ResearchToolResult {
        guard let idString = arguments["dataset_id"] as? String,
              let id = UUID(uuidString: idString),
              let dataset = store.datasets.first(where: { $0.id == id }) else {
            throw ResearchToolError.invalidArguments("找不到指定数据集 ID")
        }
        if !context.datasetIDs.isEmpty {
            guard context.datasetIDs.contains(id) else {
                throw ResearchToolError.notAuthorized("该数据集不在本次会话选择的资料上下文中")
            }
        } else if let projectID = context.projectID ?? store.projects.first?.id {
            guard dataset.projectID == projectID else {
                throw ResearchToolError.notAuthorized("该数据集不属于当前研究项目")
            }
        } else {
            throw ResearchToolError.notAuthorized("请先选择研究项目或数据集")
        }
        let table = try store.fullTable(for: dataset)
        var lines = [
            "数据集：\(dataset.name)",
            "总行数：\(table.rows.count)；列数：\(table.headers.count)",
            "字段：\(table.headers.joined(separator: " | "))"
        ]
        let summaries = table.numericColumns.map {
            "\($0.name): n=\($0.count), mean=\(String(format: "%.4g", $0.mean)), min=\($0.minimum), max=\($0.maximum)"
        }
        if !summaries.isEmpty {
            lines.append("数值统计：\n" + summaries.joined(separator: "\n"))
        }
        lines.append("前 8 行：")
        for row in table.rows.prefix(8) {
            lines.append(row.joined(separator: " | "))
        }
        return ResearchToolResult(content: clip(lines.joined(separator: "\n")))
    }

    private func proposeNote(arguments: [String: Any], context: AgentContext) throws -> ResearchToolResult {
        guard let title = arguments["title"] as? String,
              let content = arguments["content"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ResearchToolResult(content: "标题和正文不能为空。")
        }
        guard let project = try resolveProject(arguments: arguments, context: context) else {
            throw ResearchToolError.notAuthorized("没有可写入笔记的研究项目，请先创建或选择项目")
        }
        let note = ProposedNote(title: title, content: content, projectID: project.id)
        return ResearchToolResult(
            content: "草稿已生成，等待用户审阅和确认。在确认前不要声称已经保存。",
            proposedNote: note
        )
    }

    private func requiredPath(_ arguments: [String: Any]) throws -> String {
        guard let path = arguments["path"] as? String,
              !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              path.count <= 1_024 else {
            throw ResearchToolError.invalidArguments("path 必须是工作区内的相对路径")
        }
        return path
    }

    private func proposalResult(_ proposal: AgentWorkspaceToolProposal) -> ResearchToolResult {
        let action: String
        switch proposal.kind {
        case .fileChange(let change):
            action = "已生成 \(change.operation.title) 变更预览（\(change.unifiedDiff.components(separatedBy: "\n").count) 行 diff），尚未写入。"
        case .command:
            action = "命令已准备完毕，尚未执行。"
        }
        return ResearchToolResult(content: action, workspaceProposal: proposal)
    }

    private func resolveProject(arguments: [String: Any], context: AgentContext) throws -> ResearchProject? {
        if let requestedID = arguments["project_id"] as? String {
            guard let id = UUID(uuidString: requestedID) else {
                throw ResearchToolError.invalidArguments("project_id 不是有效 UUID")
            }
            if let selectedID = context.projectID, id != selectedID {
                throw ResearchToolError.notAuthorized("不能访问当前所选项目之外的项目")
            }
            guard let project = store.projects.first(where: { $0.id == id }) else {
                throw ResearchToolError.invalidArguments("找不到指定项目，可能已被删除")
            }
            return project
        }
        if let id = context.projectID {
            guard let project = store.projects.first(where: { $0.id == id }) else {
                throw ResearchToolError.notAuthorized("当前所选项目不存在，请重新选择项目")
            }
            return project
        }
        return store.projects.first
    }

    private func clip(_ text: String) -> String {
        guard text.count > maxCharacters else { return text }
        return String(text.prefix(maxCharacters)) + "\n\n[内容已截断；如需后续页或更多数据，请明确说明。]"
    }

    static var workspaceToolDefinitions: [ModelToolDefinition] {
        [
            ModelToolDefinition(
                name: "update_plan",
                description: "创建或更新当前对话的简短计划。仅在三步以上复杂任务使用；普通问答不要调用。计划不执行工具，也不替代用户审批。",
                parametersJSON: #"{"type":"object","properties":{"goal":{"type":"string"},"steps":{"type":"array","maxItems":8,"items":{"type":"object","properties":{"id":{"type":"string"},"title":{"type":"string"},"instruction":{"type":"string"},"dependsOn":{"type":"array","items":{"type":"string"}},"risk":{"type":"string","enum":["low","medium","high"]},"requiresApproval":{"type":"boolean"}},"required":["id","title"]}}},"required":["goal","steps"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "read_file",
                description: "读取当前工作区内的 UTF-8 文本文件，按行号分段返回。大文件和二进制文件只返回元数据。",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string","description":"工作区相对路径，禁止绝对路径和 .."},"start_line":{"type":"integer","minimum":1},"max_lines":{"type":"integer","minimum":1,"maximum":2000}},"required":["path"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "list_dir",
                description: "列出工作区内一个目录的直接内容。不会读取文件内容。",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string","default":"."}},"required":[],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "glob",
                description: "按 * ? 模式查找工作区内文件；可用 path 限定目录。",
                parametersJSON: #"{"type":"object","properties":{"pattern":{"type":"string"},"path":{"type":"string","default":"."}},"required":["pattern"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "grep",
                description: "在工作区文本文件中搜索正则表达式，返回 path:line:content。默认最多 200 条。",
                parametersJSON: #"{"type":"object","properties":{"pattern":{"type":"string"},"path":{"type":"string","default":"."},"glob":{"type":"string"}},"required":["pattern"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "write_file",
                description: "新建文本文件或完整替换已有文本文件。先生成 diff，必须经用户审批后才写入；覆盖操作需二次确认。不得修改内部 JSON Store。",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "apply_patch",
                description: "对已有文本文件应用带 @@ 上下文的精确补丁。上下文不匹配会失败；审批后才写入。",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"},"patch":{"type":"string","description":"包含 @@ hunk 的 unified diff"}},"required":["path","patch"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "delete_file",
                description: "请求删除工作区内的文本文件。必须审批并二次确认；不支持递归删除目录。",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"}},"required":["path"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "exec_command",
                description: "在当前工作区或指定子目录运行受限 argv 命令（非交互 shell、默认断网、1–120 秒）。仅允许 ls/cat/grep/find/git 或白名单内 Python 等；必须用户审批，不支持依赖安装、sudo、任意 shell、管道或环境变量。",
                parametersJSON: #"{"type":"object","properties":{"command":{"type":"array","items":{"type":"string"},"description":"argv 数组，例如 [\"/bin/ls\",\"-la\"]；不要使用 shell 字符串"},"working_directory":{"type":"string","description":"工作区相对执行目录，默认 .；禁止绝对路径与 .."},"timeout_seconds":{"type":"number","minimum":1,"maximum":120,"default":30}},"required":["command"],"additionalProperties":false}"#
            )
        ]
    }

    static var canvasToolDefinitions: [ModelToolDefinition] {
        [
            ModelToolDefinition(
                name: "read_canvas",
                description: "读取当前画布：节点、连线、annotation、选中节点和最近运行状态。annotation 是用户写下的人工思路，应优先参考。只读，不修改画布。",
                parametersJSON: #"{"type":"object","properties":{"include":{"type":"array","items":{"type":"string","enum":["nodes","edges","annotations","selection","run"]},"description":"要读取的部分；省略时全部返回"},"node_id":{"type":"string","description":"可选，聚焦读取单个节点 ID"}},"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "write_canvas_plan",
                description: "把计划写成画布上的 Agent 分析节点与依赖边，便于用户查看和继续编辑。只追加节点和连线，不删除现有内容；不替代危险工具审批。",
                parametersJSON: #"{"type":"object","properties":{"goal":{"type":"string","description":"计划目标"},"steps":{"type":"array","minItems":1,"maxItems":8,"items":{"type":"object","properties":{"id":{"type":"string","description":"步骤 clientID，用于表达依赖"},"title":{"type":"string"},"instruction":{"type":"string","description":"该节点执行时的任务说明"},"dependsOn":{"type":"array","items":{"type":"string"}}},"required":["id","title"]}}},"required":["steps"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "update_canvas_node_status",
                description: "更新画布节点的协作状态（待办/进行中/已完成/受阻/待人工），让用户看到 Agent 的推进情况。只改协作标注，不改变 Workflow 执行状态。",
                parametersJSON: #"{"type":"object","properties":{"node_ids":{"type":"array","items":{"type":"string"},"description":"画布节点 UUID 列表"},"status":{"type":"string","enum":["planned","inProgress","done","blocked","needsHuman"]},"note":{"type":"string","description":"可选说明，仅作为工具结果返回"}},"required":["node_ids","status"],"additionalProperties":false}"#
            )
        ]
    }
}

struct AgentContext {
    var projectID: UUID?
    var paperIDs: [UUID] = []
    var datasetIDs: [UUID] = []
    var canvasReferences: [CanvasContextReference] = []
    /// 当前 Mission 的动态摘要；仅在该任务的主对话中注入。
    var missionContext: String?
    /// 工作区级 PROJECT_MEMORY.md；新会话和上下文压缩后用于接力。
    var projectMemoryContext: String?
    var reasoningEffort: ReasoningEffort?
    /// 当前画布的实时读写通道；为空时画布工具会明确拒绝。
    var canvasBridge: AgentCanvasBridge?
    /// 发送本轮消息时的画布快照，用于注入 annotation 与画布摘要。
    var canvasSnapshot: AgentCanvasSnapshot?
    /// Set by Runtime for each tool call so write proposals cannot be mixed
    /// with another call in the same conversation.
    var toolCallID: String = ""
    /// Optional prebuilt packet used by specialized entry points.
    var packet: AgentContextPacket?
}

enum ResearchToolError: LocalizedError {
    case unknownTool(String)
    case invalidArguments(String)
    case notAuthorized(String)
    case executionFailed(String)
    case pdfUnreadable

    var errorDescription: String? {
        switch self {
        case .unknownTool(let name): "未知工具：\(name)"
        case .invalidArguments(let message): "工具参数无效：\(message)"
        case .notAuthorized(let message): "工具访问未获授权：\(message)"
        case .executionFailed(let message): "命令进程启动/等待失败：\(message)"
        case .pdfUnreadable: "无法打开 PDF，文件可能已损坏或已被移动。"
        }
    }
}
