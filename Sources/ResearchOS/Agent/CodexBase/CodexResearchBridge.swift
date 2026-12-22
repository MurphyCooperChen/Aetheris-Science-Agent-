import Foundation

// MARK: - AgentModelClient 适配器

/// 把新循环的 CodexResponsesClient 适配为子代理 runner 所需的 `AgentModelClient`：
/// systemPrompt+messages → Responses input（developer + 角色消息），收集文本与工具调用。
@MainActor
final class CodexAgentModelClientAdapter: AgentModelClient {
    private let client: CodexResponsesClient
    private let model: String

    init(client: CodexResponsesClient, model: String) {
        self.client = client
        self.model = model
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        var input: [CodexResponseInputItem] = [
            .message(CodexInputMessage(
                role: "developer",
                content: [CodexInputContent(type: "input_text", text: systemPrompt)]
            )),
        ]
        // 复用主会话历史归一化：保留 assistant toolCalls 与 tool callID 配对，
        // 不把工具观察降格成普通 user 文本（否则子代理第二轮无法关联调用）。
        let wireMessages = messages.map { message in
            AgentMessage(
                role: AgentRole(rawValue: message.role) ?? .user,
                content: message.content ?? "",
                toolCalls: message.toolCalls.map { call in
                    AgentToolCall(
                        id: call.id,
                        name: call.name,
                        argumentsJSON: call.argumentsJSON
                    )
                },
                toolCallID: message.toolCallID,
                toolName: message.name
            )
        }
        input += CodexHistoryAdapter.inputItems(for: wireMessages)
        let request = CodexResponsesRequest(
            model: model,
            stream: true,
            input: input,
            tools: tools.map { tool in
                CodexToolDefinition(
                    name: tool.name,
                    description: tool.description,
                    parameters: (try? JSONDecoder().decode(
                        CodexJSONValue.self,
                        from: Data(tool.parametersJSON.utf8)
                    )) ?? .object([:])
                )
            },
            toolChoice: .string("auto"),
            parallelToolCalls: true,
            store: false
        )
        var text = ""
        let result = try await client.stream(request) { event in
            switch event {
            case .outputTextDelta(let delta):
                text += delta
                onText(delta)
            default:
                break
            }
        }
        var toolCalls: [ModelWireToolCall] = []
        for item in result.outputItems {
            if case .message(let message) = item, message.role == "assistant" {
                for content in message.content where content.type == "output_text" {
                    if text.isEmpty, let full = content.text { text = full }
                }
            }
            if case .functionCall(let call) = item {
                toolCalls.append(ModelWireToolCall(
                    id: call.id, name: call.name, argumentsJSON: call.arguments
                ))
            }
        }
        return ModelTurn(text: text, toolCalls: toolCalls)
    }
}

// MARK: - 科研上层接线（FR-9）

/// 科研上层接线：既有科研模块（registry/记忆/画布/子代理）换新循环执行宿主，
/// 模块逻辑不重写。路由对照旧循环 `AgentRuntime` L852-960（subagent/canvas/registry
/// 分发）与 L1883-1924（画布读/提案/提交）、L2487-2566（子代理成本闸门与只读限制）。
/// 写入/命令/记忆/画布变更均经三态审批（approved 落盘、denied 零写入、cancelled 中止 turn）。
@MainActor
final class CodexResearchBridge {
    typealias ApprovalHandler = CodexToolApprovalHandler

    /// 会话级科研状态（新循环侧对 conversation.plan/citations 的承接）。
    struct SessionState: Equatable {
        var citations: [Citation] = []
        var plan: AgentPlan?
    }

    private let store: WorkspaceStore
    private var context: AgentContext
    private let approve: ApprovalHandler
    private let registry: ResearchToolRegistry
    private let memoryLayer: AgentMemoryLayer
    private var canvasTools: AgentCanvasTools?
    private let modelClient: CodexResponsesClient
    private let modelName: String
    /// 权限矩阵（与 CodexToolHost 同源；P0-2：科研工具不得绕过）。
    private let permissionSettings: () -> AgentPermissionSettings
    /// 三类固定研究执行（文献检索/数据分析/化学描述符）的宿主执行器，
    /// 由 AgentRuntime 复用既有 `executeResearchOperation`（含完整审批/执行/产物）。
    /// 第二参数为子代理发起者名称；nil = 主会话。子代理必须走独立显式审批，
    /// 不能继承主会话的 automatic 模式。
    typealias ResearchOperationHandler = @MainActor (CodexToolCall, String?) async throws -> String?
    private let researchOperation: ResearchOperationHandler?
    /// 全网搜索与任务浏览器由 AgentRuntime 复用既有实现（含审批与审计）。
    typealias WebOperationHandler = @MainActor (CodexToolCall) async throws -> String?
    private let webOperation: WebOperationHandler?
    /// 输入栏“自动审批”仅对主会话生效；子代理不继承。
    private let webSearchAutoApprove: () -> Bool

    private(set) var state = SessionState()
    /// 当前正在执行的父 spawn_subagent callID，供 runtime 归组子调用产物。
    var activeParentCallID: String?
    /// 最近一条用户消息（子代理成本闸门用；由会话层更新）。
    var lastUserText: String = ""
    /// 计划更新回调（Task 10 UI 订阅）。
    var onPlanUpdated: ((AgentPlan) -> Void)?
    /// 笔记保存的产物审计（可选注入 AgentStore；nil 时跳过产物登记，差异见对照表）。
    var onArtifact: ((AgentArtifact) -> Void)?

    private var workspace: AgentWorkspaceTools {
        AgentWorkspaceTools(rootURL: store.supportDirectory, writeGate: store.writeGate)
    }

    init(
        store: WorkspaceStore,
        context: AgentContext = AgentContext(),
        modelClient: CodexResponsesClient,
        modelName: String,
        canvasTools: AgentCanvasTools? = nil,
        permissionSettings: @escaping () -> AgentPermissionSettings = { AgentPermissionSettings() },
        researchOperation: ResearchOperationHandler? = nil,
        webOperation: WebOperationHandler? = nil,
        webSearchAutoApprove: @escaping () -> Bool = { false },
        approve: @escaping ApprovalHandler
    ) {
        self.store = store
        self.context = context
        self.registry = ResearchToolRegistry(store: store)
        self.memoryLayer = AgentMemoryLayer(
            workspaceRoot: store.supportDirectory,
            missionID: context.missionID,
            writeGate: store.writeGate
        )
        self.modelClient = modelClient
        self.modelName = modelName
        self.canvasTools = canvasTools
        self.permissionSettings = permissionSettings
        self.researchOperation = researchOperation
        self.webOperation = webOperation
        self.webSearchAutoApprove = webSearchAutoApprove
        self.approve = approve
        // 子代理经同一 registry 执行 read/glob/grep/list；逐实际路径 deny，
        // 避免只校验调用根而让递归搜索进入 Private（第五轮 review）。
        self.registry.readPathAllowed = { [weak self] path in
            guard let self else { return false }
            let request = AgentPermissionRequest(
                capability: .readFile, target: path, scopePath: path
            )
            if case .deny = AgentPermissionEngine.decision(
                for: request, settings: self.permissionSettings()
            ) { return false }
            return true
        }
    }

    /// 科研工具面（Codex 形态；与宿主内置工具合并后发给模型）。
    /// registry.definitions 已含 AgentMemoryLayer 两个工具，不重复叠加。
    var definitions: [CodexToolDefinition] {
        var all = registry.definitions
        if let canvasTools {
            all += AgentCanvasTools.toolDefinitions
        }
        all += [WebSearchClient.toolDefinition]
        all += BrowserAgentTools.definitions
        all += [Self.subagentDefinition]
        return all.map { tool in
            CodexToolDefinition(
                name: tool.name,
                description: tool.description,
                parameters: (try? JSONDecoder().decode(
                    CodexJSONValue.self,
                    from: Data(tool.parametersJSON.utf8)
                )) ?? .object([:])
            )
        }
    }

    /// 执行科研工具。认识 → 返回文本；不认识 → nil（交宿主其余分支）。
    func execute(call: CodexToolCall) async throws -> String? {
        if call.name == "spawn_subagent" {
            return try await executeSubagent(call)
        }
        var toolContext = context
        toolContext.toolCallID = call.callID

        // P0-2：所有科研工具（含画布读/写）统一先过权限矩阵，deny 不可绕过。
        if let permissionRequest = permissionRequest(for: call) {
            if let denial = try await authorizeIfNeeded(
                call: call, permissionRequest: permissionRequest, initiator: nil
            ) {
                return denial
            }
        }

        if AgentCanvasTools.isCanvasTool(call.name) {
            return try await executeCanvas(call)
        }

        // 全网搜索与浏览器：复用 AgentRuntime 的权限矩阵、审批卡与浏览器窗口。
        if call.name == "web_search" || BrowserAgentTools.isBrowserTool(call.name),
           let webOperation,
           let output = try await webOperation(call) {
            return output
        }

        // 三类固定研究执行：交给宿主复用既有 executeResearchOperation。
        if Self.researchOperationNames.contains(call.name), let researchOperation {
            if let output = try await researchOperation(call, nil) {
                return output
            }
        }

        // 记忆工具走本实例单例 layer（registry 每次新建实例会丢 pending 提案）。
        if call.name == "memory_read_topic" || call.name == "propose_memory" {
            let memoryResult = try memoryLayer.executeTool(
                name: call.name,
                argumentsJSON: call.arguments,
                context: toolContext
            )
            return try await consume(
                ResearchToolResult(content: memoryResult.content, memoryProposal: memoryResult.proposal),
                call: call
            )
        }
        let result: ResearchToolResult
        do {
            result = try await registry.execute(
                name: call.name,
                argumentsJSON: call.arguments,
                context: toolContext
            )
        } catch ResearchToolError.unknownTool {
            return nil
        }
        return try await consume(result, call: call)
    }

    /// 三类既有固定研究执行工具（旧 runtime 在 registry 之外特殊处理）。
    static let researchOperationNames: Set<String> = [
        "search_literature", "analyze_dataset", "chemistry_descriptors",
    ]

    static func permissionDeniedText(_ reason: String) -> String {
        "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
    }

    /// 矩阵 deny 最优先；ask 必须经一次性审批，不能只处理 deny 后静默执行。
    /// - Returns: 应直接回填模型的拒绝文案；nil 表示允许继续。
    private func authorizeIfNeeded(
        call: CodexToolCall,
        permissionRequest: AgentPermissionRequest,
        initiator: String?
    ) async throws -> String? {
        let effect = AgentPermissionEngine.decision(
            for: permissionRequest,
            settings: permissionSettings()
        )
        if case .deny(let reason) = effect {
            return Self.permissionDeniedText(reason)
        }
        if call.name == "web_search", initiator == nil, webSearchAutoApprove() {
            return nil
        }
        // 三类研究执行有自己的完整审批卡（含外发/产物说明与 initiator），
        // 由 researchOperation 负责；笔记/记忆/补丁/画布提案也在 consume 中
        // 生成专用 diff/内容审批。这里只补“读取类 ask”的审批，避免双弹卡。
        // 三类研究执行与浏览器各有专用审批卡；全网搜索没有其他审批入口，
        // 必须在这里完成外发查询确认，不能因“非 readFile”直接放行。
        if permissionRequest.capability != .readFile && call.name != "web_search" { return nil }
        if Self.researchOperationNames.contains(call.name) { return nil }
        if case .ask = effect {
            let title: String
            if call.name == "web_search" {
                title = initiator.map { "\($0)：允许发送全网搜索查询？" } ?? "允许发送全网搜索查询？"
            } else {
                title = initiator.map { "\($0)：允许读取或执行？" } ?? "允许执行科研工具？"
            }
            let request = CodexToolApprovalRequest(
                callID: call.callID,
                toolName: call.name,
                title: title,
                summary: permissionRequest.target,
                reviewText: """
                工具：\(call.name)
                参数：\(call.arguments)
                范围：\(permissionRequest.scopePath ?? permissionRequest.target)
                \(initiator.map { "发起者：\($0)（子代理不继承自动审批）" } ?? "请核对后决定是否批准本次操作。")
                """,
                dangerous: permissionRequest.isDestructive || permissionRequest.containsOutboundData
            )
            switch await approve(request) {
            case .approved:
                return nil
            case .denied:
                return "用户拒绝了此次操作；工具未执行。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }
        return nil
    }

    /// 科研工具 → 权限能力/作用域（对照 AgentRuntime.permissionRequest(for:)）。
    /// analyze_dataset/chemistry_descriptors 属固定本地分析，用 readFile 能力
    /// （只读授权），其执行前批准由既有 ResearchApproval 流程负责。
    private func permissionRequest(for call: CodexToolCall) -> AgentPermissionRequest? {
        let args = Self.arguments(call.arguments)
        func path() -> String { args["path"] as? String ?? "." }
        let capability: AgentCapability
        let target: String
        let scopePath: String?
        var destructive = false
        var outbound = false
        switch call.name {
        case "read_file", "list_dir", "glob", "grep", "read_project_notes",
             "read_paper", "read_dataset_summary", "list_project_resources",
             "canvas_describe", "canvas_read_node", "memory_read_topic":
            capability = .readFile
            target = path()
            scopePath = target
        case "write_file", "apply_patch", "delete_file":
            capability = .writeFile
            target = path()
            scopePath = target
            destructive = call.name != "write_file"
        case "propose_research_note", "propose_memory", "update_plan":
            // 提案/计划不是直接写入：由各自审批卡把关；矩阵 writeFile deny 仍应阻断。
            capability = .writeFile
            target = call.name == "propose_research_note"
                ? "notes:\(args["title"] as? String ?? "")"
                : call.name
            scopePath = nil
        case "canvas_propose":
            capability = .writeFile
            target = "canvas:\(canvasTools?.workflowID?.uuidString ?? "unknown")"
            scopePath = nil
            destructive = true
        case "search_literature", "web_search":
            capability = .networkOutbound
            let host = call.name == "web_search" ? "cn.bing.com" : "api.crossref.org"
            target = "\(host): \((args["query"] as? String ?? "").prefix(300))"
            scopePath = call.name == "web_search" ? "https://cn.bing.com/search" : "https://api.crossref.org/works"
            outbound = true
        case let name where BrowserAgentTools.isBrowserTool(name):
            let destination = args["url"] as? String
                ?? (call.name == "browser_snapshot" ? "当前页面" : name)
            return AgentPermissionRequest(
                capability: .browser,
                target: destination,
                scopePath: destination,
                toolCallID: call.callID,
                containsOutboundData: call.name == "browser_type",
                isPassiveObservation: ["browser_snapshot", "browser_scroll", "browser_extract_references"].contains(call.name)
            )
        case "analyze_dataset", "chemistry_descriptors":
            capability = .readFile
            target = call.name == "analyze_dataset"
                ? "dataset:\(args["dataset_id"] as? String ?? "")"
                : "smiles:\((args["smiles"] as? String ?? "").prefix(64))"
            scopePath = nil
        case "spawn_subagent":
            return nil // 子代理内部逐工具过矩阵；启动本身无对应能力。
        default:
            return nil
        }
        return AgentPermissionRequest(
            capability: capability,
            target: target,
            scopePath: scopePath,
            toolCallID: call.callID,
            isDestructive: destructive,
            containsOutboundData: outbound
        )
    }

    // MARK: ResearchToolResult 消费（对照旧循环 L893-960）

    private func consume(_ result: ResearchToolResult, call: CodexToolCall) async throws -> String {
        var text = result.content

        if let plan = result.updatedPlan {
            state.plan = plan
            onPlanUpdated?(plan)
            text += "\n计划已更新为 \(plan.steps.count) 步。"
        }
        for citation in result.citations where !state.citations.contains(where: {
            $0.paperID == citation.paperID && $0.locator == citation.locator && $0.excerpt == citation.excerpt
        }) {
            state.citations.append(citation)
        }

        if let note = result.proposedNote {
            let decision = await approve(CodexToolApprovalRequest(
                callID: call.callID,
                toolName: call.name,
                title: "允许保存研究笔记草稿？",
                summary: note.title,
                reviewText: "《\(note.title)》\n\n\(note.content.prefix(4_000))",
                dangerous: false
            ))
            switch decision {
            case .approved:
                let saved = try saveNote(note)
                text += "\n" + saved
            case .denied:
                text += "\n用户拒绝了这次写入。草稿没有保存；不要再次写入，除非用户明确要求。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }

        if let proposal = result.workspaceProposal {
            let decision = await approve(CodexToolApprovalRequest(
                callID: call.callID,
                toolName: call.name,
                title: proposal.auditTitle,
                summary: proposal.summary,
                reviewText: proposal.reviewText,
                dangerous: proposal.dangerous
            ))
            switch decision {
            case .approved:
                let committed = try await commitWorkspace(proposal)
                text += "\n" + committed
            case .denied:
                text += "\n用户拒绝了该操作；未执行。不要绕过审批重试。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }

        if let memory = result.memoryProposal {
            let decision = await approve(CodexToolApprovalRequest(
                callID: call.callID,
                toolName: call.name,
                title: "允许写入记忆提案？",
                summary: memory.summary,
                reviewText: "类型：\(memory.type.rawValue)\n摘要：\(memory.summary)\n\n\(memory.detail.prefix(4_000))",
                dangerous: false
            ))
            switch decision {
            case .approved:
                _ = try memoryLayer.approve(memory)
                text += "\n记忆已按提案写入。"
            case .denied:
                _ = try memoryLayer.reject(memory)
                text += "\n用户拒绝了记忆写入；未保存。"
            case .cancelled:
                throw CodexTurnCancelled()
            }
        }
        return text
    }

    private func saveNote(_ note: ProposedNote) throws -> String {
        guard let projectID = note.projectID,
              let index = store.projects.firstIndex(where: { $0.id == projectID }) else {
            return "用户已批准，但目标项目已不存在；没有写入其他项目。"
        }
        let previousNotes = store.projects[index].notes
        let previousUpdatedAt = store.projects[index].updatedAt
        store.projects[index].notes += "\n\n## \(note.title)\n\n\(note.content)"
        store.projects[index].updatedAt = Date()
        do {
            try store.saveOrThrow()
            let artifact = AgentArtifact(title: note.title, content: note.content, projectID: projectID)
            onArtifact?(artifact)
            return "用户已批准。已将《\(note.title)》追加到目标项目笔记，产物 ID：\(artifact.id.uuidString)。没有覆盖原有内容。"
        } catch {
            store.projects[index].notes = previousNotes
            store.projects[index].updatedAt = previousUpdatedAt
            return "批准后的笔记保存失败，未生成产物：\(error.localizedDescription)"
        }
    }

    private func commitWorkspace(_ proposal: AgentWorkspaceToolProposal) async throws -> String {
        switch proposal.kind {
        case .fileChange(let change):
            return try workspace.commit(change, approvalID: UUID())
        case .command(let command):
            let result = try await AgentCommandRunner.run(
                command: command.command,
                root: store.supportDirectory,
                timeout: command.timeout,
                networkAllowed: command.networkAllowed
            )
            var output = "已执行（exit \(result.exitCode)）：\n\(result.stdout)"
            if !result.stderr.isEmpty { output += "\n stderr：\(result.stderr)" }
            if result.timedOut { output += "\n命令超时（\(Int(command.timeout)) 秒）。" }
            return output
        }
    }

    // MARK: 画布（对照 AgentRuntime L1883-1924）

    private func executeCanvas(_ call: CodexToolCall) async throws -> String {
        guard let canvasTools else {
            return "画布工具不可用：当前会话没有绑定工作流上下文。"
        }
        switch call.name {
        case "canvas_describe":
            return try canvasTools.describe()
        case "canvas_read_node":
            let arguments = Self.arguments(call.arguments)
            let node = arguments["node"] as? String ?? arguments["node_id"] as? String ?? ""
            return try canvasTools.readNode(idOrName: node)
        case "canvas_propose":
            return try await proposeCanvas(call, canvasTools: canvasTools)
        default:
            throw ResearchToolError.unknownTool(call.name)
        }
    }

    private func proposeCanvas(_ call: CodexToolCall, canvasTools: AgentCanvasTools) async throws -> String {
        let planStepID = state.plan?.steps.first(where: {
            $0.toolCallIDs.contains(call.callID)
        }).flatMap(AgentPlanCanvasBridge.stepToken)
        let proposal = try canvasTools.proposeChanges(
            call.arguments,
            toolCallID: call.callID,
            planStepID: planStepID
        )
        let decision = await approve(CodexToolApprovalRequest(
            callID: call.callID,
            toolName: call.name,
            title: "允许画布变更？",
            summary: "工作流 \(proposal.workflowID.uuidString.prefix(8)) 的 \(proposal.operations.count) 项操作",
            reviewText: "画布变更提案（\(proposal.operations.count) 项操作），批准后写入画布并记录 ledger。",
            dangerous: true
        ))
        switch decision {
        case .approved:
            return try canvasTools.commit(proposal)
        case .denied:
            return "用户拒绝了画布变更；画布未修改。不要绕过审批重试。"
        case .cancelled:
            throw CodexTurnCancelled()
        }
    }

    // MARK: 子代理（对照 AgentRuntime L2487-2566）

    private func executeSubagent(_ call: CodexToolCall) async throws -> String {
        let args = Self.arguments(call.arguments)
        guard let roleRaw = args["role"] as? String,
              let role = AgentSubagentRole(rawValue: roleRaw) else {
            return "spawn_subagent 参数无效：role 必须是 file_explorer/literature_researcher/data_analyst。"
        }
        let objective = args["objective"] as? String ?? ""
        let hasDelegationKeyword = ["子代理", "委派", "并行检索", "多个 agent", "subagent"].contains {
            lastUserText.localizedCaseInsensitiveContains($0)
        }
        let hasNegated = ["不要委派", "不要使用子代理", "禁止子代理", "无需子代理", "不要并行检索", "do not delegate", "no subagent"].contains {
            lastUserText.localizedCaseInsensitiveContains($0)
        }
        let explicitlyRequested = hasDelegationKeyword && !hasNegated
        let request = AgentSubagentRequest(
            role: role,
            objective: objective,
            contextDigest: args["context_digest"] as? String ?? "",
            deliverableFormat: args["deliverable_format"] as? String ?? "摘要 + 证据 + 产物引用",
            allowedPaths: args["allowed_paths"] as? [String] ?? [],
            explicitlyRequested: explicitlyRequested
        )
        let allowed = explicitlyRequested || (args["independent_parallel_work"] as? Bool == true && state.plan != nil)
        guard allowed else {
            return "未启动子代理：不满足成本闸门（需明确委派、独立并行或高价值大产出）。请主代理直接完成该步骤。"
        }

        let previousParent = activeParentCallID
        activeParentCallID = call.callID
        defer { activeParentCallID = previousParent }
        let runner = AgentSubagentRunner()
        let adapter = CodexAgentModelClientAdapter(client: modelClient, model: modelName)
        let tools = registry.definitions.filter { role.allowedTools.contains($0.name) }
        let result = await runner.run(
            request: request,
            client: adapter,
            tools: tools
        ) { [weak self] toolCall in
            guard let self else { throw AgentSubagentRunnerError.denied("运行时已释放") }
            guard role.allowedTools.contains(toolCall.name) else {
                throw AgentSubagentRunnerError.denied("角色 \(role.displayName) 无权调用 \(toolCall.name)")
            }
            try AgentSubagentPathGuard.validate(
                toolName: toolCall.name,
                argumentsJSON: toolCall.argumentsJSON,
                allowedPaths: request.allowedPaths,
                workspaceRoot: self.store.supportDirectory
            )
            var subContext = self.context
            subContext.toolCallID = toolCall.id
            let codexCall = CodexToolCall(
                itemID: toolCall.id, callID: toolCall.id, name: toolCall.name,
                namespace: nil, arguments: toolCall.argumentsJSON
            )
            // P0-2：子代理同样逐工具过权限矩阵；ask 必须显式审批且不继承自动模式。
            if let request = self.permissionRequest(for: codexCall) {
                if let denial = try await self.authorizeIfNeeded(
                    call: codexCall, permissionRequest: request, initiator: role.displayName
                ) {
                    throw AgentSubagentRunnerError.denied(denial)
                }
            }
            // 文献检索/数据分析/化学描述符不在 registry 内，主会话由专用
            // researchOperation 执行；子代理也必须走同一执行链（含产物登记、
            // literatureItems 与独立显式审批），不能直接 registry.execute。
            if Self.researchOperationNames.contains(toolCall.name),
               let researchOperation = self.researchOperation,
               let output = try await researchOperation(codexCall, role.displayName) {
                return output
            }
            let output = try await self.registry.execute(
                name: toolCall.name,
                argumentsJSON: toolCall.argumentsJSON,
                context: subContext
            )
            guard output.workspaceProposal == nil, output.proposedNote == nil, output.memoryProposal == nil else {
                throw AgentSubagentRunnerError.denied("子代理不能直接提交写入提案；请由主会话执行")
            }
            return output.content
        }
        guard result.status != .denied else {
            return result.summaryMarkdown.isEmpty ? "子代理被拒绝或取消，未返回结果。" : result.summaryMarkdown
        }
        var text = result.summaryMarkdown
        text += "\n\n（子代理完成：\(result.toolCallCount) 次工具调用，耗时 \(Int(result.duration)) 秒）"
        return text
    }

    // MARK: 工具

    private static func arguments(_ raw: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] ?? [:]
    }

    private static let subagentDefinition = ModelToolDefinition(
        name: "spawn_subagent",
        description: "仅在用户明确要求委派、或独立可并行且会产生大量探索结果时启动受控子代理。角色：file_explorer/literature_researcher/data_analyst。子代理独立上下文，只回传摘要；写、网络和命令审批仍由主会话处理。",
        parametersJSON: #"{"type":"object","properties":{"role":{"type":"string","enum":["file_explorer","literature_researcher","data_analyst"]},"objective":{"type":"string"},"context_digest":{"type":"string"},"deliverable_format":{"type":"string"},"allowed_paths":{"type":"array","items":{"type":"string"}},"estimated_output_tokens":{"type":"integer"},"independent_parallel_work":{"type":"boolean"},"high_value":{"type":"boolean"}},"required":["role","objective"],"additionalProperties":false}"#
    )
}
