import Foundation
import Observation

@MainActor
@Observable
final class AgentRunState {
    var conversationID: UUID
    var isRunning = false
    var streamingText = ""
    var errorMessage: String?
    fileprivate(set) var pendingApproval: PendingApproval?
    fileprivate(set) var resolvingApproval: PendingApproval?
    fileprivate(set) var resolvingDecision: Bool?
    var steps: [AgentTaskStep] = []
    var reasoningSummaries: [String] = []
    var activeRunID: UUID?
    var contextPacket: AgentContextPacket?
    /// 团体运行时用于事件标题与正在发言的成员展示；普通对话为 nil。
    var speakerName: String?
    var eventPrefix: String?
    fileprivate var task: Task<Void, Never>?
    fileprivate var isCancellationRequested = false
    fileprivate var approvalContinuation: CheckedContinuation<Bool?, Never>?
    fileprivate var approvalToolCallID: String?
    fileprivate var preparedExecutions: [String: PreparedResearchExecution] = [:]
    fileprivate var permissionRequests: [String: AgentPermissionRequest] = [:]
    fileprivate var pendingLiteratureExecutions: [String: UUID] = [:]
    fileprivate var executionArtifactPaths: [String: [String]] = [:]
    fileprivate var browserApproval: BrowserApprovalRequest?
    /// Structured Crossref hits keyed by tool-call id, attached to the tool
    /// message after a successful search so the UI can offer library import.
    fileprivate var literatureResults: [String: [LiteratureReference]] = [:]
    /// P0：自动压缩失败后本会话停用，避免反复压缩刷 token。
    fileprivate var compactionDisabled = false
    fileprivate(set) var compactionFailureCount = 0
    fileprivate var lastMicrocompactFold = 0

    var activeApproval: PendingApproval? {
        resolvingApproval ?? pendingApproval
    }

    var isResolvingApproval: Bool {
        resolvingApproval != nil
    }

    init(conversationID: UUID) {
        self.conversationID = conversationID
    }
}

@MainActor
@Observable
final class AgentRuntime {
    private(set) var runs: [UUID: AgentRunState] = [:]

    private let store: WorkspaceStore
    private let agentStore: AgentStore
    private let runHistory: AgentRunHistoryStore?
    private let tools: ResearchToolRegistry
    let browserController = MissionBrowserController()
    let executionStore: ResearchExecutionStore
    private let analysisService: ResearchAnalysisService
    private let literatureClient: LiteratureSearchClient
    /// manual: 每次确认；automatic: 当前项目内固定研究操作自动批准；full 不提供任意 shell 权限。
    var approvalMode = "manual"

    init(store: WorkspaceStore, agentStore: AgentStore, runHistory: AgentRunHistoryStore? = nil, literatureClient: LiteratureSearchClient? = nil) {
        self.store = store
        self.agentStore = agentStore
        self.runHistory = runHistory
        self.literatureClient = literatureClient ?? LiteratureSearchClient()
        tools = ResearchToolRegistry(store: store)
        let executions = ResearchExecutionStore(
            root: store.supportDirectory,
            paths: store.paths,
            writeGate: store.writeGate
        )
        executionStore = executions
        analysisService = ResearchAnalysisService(
            workspaceStore: store,
            executionStore: executions,
            agentStore: agentStore
        )
        NotificationCenter.default.addObserver(
            forName: .researchOSResolveBrowserApproval,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let approvalID = notification.userInfo?["approvalID"] as? UUID,
                  let approved = notification.userInfo?["approved"] as? Bool else { return }
            let confirmed = notification.userInfo?["dangerousConfirmed"] as? Bool ?? false
            Task { @MainActor in
                self?.resolveBrowserApproval(id: approvalID, approved: approved, dangerousConfirmed: confirmed)
            }
        }
    }

    func state(for conversationID: UUID?) -> AgentRunState? {
        guard let conversationID else { return nil }
        return runs[conversationID]
    }

    // Compatibility accessors for the original workspace and tests.
    var isRunning: Bool {
        runs.values.contains(where: \.isRunning)
    }

    var streamingText: String {
        firstActiveRun?.streamingText ?? ""
    }

    var errorMessage: String? {
        runs.values.first(where: { $0.errorMessage != nil })?.errorMessage
    }

    var errorConversationID: UUID? {
        runs.values.first(where: { $0.errorMessage != nil })?.conversationID
    }

    var pendingApproval: PendingApproval? {
        pendingApprovals.first
    }

    /// Requests that are still waiting for an explicit user decision.
    var pendingApprovals: [PendingApproval] {
        runs.values.compactMap(\.pendingApproval)
    }

    /// Decisions currently being written back; these are not actionable again.
    var resolvingApprovals: [PendingApproval] {
        runs.values.compactMap(\.resolvingApproval)
    }

    func approval(for conversationID: UUID?, toolCallID: String? = nil) -> PendingApproval? {
        guard let conversationID else {
            if let toolCallID {
                return pendingApprovals.first { $0.toolCallID == toolCallID }
            }
            return pendingApproval
        }
        guard let state = runs[conversationID] else { return nil }
        if let toolCallID {
            if state.pendingApproval?.toolCallID == toolCallID {
                return state.pendingApproval
            }
            if state.resolvingApproval?.toolCallID == toolCallID {
                return state.resolvingApproval
            }
            return nil
        }
        return state.activeApproval
    }

    func discardConversation(_ conversationID: UUID) {
        cancelAndDiscard(state: runs[conversationID], remove: true)
    }

    func cancelAll() {
        for state in Array(runs.values) {
            cancelAndDiscard(state: state, remove: true)
        }
    }

    var steps: [AgentTaskStep] {
        firstActiveRun?.steps ?? runs.values.first(where: { !$0.steps.isEmpty })?.steps ?? []
    }

    var activeConversationID: UUID? {
        firstActiveRun?.conversationID
    }

    private var firstActiveRun: AgentRunState? {
        runs.values.first(where: \.isRunning)
    }

    private var workspaceWritesActive: Bool {
        store.writeGate?.isActive != false && agentStore.writeGate?.isActive != false
    }

    private var toolDefinitions: [ModelToolDefinition] {
        tools.definitions + BrowserAgentTools.definitions
    }

    private func ensureWorkspaceWritesActive() throws {
        guard workspaceWritesActive else { throw WorkspaceStoreError.inactive }
    }

    func send(
        prompt: String,
        conversation: AgentConversation,
        context: AgentContext,
        profile: ModelProfile,
        client: (any AgentModelClient)? = nil
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        startRun(
            conversation: conversation,
            context: context,
            profile: profile,
            client: client,
            userPrompt: trimmed
        )
    }

    /// 在团体会话中发起一次群聊任务：有 @ 时只由被点名成员回答，
    /// 否则由召集人规划、成员依次执行、召集人汇总。
    func sendTeam(
        prompt: String,
        conversation: AgentConversation,
        team: AgentTeam,
        context: AgentContext,
        profile: ModelProfile,
        client: (any AgentModelClient)? = nil
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var teamConversation = conversation
        if teamConversation.teamID == nil {
            teamConversation.teamID = team.id
            teamConversation.teamName = team.name
        }
        startRun(
            conversation: teamConversation,
            context: context,
            profile: profile,
            client: client,
            userPrompt: trimmed,
            team: team
        )
    }

    /// Regenerates the last user turn without appending a duplicate prompt.
    /// The conversation is expected to end with that user message (forked
    /// branches satisfy this invariant).
    func regenerate(
        conversation: AgentConversation,
        context: AgentContext,
        profile: ModelProfile,
        client: (any AgentModelClient)? = nil,
        team: AgentTeam? = nil
    ) {
        guard conversation.messages.last?.role == .user else { return }
        startRun(
            conversation: conversation,
            context: context,
            profile: profile,
            client: client,
            userPrompt: nil,
            team: team
        )
    }

    private func startRun(
        conversation: AgentConversation,
        context: AgentContext,
        profile: ModelProfile,
        client: (any AgentModelClient)?,
        userPrompt: String?,
        team: AgentTeam? = nil
    ) {
        guard workspaceWritesActive else { return }
        let state = runs[conversation.id] ?? AgentRunState(conversationID: conversation.id)
        guard !state.isRunning else { return }
        runs[conversation.id] = state

        var conversation = conversation
        // Titles are user-confirmed at creation; the first prompt must not
        // overwrite them.
        conversation.projectID = context.projectID
        conversation.paperIDs = context.paperIDs
        conversation.datasetIDs = context.datasetIDs
        if let userPrompt {
            conversation.messages.append(AgentMessage(role: .user, content: userPrompt))
        }
        agentStore.update(conversation)

        state.streamingText = ""
        state.errorMessage = nil
        state.steps = []
        state.reasoningSummaries = []
        let runID = UUID()
        state.activeRunID = runID
        let effectivePrompt = userPrompt ?? conversation.messages.last(where: { $0.role == .user })?.content ?? ""
        let historyRun = runHistory?.beginRun(
            id: runID,
            conversationID: conversation.id,
            projectID: context.projectID,
            profileID: profile.id,
            modelID: profile.modelID
        )
        _ = historyRun
        recordEvent(
            AgentRunEvent.Kind.runStarted,
            title: "开始研究任务",
            detail: "模型：\(profile.modelID.isEmpty ? profile.name : profile.modelID)",
            to: state
        )
        let packet = AgentContextBuilder.make(
            context: context,
            prompt: effectivePrompt,
            store: store,
            conversationID: conversation.id,
            runID: runID,
            canvasReferences: context.canvasReferences
        )
        state.contextPacket = packet
        runHistory?.updateContext(packet, for: runID)
        recordEvent(
            AgentRunEvent.Kind.context,
            title: "本轮上下文已组装",
            detail: "\(packet.blocks.count) 个块 · 约 \(packet.estimatedTokens) tokens · \(packet.truncated ? "有截断" : "未截断")",
            to: state
        )
        state.isCancellationRequested = false
        clearApprovalPresentation(state)
        state.isRunning = true

        state.task = Task { [weak self, weak state] in
            guard let self, let state else { return }
            defer {
                state.isRunning = false
                state.streamingText = ""
                state.task = nil
                self.finishApproval(state)
            }
            var runOutcome: AgentRunStatus = .succeeded
            var runError: String?
            do {
                let modelClient: any AgentModelClient
                if let client {
                    modelClient = client
                } else {
                    guard store.settings.modelRoutingPolicy.allows(profile) else {
                        throw AgentModelError.invalidConfiguration(
                            "当前隐私路由为「\(store.settings.modelRoutingPolicy.title)」，已阻止向该模型发送上下文。请在设置 → 隐私与连接中调整。"
                        )
                    }
                    let key: String
                    if profile.provider == .aetherisCloud {
                        key = (try? await CloudSessionCoordinator.shared.validAccessToken()) ?? ""
                    } else {
                        key = try agentStore.apiKey(for: profile)
                    }
                    if key.isEmpty && profile.provider != .openAICompatible {
                        throw AgentModelError.missingAPIKey
                    }
                    modelClient = AgentClientFactory.make(profile: profile, apiKey: key)
                }
                if let team {
                    try await runTeamLoop(
                        task: effectivePrompt,
                        conversation: &conversation,
                        state: state,
                        context: context,
                        profile: profile,
                        client: modelClient,
                        team: team
                    )
                } else {
                    try await runLoop(
                        conversation: &conversation,
                        state: state,
                        context: context,
                        profile: profile,
                        client: modelClient
                    )
                }
            } catch is CancellationError {
                runOutcome = .cancelled
                runError = AgentModelError.cancelled.localizedDescription
                preservePartialStream(state: state, in: &conversation)
                if workspaceWritesActive {
                    state.errorMessage = AgentModelError.cancelled.localizedDescription
                    appendSystemNote("任务已取消。已保留此前的对话和工具结果。", to: &conversation)
                }
            } catch {
                runOutcome = state.isCancellationRequested ? .cancelled : .failed
                runError = ModelErrorSanitizer.displayMessage(for: error)
                preservePartialStream(state: state, in: &conversation)
                if workspaceWritesActive {
                    let message = ModelErrorSanitizer.displayMessage(for: error)
                    state.errorMessage = message
                    appendSystemNote("请求中断：\(message)", to: &conversation)
                    agentStore.record("agent_error", detail: message)
                }
            }
            if workspaceWritesActive {
                agentStore.update(conversation)
                if runOutcome == .succeeded {
                    recordEvent(AgentRunEvent.Kind.runCompleted, title: "任务完成", status: "success", to: state)
                } else if runOutcome == .cancelled {
                    recordEvent(AgentRunEvent.Kind.cancelled, title: "任务已取消", detail: runError ?? "", status: "cancelled", to: state, errorKind: AgentRunErrorKind.cancelled)
                } else {
                    recordEvent(AgentRunEvent.Kind.error, title: "任务失败", detail: runError ?? "未知错误", status: "error", to: state, errorKind: AgentRunErrorKind.modelError)
                }
                if let runID = state.activeRunID {
                    runHistory?.finish(runID, status: runOutcome, errorSummary: runError)
                }
                state.activeRunID = nil
            } else if let runID = state.activeRunID {
                runHistory?.finish(runID, status: .interrupted, errorSummary: "工作区已切换，运行中断")
                state.activeRunID = nil
            }
        }
    }

    func cancel(conversationID: UUID? = nil) {
        if let conversationID {
            cancelAndDiscard(state: runs[conversationID], remove: false)
        } else {
            // A workspace-wide stop must release every suspended approval,
            // not just the first active conversation.
            for state in Array(runs.values) {
                cancelAndDiscard(state: state, remove: false)
            }
        }
    }

    /// Preferred approval entry point. Both IDs must match the live request.
    /// `approvalID` additionally protects against reused model tool-call IDs
    /// from a stale card in a later run.
    @discardableResult
    func resolveApproval(
        conversationID: UUID,
        toolCallID: String,
        approvalID: UUID? = nil,
        approved: Bool,
        dangerousConfirmed: Bool = false
    ) -> Bool {
        guard workspaceWritesActive,
              let state = runs[conversationID],
              state.conversationID == conversationID,
              state.approvalToolCallID == toolCallID,
              let request = state.pendingApproval,
              request.conversationID == conversationID,
              request.toolCallID == toolCallID,
              approvalID == nil || request.id == approvalID,
              !approved || !request.requiresDangerousConfirmation || dangerousConfirmed,
              let continuation = state.approvalContinuation else { return false }

        state.approvalContinuation = nil
        state.approvalToolCallID = nil
        state.pendingApproval = nil
        finishBrowserApproval(state)
        // Keep the exact request visible while the resumed run performs the
        // approved write or records the rejection.
        state.resolvingApproval = request
        state.resolvingDecision = approved
        if let permissionRequest = state.permissionRequests.removeValue(forKey: toolCallID) {
            recordPermission(
                approved ? .allowWithoutPrompt : .deny("用户拒绝本次操作"),
                request: permissionRequest,
                approvalID: request.id,
                reason: approved ? "用户已批准本次操作" : "用户拒绝本次操作"
            )
        }
        recordEvent(
            AgentRunEvent.Kind.approvalResolved,
            title: approved ? "已批准本次操作" : "已拒绝本次操作",
            status: approved ? "success" : "cancelled",
            to: state,
            toolCallID: toolCallID
        )
        continuation.resume(returning: approved)
        return true
    }

    /// Compatibility entry point. An explicit conversation must match; when
    /// omitted, only the oldest/live continuation is considered.
    @discardableResult
    func resolveApproval(conversationID: UUID? = nil, toolCallID: String? = nil, approved: Bool) -> Bool {
        let target: AgentRunState?
        if let conversationID {
            target = runs[conversationID]
        } else if let toolCallID {
            target = runs.values.first { $0.approvalToolCallID == toolCallID }
        } else {
            target = runs.values.first(where: { $0.approvalContinuation != nil })
        }
        guard let state = target else { return false }
        let callID = toolCallID ?? state.approvalToolCallID ?? ""
        return resolveApproval(
            conversationID: state.conversationID,
            toolCallID: callID,
            approved: approved
        )
    }

    private func cancelAndDiscard(state: AgentRunState?, remove: Bool) {
        guard let state else { return }
        state.task?.cancel()
        state.isCancellationRequested = true
        finishBrowserApproval(state)
        if let continuation = state.approvalContinuation {
            state.approvalContinuation = nil
            state.approvalToolCallID = nil
            clearApprovalPresentation(state)
            continuation.resume(returning: false)
        } else {
            clearApprovalPresentation(state)
        }
        for prepared in state.preparedExecutions.values {
            cancelAwaitingExecution(prepared.record.id)
        }
        for executionID in state.pendingLiteratureExecutions.values {
            cancelAwaitingExecution(executionID)
        }
        state.preparedExecutions.removeAll()
        state.pendingLiteratureExecutions.removeAll()
        if remove {
            runs.removeValue(forKey: state.conversationID)
        }
    }

    private func cancelAwaitingExecution(_ id: UUID) {
        guard executionStore.record(id: id)?.status == .awaitingApproval else { return }
        try? executionStore.cancel(id: id, reason: "对话已停止，操作未启动")
        if store.writeGate?.isActive != false {
            agentStore.record("research_execution_cancelled", detail: id.uuidString)
        }
    }

    private func clearApprovalPresentation(_ state: AgentRunState) {
        state.pendingApproval = nil
        state.resolvingApproval = nil
        state.resolvingDecision = nil
    }

    private func finishApproval(_ state: AgentRunState) {
        finishBrowserApproval(state)
        // A task must never terminate while its continuation remains suspended.
        if let continuation = state.approvalContinuation {
            state.approvalContinuation = nil
            state.approvalToolCallID = nil
            continuation.resume(returning: false)
        }
        for prepared in state.preparedExecutions.values {
            cancelAwaitingExecution(prepared.record.id)
        }
        for executionID in state.pendingLiteratureExecutions.values {
            cancelAwaitingExecution(executionID)
        }
        state.preparedExecutions.removeAll()
        state.pendingLiteratureExecutions.removeAll()
        state.permissionRequests.removeAll()
        clearApprovalPresentation(state)
    }

    private func runLoop(
        conversation: inout AgentConversation,
        state: AgentRunState,
        context: AgentContext,
        profile: ModelProfile,
        client: any AgentModelClient,
        speaker: AgentTeamMember? = nil,
        instruction: String? = nil
    ) async throws {
        let basePrompt = state.contextPacket?.systemPrompt ?? makeSystemPrompt(context: context)
        let promptWithBrowser = basePrompt.contains("【任务浏览器】")
            ? basePrompt
            : basePrompt + "\n\n" + BrowserAgentTools.systemPromptAddendum
        let systemPrompt: String
        if let speaker {
            var role = """

            【团体角色】你是「\(speaker.name)」\(speaker.isConvenor ? "（召集人）" : "（成员）")。
            \(speaker.rolePrompt)
            """
            if let instruction, !instruction.isEmpty {
                role += "\n\n" + instruction
            }
            systemPrompt = promptWithBrowser + role
            state.speakerName = speaker.name
            state.eventPrefix = "[\(speaker.name)] "
        } else {
            systemPrompt = promptWithBrowser
            state.speakerName = nil
            state.eventPrefix = nil
        }
        defer {
            if speaker != nil {
                state.speakerName = nil
                state.eventPrefix = nil
            }
        }

        let budget = AgentResourceBudget.forEffort(profile.reasoningEffort)
        var budgetState = AgentRunBudgetState(budget: budget)
        for stepIndex in 0..<budget.maxModelCalls {
            try Task.checkCancellation()
            try ensureWorkspaceWritesActive()
            // 压缩只发生在上一个 assistant 回合完整结束之后、下一次模型调用之前，
            // 绝不插入单轮工具执行过程中。
            await compactHistoryIfNeeded(
                conversation: &conversation,
                state: state,
                profile: profile,
                client: client
            )
            let wireMessages = makeWireMessages(
                conversation: conversation,
                stepIndex: stepIndex,
                packet: state.contextPacket,
                profile: profile
            )
            let inputCharacters = wireCharacterCount(wireMessages)
            let estimatedInputTokens = AgentCompactionPlanner.estimatedTokens(characters: inputCharacters)
            try budgetState.recordModel(inputCharacters: inputCharacters)
            state.streamingText = ""
            let assistantID = UUID()
            var assistant = AgentMessage(id: assistantID, role: .assistant, content: "")
            if let speaker {
                assistant.authorID = speaker.id
                assistant.authorName = speaker.name
                assistant.authorRole = speaker.isConvenor ? "召集人" : "成员"
            }
            conversation.messages.append(assistant)
            let stepSystemPrompt = compactionSystemPrompt(
                conversation: conversation,
                state: state,
                base: systemPrompt
            )
            let modelStarted = Date()
            recordEvent(
                AgentRunEvent.Kind.modelStarted,
                title: "模型第 \(stepIndex + 1) 轮",
                detail: "正在生成回答或选择工具…",
                to: state,
                attempt: stepIndex + 1,
                planIndex: runningPlanIndex(conversation),
                tokens: AgentRunTokenUsage(input: estimatedInputTokens, output: 0)
            )
            let turn = try await client.streamTurn(
                systemPrompt: stepSystemPrompt,
                messages: wireMessages,
                tools: toolDefinitions
            ) { delta in
                state.streamingText += delta
            }
            let modelElapsed = Date().timeIntervalSince(modelStarted)
            let stepThought = turnText(turn.text, reasoning: turn.reasoning)
            recordEvent(
                AgentRunEvent.Kind.modelCompleted,
                title: "第 \(stepIndex + 1) 轮响应完成",
                detail: turn.toolCalls.isEmpty ? "生成正式回答" : "请求 \(turn.toolCalls.count) 个工具调用",
                status: "success",
                to: state,
                duration: modelElapsed,
                attempt: stepIndex + 1,
                planIndex: runningPlanIndex(conversation),
                thought: stepThought,
                durationMS: milliseconds(modelElapsed),
                tokens: AgentRunTokenUsage(
                    input: estimatedInputTokens,
                    output: AgentCompactionPlanner.estimatedTokens(characters: turn.text.count)
                )
            )
            if let reasoning = turn.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines), !reasoning.isEmpty {
                state.reasoningSummaries.append(reasoning)
                recordEvent(
                    AgentRunEvent.Kind.reasoning,
                    title: "提供商返回的推理摘要",
                    detail: reasoning,
                    to: state,
                    attempt: stepIndex + 1,
                    planIndex: runningPlanIndex(conversation),
                    thought: reasoning
                )
            }

            assistant.content = turn.text
            assistant.reasoningContent = turn.reasoning
            if let index = conversation.messages.firstIndex(where: { $0.id == assistantID }) {
                conversation.messages[index].content = turn.text
                conversation.messages[index].reasoningContent = turn.reasoning
            }
            assistant.toolCalls = turn.toolCalls.map {
                AgentToolCall(id: $0.id, name: $0.name, argumentsJSON: $0.argumentsJSON)
            }
            if let index = conversation.messages.firstIndex(where: { $0.id == assistantID }) {
                conversation.messages[index] = assistant
            }
            try ensureWorkspaceWritesActive()
            agentStore.update(conversation)

            if turn.toolCalls.isEmpty {
                if conversation.compaction != nil, AgentCompactionObservation.looksLikeTaskLoss(turn.text) {
                    recordEvent(
                        AgentRunEvent.Kind.error,
                        title: "压缩后疑似丢失任务",
                        detail: "模型在压缩后询问下一步；请检查摘要是否保留了当前指令与待办。",
                        status: "error",
                        to: state,
                        attempt: stepIndex + 1,
                        errorKind: AgentRunErrorKind.possibleTaskLoss
                    )
                }
                if var plan = conversation.plan {
                    for index in plan.steps.indices where [.running, .waitingApproval, .ready].contains(plan.steps[index].status) {
                        plan.steps[index].status = .completed
                        plan.steps[index].updatedAt = Date()
                    }
                    plan.updatedAt = Date()
                    conversation.plan = plan
                    agentStore.update(conversation)
                }
                agentStore.record("agent_turn_completed", detail: "第 \(stepIndex + 1) 轮后直接回答")
                return
            }

            for call in turn.toolCalls {
                try Task.checkCancellation()
                try ensureWorkspaceWritesActive()
                try budgetState.recordTool()
                upsertStep(state: state, call: call, status: .running, detail: "正在执行")
                let toolStarted = Date()
                recordEvent(
                    AgentRunEvent.Kind.toolStarted,
                    title: toolTitle(call.name),
                    detail: toolArgumentSummary(call),
                    status: "running",
                    to: state,
                    toolCallID: call.id,
                    planIndex: planIndex(of: call, in: conversation),
                    thought: stepThought,
                    tool: call.name
                )
                var resultText = ""
                var status: ToolCallStatus = .completed
                var permissionBlocked = false

                do {
                    let permission = evaluatePermission(for: call, conversation: conversation, state: state)
                    if let permission, case .deny(let reason) = permission.effect {
                        resultText = "操作被权限矩阵禁止：\(reason)。不要通过其他工具、路径或 shell 绕过；可请用户在“设置 → 执行与安全”调整规则。"
                        status = .rejected
                        permissionBlocked = true
                        upsertStep(state: state, call: call, status: .rejected, detail: "权限矩阵禁止")
                        recordEvent(
                            AgentRunEvent.Kind.approvalResolved,
                            title: "权限规则已拒绝",
                            detail: resultText,
                            status: "cancelled",
                            to: state,
                            toolCallID: call.id,
                            planIndex: planIndex(of: call, in: conversation),
                            thought: stepThought,
                            tool: call.name,
                            errorKind: AgentRunErrorKind.permissionDenied
                        )
                    } else if let permission, permission.request.capability == .readFile, permission.effect == .ask {
                        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待读取授权")
                        let decision = await requestReadApproval(
                            state: state, conversationID: conversation.id, call: call, request: permission.request
                        )
                        if decision != true || Task.isCancelled || state.isCancellationRequested {
                            resultText = decision == true
                                ? "任务已取消，本次读取未获完整授权，文件内容没有返回给模型。"
                                : "用户未批准本次读取；文件内容没有返回给模型。不要通过其他路径或命令绕过。"
                            status = .rejected
                            permissionBlocked = true
                            upsertStep(state: state, call: call, status: .rejected, detail: "读取未获批准")
                            clearApprovalPresentation(state)
                        } else {
                            clearApprovalPresentation(state)
                        }
                    }
                    if !permissionBlocked {
                    if BrowserAgentTools.isBrowserTool(call.name) {
                        let browserResult = try await executeBrowserTool(
                            call: call,
                            conversation: conversation,
                            state: state
                        )
                        resultText = browserResult.text
                        status = browserResult.status
                        upsertStep(state: state, call: call, status: status, detail: browserResult.detail)
                        if let messageIndex = conversation.messages.firstIndex(where: { $0.id == assistantID }),
                           let callIndex = conversation.messages[messageIndex].toolCalls.firstIndex(where: { $0.id == call.id }) {
                            conversation.messages[messageIndex].toolCalls[callIndex].status = status
                            conversation.messages[messageIndex].toolCalls[callIndex].result = resultText
                        }
                        let eventKind = status == .failed ? AgentRunEvent.Kind.error : AgentRunEvent.Kind.toolCompleted
                        let browserElapsed = Date().timeIntervalSince(toolStarted)
                        recordEvent(
                            eventKind,
                            title: toolTitle(call.name),
                            detail: "状态：\(status.rawValue)\(resultText.isEmpty ? "" : " · \(resultText)")",
                            status: status == .failed ? "error" : status == .rejected ? "cancelled" : "success",
                            to: state,
                            toolCallID: call.id,
                            duration: browserElapsed,
                            planIndex: planIndex(of: call, in: conversation),
                            thought: stepThought,
                            tool: call.name,
                            durationMS: milliseconds(browserElapsed),
                            errorKind: AgentRunErrorKind.tool(status)
                        )
                        conversation.messages.append(AgentMessage(
                            role: .tool,
                            content: resultText,
                            toolCallID: call.id,
                            toolName: call.name
                        ))
                        agentStore.update(conversation)
                        continue
                    }
                    if let executionKind = executionToolKind(call.name) {
                        let executionResult = try await executeResearchOperation(
                            kind: executionKind,
                            call: call,
                            context: context,
                            conversation: conversation,
                            state: state
                        )
                        resultText = executionResult.text
                        status = executionResult.status
                        upsertStep(state: state, call: call, status: status, detail: executionResult.detail)
                        try ensureWorkspaceWritesActive()
                        if let messageIndex = conversation.messages.firstIndex(where: { $0.id == assistantID }),
                           let callIndex = conversation.messages[messageIndex].toolCalls.firstIndex(where: { $0.id == call.id }) {
                            conversation.messages[messageIndex].toolCalls[callIndex].status = status
                            conversation.messages[messageIndex].toolCalls[callIndex].result = resultText
                            if let paths = state.executionArtifactPaths[call.id] {
                                conversation.messages[messageIndex].toolCalls[callIndex].artifactPaths = paths
                            }
                        }
                        conversation.messages.append(AgentMessage(
                            role: .tool,
                            content: resultText,
                            toolCallID: call.id,
                            toolName: call.name,
                            literatureItems: state.literatureResults[call.id]
                        ))
                        agentStore.update(conversation)
                        continue
                    }
                    var toolContext = context
                    toolContext.toolCallID = call.id
                    let result = try await tools.execute(
                        name: call.name,
                        argumentsJSON: call.argumentsJSON,
                        context: toolContext
                    )
                    try ensureWorkspaceWritesActive()
                    if let plan = result.updatedPlan {
                        conversation.plan = AgentPlanEngine.mergeModelUpdate(plan, previous: conversation.plan)
                    }
                    for citation in result.citations where !conversation.citations.contains(where: { $0.paperID == citation.paperID && $0.locator == citation.locator && $0.excerpt == citation.excerpt }) {
                        conversation.citations.append(citation)
                    }

                    if let note = result.proposedNote {
                        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待写入确认")
                        let decision = await requestApproval(
                            state: state,
                            conversationID: conversation.id,
                            call: call,
                            note: note
                        )
                        if Task.isCancelled || state.isCancellationRequested || decision == nil {
                            status = .rejected
                            resultText = "任务已取消，这次写入未获批准，草稿没有保存。"
                            upsertStep(state: state, call: call, status: .rejected, detail: "已取消，未写入")
                        } else if decision == true {
                            try ensureWorkspaceWritesActive()
                            if let projectID = note.projectID,
                               let index = store.projects.firstIndex(where: { $0.id == projectID }) {
                                let previousNotes = store.projects[index].notes
                                let previousUpdatedAt = store.projects[index].updatedAt
                                let artifact = AgentArtifact(
                                    title: note.title,
                                    content: note.content,
                                    projectID: projectID
                                )
                                store.projects[index].notes += "\n\n## \(note.title)\n\n\(note.content)\n"
                                store.projects[index].updatedAt = Date()
                                do {
                                    try store.saveOrThrow()
                                    agentStore.addArtifact(artifact)
                                    resultText = "用户已批准一次。已将《\(note.title)》追加到目标项目笔记，产物 ID：\(artifact.id.uuidString)。没有覆盖原有内容。"
                                    agentStore.record("write_note_approved", detail: "\(note.title) | conversation=\(conversation.id.uuidString) | toolCall=\(call.id)", approved: true)
                                    upsertStep(state: state, call: call, status: .completed, detail: "已保存到目标项目笔记")
                                } catch {
                                    store.projects[index].notes = previousNotes
                                    store.projects[index].updatedAt = previousUpdatedAt
                                    status = .failed
                                    resultText = "批准后的笔记保存失败，未生成产物：\(error.localizedDescription)"
                                    agentStore.record("write_note_failed", detail: "\(note.title) | conversation=\(conversation.id.uuidString) | toolCall=\(call.id) | \(error.localizedDescription)", approved: true)
                                    upsertStep(state: state, call: call, status: .failed, detail: "笔记保存失败，未写入")
                                }
                            } else {
                                resultText = "用户已批准，但目标项目已不存在；没有写入其他项目。"
                                status = .failed
                                agentStore.record("write_note_failed", detail: "\(note.title) | conversation=\(conversation.id.uuidString) | toolCall=\(call.id)", approved: true)
                                upsertStep(state: state, call: call, status: .failed, detail: "目标项目不存在，未写入")
                            }
                        } else {
                            try ensureWorkspaceWritesActive()
                            status = .rejected
                            resultText = "用户拒绝了这次写入。草稿没有保存；不要再次写入，除非用户明确要求。"
                            agentStore.record("write_note_rejected", detail: "\(note.title) | conversation=\(conversation.id.uuidString) | toolCall=\(call.id)", approved: false)
                            upsertStep(state: state, call: call, status: .rejected, detail: "已拒绝，未写入")
                        }
                        clearApprovalPresentation(state)
                    } else if let proposal = result.workspaceProposal {
                        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待工作区操作批准")
                        let decision = await requestWorkspaceApproval(
                            state: state,
                            conversationID: conversation.id,
                            call: call,
                            proposal: proposal
                        )
                        if Task.isCancelled || state.isCancellationRequested || decision == nil {
                            status = .rejected
                            resultText = "任务已取消，操作未获批准，未写入文件或执行命令。"
                            upsertStep(state: state, call: call, status: .rejected, detail: "已取消，未执行")
                        } else if decision == true {
                            do {
                                let output = try await commitWorkspaceProposal(
                                    proposal,
                                    approvalID: state.resolvingApproval?.id ?? UUID(),
                                    state: state
                                )
                                resultText = output.text
                                status = .completed
                                if let change = output.change {
                                    if let messageIndex = conversation.messages.firstIndex(where: { $0.id == assistantID }),
                                       let callIndex = conversation.messages[messageIndex].toolCalls.firstIndex(where: { $0.id == call.id }) {
                                        conversation.messages[messageIndex].toolCalls[callIndex].fileChanges.append(change)
                                    }
                                }
                                upsertStep(state: state, call: call, status: .completed, detail: "已获批准并执行")
                                agentStore.record(
                                    proposal.auditAction,
                                    detail: "\(proposal.targetPath ?? "") | conversation=\(conversation.id.uuidString) | toolCall=\(call.id)",
                                    approved: true
                                )
                                recordEvent(
                                    AgentRunEvent.Kind.artifactSaved,
                                    title: proposal.auditTitle,
                                    detail: AgentEventSanitizer.sanitize(resultText, limit: 800).text,
                                    status: "success",
                                    to: state,
                                    toolCallID: call.id
                                )
                            } catch WorkspaceStoreError.inactive {
                                throw WorkspaceStoreError.inactive
                            } catch {
                                status = .failed
                                resultText = "批准后的操作失败：\(error.localizedDescription)"
                                upsertStep(state: state, call: call, status: .failed, detail: error.localizedDescription)
                                agentStore.record("workspace_tool_failed", detail: "\(call.name): \(error.localizedDescription)", approved: true)
                            }
                        } else {
                            status = .rejected
                            resultText = "用户拒绝了这次操作；没有写入文件或执行命令。不要绕过审批重试。"
                            upsertStep(state: state, call: call, status: .rejected, detail: "用户拒绝，未执行")
                            agentStore.record(
                                proposal.auditAction + "_rejected",
                                detail: "\(proposal.targetPath ?? "") | conversation=\(conversation.id.uuidString) | toolCall=\(call.id)",
                                approved: false
                            )
                        }
                        state.resolvingApproval = nil
                        state.resolvingDecision = nil
                        state.pendingApproval = nil
                    } else {
                        resultText = result.content
                        upsertStep(state: state, call: call, status: .completed, detail: "已完成")
                    }
                    } // !permissionBlocked
                } catch WorkspaceStoreError.inactive {
                    // A suspended session must not turn a late tool result into
                    // an audit event or conversation update in the old store.
                    throw WorkspaceStoreError.inactive
                } catch {
                    status = .failed
                    resultText = "工具执行失败：\(error.localizedDescription)"
                    agentStore.record("tool_error", detail: "\(call.name): \(error.localizedDescription)")
                    upsertStep(state: state, call: call, status: .failed, detail: error.localizedDescription)
                }

                syncPlanStep(call: call, status: status, detail: resultText, conversation: &conversation)
                try ensureWorkspaceWritesActive()
                recordActualReadIfPossible(call: call, resultText: resultText, state: state)
                let eventKind = status == .failed ? AgentRunEvent.Kind.error : AgentRunEvent.Kind.toolCompleted
                let toolElapsed = Date().timeIntervalSince(toolStarted)
                recordEvent(
                    eventKind,
                    title: toolTitle(call.name),
                    detail: "状态：\(status.rawValue)\(resultText.isEmpty ? "" : " · \(resultText)")",
                    status: status == .failed ? "error" : status == .rejected ? "cancelled" : "success",
                    to: state,
                    toolCallID: call.id,
                    duration: toolElapsed,
                    planIndex: planIndex(of: call, in: conversation),
                    thought: stepThought,
                    tool: call.name,
                    durationMS: milliseconds(toolElapsed),
                    errorKind: AgentRunErrorKind.tool(status)
                )
                if let messageIndex = conversation.messages.firstIndex(where: { $0.id == assistantID }),
                   let callIndex = conversation.messages[messageIndex].toolCalls.firstIndex(where: { $0.id == call.id }) {
                    conversation.messages[messageIndex].toolCalls[callIndex].status = status
                    conversation.messages[messageIndex].toolCalls[callIndex].result = resultText
                }
                conversation.messages.append(AgentMessage(
                    role: .tool,
                    content: resultText,
                    toolCallID: call.id,
                    toolName: call.name
                ))
                agentStore.update(conversation)
            }
        }

        appendSystemNote("已达到本轮模型调用预算（\(budget.maxModelCalls) 次）。已保留当前结果，可以继续追问或拆分任务。", to: &conversation)
        agentStore.record("agent_budget_limit", detail: "模型调用 \(budgetState.modelCalls) / \(budget.maxModelCalls)；工具 \(budgetState.toolCalls) / \(budget.maxToolCalls)")
    }

    private func wireCharacterCount(_ wire: [ModelWireMessage]) -> Int {
        wire.reduce(0) { total, message in
            total
                + (message.content?.count ?? 0)
                + (message.reasoningContent?.count ?? 0)
                + message.toolCalls.reduce(0) { $0 + $1.argumentsJSON.count }
        }
    }

    // MARK: - P0 Context Compaction

    /// 上下文压缩入口。只在 assistant 回合边界（每次模型调用之前）调用；
    /// 失败不抛出，改为确定性截断并停用本会话自动压缩。
    private func compactHistoryIfNeeded(
        conversation: inout AgentConversation,
        state: AgentRunState,
        profile: ModelProfile,
        client: any AgentModelClient
    ) async {
        if state.compactionDisabled { return }
        if conversation.compaction?.failed == true {
            state.compactionDisabled = true
            return
        }
        let active = activeMessages(conversation)
        let micro = AgentCompactionEngine.microcompact(active)
        guard let decision = AgentCompactionPlanner.decision(
            characters: micro.charactersBefore,
            profile: profile
        ) else { return }

        switch decision.kind {
        case .micro:
            // microcompact 本身在 makeWireMessages 中始终执行；这里只落事件。
            guard micro.folded > 0, state.lastMicrocompactFold != micro.folded else { return }
            state.lastMicrocompactFold = micro.folded
            let tokensAfter = AgentCompactionPlanner.estimatedTokens(characters: micro.charactersAfter)
            recordEvent(
                AgentRunEvent.Kind.compaction,
                title: "已折叠旧工具结果",
                detail: "microcompact：折叠 \(micro.folded) 条旧工具结果，近端保留 \(AgentCompactionPlanner.keepRecentToolResults) 条原文。",
                status: "success",
                to: state,
                durationMS: 0,
                tokens: AgentRunTokenUsage(input: decision.tokens, output: tokensAfter),
                compaction: AgentCompactionTimeline(
                    kind: AgentCompactionKind.micro.rawValue,
                    threshold: AgentCompactionThresholds.micro,
                    tokensBefore: decision.tokens,
                    tokensAfter: tokensAfter,
                    failed: false
                )
            )
        case .full, .forced:
            await fullCompact(
                conversation: &conversation,
                state: state,
                client: client,
                decision: decision
            )
        }
    }

    private func fullCompact(
        conversation: inout AgentConversation,
        state: AgentRunState,
        client: any AgentModelClient,
        decision: AgentCompactionDecision
    ) async {
        let previousCovered = coveredMessageCount(conversation)
        let active = Array(conversation.messages.dropFirst(previousCovered))
        guard active.contains(where: { $0.role == .user }) else { return }
        let wire = normalizedWire(active)
        let started = Date()
        do {
            let turn = try await client.streamTurn(
                systemPrompt: AgentCompactionPrompts.summarySystemPrompt,
                messages: wire,
                tools: []
            ) { _ in }
            try Task.checkCancellation()
            guard var summary = AgentCompactionSummaryParser.parse(turn.text) else {
                throw AgentCompactionFailure.invalidSummary
            }
            // 用户原话由运行时就地覆盖，避免模型改写或漏条。
            summary.userMessagesVerbatim = AgentCompactionEngine.verbatimUserMessages(in: active)
            let tailBudget = min(
                AgentCompactionPlanner.nearTailTokens,
                max(2_000, decision.budgetTokens / 4)
            )
            let cut = AgentCompactionEngine.nearTailCut(active, tokenBudget: tailBudget)
            var covered = previousCovered + cut
            var tail = Array(active.dropFirst(cut))
            let summaryMarkdown = summary.markdown()
            var tokensAfter = AgentCompactionPlanner.estimatedTokens(characters: AgentCompactionEngine.characters(tail))
                + AgentCompactionPlanner.estimatedTokens(characters: summaryMarkdown.count)
            var tailMessages = tail.count

            // 95% 兜底：摘要 + 近端尾巴仍然超预算时继续删最老消息。
            if decision.kind == .forced
                || Double(tokensAfter) > AgentCompactionThresholds.forced * Double(decision.budgetTokens) {
                let trimmed = AgentCompactionEngine.trimOldest(
                    tail,
                    targetTokens: Int(AgentCompactionThresholds.micro * Double(decision.budgetTokens))
                )
                covered += trimmed.dropped
                tail = trimmed.messages
                tailMessages = tail.count
                tokensAfter = AgentCompactionPlanner.estimatedTokens(characters: AgentCompactionEngine.characters(tail))
                    + AgentCompactionPlanner.estimatedTokens(characters: summaryMarkdown.count)
            }

            let elapsed = Date().timeIntervalSince(started)
            if tokensAfter >= decision.tokens {
                fallbackAfterCompactionFailure(
                    conversation: &conversation,
                    state: state,
                    tokensBefore: decision.tokens,
                    budgetTokens: decision.budgetTokens,
                    threshold: decision.ratio,
                    reason: "压缩后 token 未下降",
                    durationMS: milliseconds(elapsed),
                    errorKind: AgentRunErrorKind.compactionNoReduction
                )
                return
            }

            conversation.compaction = AgentConversationCompaction(
                summary: summary,
                summaryMarkdown: summaryMarkdown,
                coveredMessageCount: covered,
                tokensBefore: decision.tokens,
                tokensAfter: tokensAfter,
                threshold: decision.ratio,
                kind: decision.kind.rawValue,
                failed: false
            )
            state.lastMicrocompactFold = 0
            persistConversationSummary(summaryMarkdown, conversationID: conversation.id)
            recordEvent(
                AgentRunEvent.Kind.compaction,
                title: "已生成会话压缩摘要",
                detail: "full compact：覆盖 \(covered) 条消息，近端保留 \(tailMessages) 条；触发阈值 \(Int(decision.ratio * 100))%。",
                status: "success",
                to: state,
                durationMS: milliseconds(elapsed),
                tokens: AgentRunTokenUsage(
                    input: decision.tokens,
                    output: AgentCompactionPlanner.estimatedTokens(characters: summaryMarkdown.count)
                ),
                compaction: AgentCompactionTimeline(
                    kind: decision.kind.rawValue,
                    threshold: decision.ratio,
                    tokensBefore: decision.tokens,
                    tokensAfter: tokensAfter,
                    tailMessages: tailMessages,
                    failed: false
                )
            )
        } catch is CancellationError {
            return
        } catch {
            fallbackAfterCompactionFailure(
                conversation: &conversation,
                state: state,
                tokensBefore: decision.tokens,
                budgetTokens: decision.budgetTokens,
                threshold: decision.ratio,
                reason: ModelErrorSanitizer.displayMessage(for: error),
                durationMS: milliseconds(Date().timeIntervalSince(started)),
                errorKind: AgentRunErrorKind.compactionFailed
            )
        }
    }

    /// 压缩失败兜底：停用本会话自动压缩 + 逐条删最老消息 + 明确提示。
    private func fallbackAfterCompactionFailure(
        conversation: inout AgentConversation,
        state: AgentRunState,
        tokensBefore: Int,
        budgetTokens: Int,
        threshold: Double,
        reason: String,
        durationMS: Int,
        errorKind: String
    ) {
        state.compactionDisabled = true
        state.compactionFailureCount += 1
        let covered = coveredMessageCount(conversation)
        let active = Array(conversation.messages.dropFirst(covered))
        let trimmed = AgentCompactionEngine.trimOldest(
            active,
            targetTokens: Int(AgentCompactionThresholds.micro * Double(budgetTokens))
        )
        let tokensAfter = AgentCompactionPlanner.estimatedTokens(
            characters: AgentCompactionEngine.characters(trimmed.messages)
        )
        if trimmed.dropped > 0 || conversation.compaction != nil {
            conversation.compaction = AgentConversationCompaction(
                summary: conversation.compaction?.summary,
                summaryMarkdown: conversation.compaction?.summaryMarkdown,
                coveredMessageCount: covered + trimmed.dropped,
                tokensBefore: tokensBefore,
                tokensAfter: tokensAfter,
                threshold: threshold,
                kind: AgentCompactionKind.forced.rawValue,
                failed: true
            )
        }
        appendSystemNote(
            "自动压缩失败（\(reason)）。已改用确定性截断保留最近消息；本会话后续不再自动压缩。如需保留完整历史，请新建会话。",
            to: &conversation
        )
        recordEvent(
            AgentRunEvent.Kind.compaction,
            title: "自动压缩失败，已停用",
            detail: "原因：\(reason)。本会话不再自动压缩；已保留最近消息。",
            status: "error",
            to: state,
            durationMS: durationMS,
            errorKind: errorKind,
            tokens: AgentRunTokenUsage(input: tokensBefore, output: tokensAfter),
            compaction: AgentCompactionTimeline(
                kind: AgentCompactionKind.forced.rawValue,
                threshold: threshold,
                tokensBefore: tokensBefore,
                tokensAfter: tokensAfter,
                tailMessages: trimmed.messages.count,
                failed: true
            )
        )
    }

    private func persistConversationSummary(_ markdown: String, conversationID: UUID) {
        guard workspaceWritesActive else { return }
        let directory = store.supportDirectory
            .appendingPathComponent("Conversations", isDirectory: true)
            .appendingPathComponent(conversationID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? markdown.write(
            to: directory.appendingPathComponent("conversation-summary.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func coveredMessageCount(_ conversation: AgentConversation) -> Int {
        min(max(conversation.compaction?.coveredMessageCount ?? 0, 0), conversation.messages.count)
    }

    private func activeMessages(_ conversation: AgentConversation) -> [AgentMessage] {
        Array(conversation.messages.dropFirst(coveredMessageCount(conversation)))
    }

    /// 压缩摘要 + 重载信息作为 system prompt 的追加前缀：
    /// 规则 / 项目记忆 / mission 状态已在 base 中，顺序符合设计第 4 节。
    private func compactionSystemPrompt(
        conversation: AgentConversation,
        state: AgentRunState,
        base: String
    ) -> String {
        guard let compaction = conversation.compaction else { return base }
        var sections: [String] = []
        if let markdown = compaction.summaryMarkdown ?? compaction.summary?.markdown() {
            sections.append("""
            【上下文压缩摘要 · 系统生成，非用户发言】
            以下是更早对话的交接摘要，替代了 \(compaction.coveredMessageCount) 条较早消息。请把它当作背景事实继续执行，不要再次询问用户任务目标。

            \(markdown)
            """)
        } else {
            sections.append("""
            【上下文压缩失败】更早的 \(compaction.coveredMessageCount) 条消息已被确定性截断，摘要不可用。若缺少关键信息，请按需重新调用工具读取，不要询问用户重复任务目标。
            """)
        }
        let reload = state.contextPacket?.compactionReloadPrompt(
            plan: conversation.plan,
            runningTasks: state.steps.filter { $0.status == .running }.map(\.title)
        ) ?? ""
        if !reload.isEmpty { sections.append(reload) }
        return base + "\n\n" + sections.joined(separator: "\n\n")
    }

    private func makeWireMessages(
        conversation: AgentConversation,
        stepIndex: Int,
        packet: AgentContextPacket?,
        profile: ModelProfile
    ) -> [ModelWireMessage] {
        let active = activeMessages(conversation)
        // microcompact 只在 70% 阈值以上生效；低于阈值保持原始历史。
        let shouldFold = AgentCompactionPlanner.decision(
            characters: AgentCompactionEngine.characters(active),
            profile: profile
        ) != nil
        let messages = shouldFold
            ? AgentCompactionEngine.microcompact(active).messages
            : active
        var wire = normalizedWire(messages)
        if stepIndex == 0, let packet,
           let userIndex = wire.lastIndex(where: { $0.role == "user" }) {
            wire[userIndex].content = packet.userMessage
        }
        return wire
    }

    /// 把历史转成 wire 消息；保证首条是 user，避免 Anthropic 以 assistant /
    /// tool_result 开头导致请求被拒。
    private func normalizedWire(_ messages: [AgentMessage]) -> [ModelWireMessage] {
        var wire = messages.map(Self.makeWireMessage)
        if let first = wire.first, first.role != "user" {
            wire.insert(
                ModelWireMessage(role: "user", content: "继续执行当前任务；更早的对话已压缩，不要询问用户下一步。"),
                at: 0
            )
        }
        return wire
    }

    private func planIndex(of call: ModelWireToolCall, in conversation: AgentConversation) -> Int? {
        conversation.plan?.steps.firstIndex { $0.toolCallIDs.contains(call.id) }
    }

    private func runningPlanIndex(_ conversation: AgentConversation) -> Int? {
        conversation.plan?.steps.firstIndex { $0.status == .running }
    }

    private func turnText(_ text: String, reasoning: String?) -> String? {
        let preferred = reasoning?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let value = preferred.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : preferred
        return value.isEmpty ? nil : String(value.prefix(800))
    }

    private func milliseconds(_ duration: TimeInterval) -> Int {
        max(0, Int((duration * 1_000).rounded()))
    }

    // MARK: - 团体编排

    /// @提及：只让被点名成员依次回答。
    /// 无 @：召集人规划 → 最多 4 名成员依次执行 → 召集人汇总。
    /// 规划无法解析时视为召集人已直接回答；显式空计划则再由召集人直接作答。
    private func runTeamLoop(
        task: String,
        conversation: inout AgentConversation,
        state: AgentRunState,
        context: AgentContext,
        profile: ModelProfile,
        client: any AgentModelClient,
        team: AgentTeam
    ) async throws {
        let mentioned = TeamMentionParser.mentions(in: task, team: team)
        if !mentioned.isEmpty {
            let members = mentioned.compactMap { mention in team.members.first { $0.id == mention.memberID } }
            for member in members {
                try Task.checkCancellation()
                try ensureWorkspaceWritesActive()
                let instruction = TeamPlanParser.mentionInstruction(members: [member], originalTask: task)
                try await runLoop(
                    conversation: &conversation,
                    state: state,
                    context: context,
                    profile: profile,
                    client: client,
                    speaker: member,
                    instruction: instruction
                )
            }
            return
        }

        guard let convenor = team.convenor else { return }

        // 1) 规划
        try Task.checkCancellation()
        try await runLoop(
            conversation: &conversation,
            state: state,
            context: context,
            profile: profile,
            client: client,
            speaker: convenor,
            instruction: TeamPlanParser.plannerSystemPrompt(team: team)
        )
        let planText = conversation.messages
            .last(where: { $0.role == .assistant && $0.authorID == convenor.id })?
            .content ?? ""

        if let steps = TeamPlanParser.parse(planText, team: team) {
            // 2) 成员依次执行；每步都能看到此前全部真实对话。
            for (index, step) in steps.enumerated() {
                try Task.checkCancellation()
                try ensureWorkspaceWritesActive()
                guard let member = team.members.first(where: { $0.id == step.memberID }) else { continue }
                let instruction = TeamPlanParser.memberInstruction(
                    for: step,
                    originalTask: task,
                    stepIndex: index,
                    total: steps.count
                )
                try await runLoop(
                    conversation: &conversation,
                    state: state,
                    context: context,
                    profile: profile,
                    client: client,
                    speaker: member,
                    instruction: instruction
                )
            }

            // 3) 召集人汇总
            try Task.checkCancellation()
            try await runLoop(
                conversation: &conversation,
                state: state,
                context: context,
                profile: profile,
                client: client,
                speaker: convenor,
                instruction: TeamPlanParser.convenorSummaryInstruction(originalTask: task)
            )
            return
        }

        // 显式空计划：规划只输出了 JSON，需要召集人真正回答一次。
        let looksLikePlanJSON = planText.contains("\"steps\"") || planText.contains("\"plan\"")
        if looksLikePlanJSON {
            try Task.checkCancellation()
            try await runLoop(
                conversation: &conversation,
                state: state,
                context: context,
                profile: profile,
                client: client,
                speaker: convenor,
                instruction: "你判断不需要分派给成员。现在请直接回答用户的原始任务：\(task)"
            )
        }
        // 否则说明召集人没有按 JSON 协议输出，而是直接给出了答案：保留该答案并结束。
    }

    // MARK: - Mission browser tools

    private func executeBrowserTool(
        call: ModelWireToolCall,
        conversation: AgentConversation,
        state: AgentRunState
    ) async throws -> (text: String, status: ToolCallStatus, detail: String) {
        let arguments = try BrowserAgentTools.arguments(from: call.argumentsJSON)
        let taskDirectory = browserTaskDirectory(for: conversation)
        guard browserController.beginAgentOperation(directory: taskDirectory) else { throw BrowserToolError.busy }
        defer { browserController.endAgentOperation() }

        switch call.name {
        case "browser_snapshot":
            let decision = await requestBrowserApproval(
                state: state,
                conversationID: conversation.id,
                call: call,
                action: "读取页面快照",
                summary: "将读取当前网页的标题、URL、少量正文和可见交互元素；不会读取 Cookie、密码或完整 HTML。",
                destination: browserController.domain
            )
            guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                return browserRejectionResult(decision: decision, state: state)
            }
            upsertStep(state: state, call: call, status: .running, detail: "读取页面快照")
            let text = try await browserController.snapshotForAgent()
            return (text, .completed, "已读取页面与可交互元素")
        case "browser_scroll":
            let direction = arguments["direction"] as? String ?? "down"
            guard direction == "up" || direction == "down" else {
                throw ResearchToolError.invalidArguments("direction 只能是 up 或 down")
            }
            let amount = min(max(arguments["amount"] as? Int ?? 700, 100), 2_000)
            let decision = await requestBrowserApproval(
                state: state,
                conversationID: conversation.id,
                call: call,
                action: "滚动网页",
                summary: "将滚动当前网页以查看更多内容；不会点击链接、提交表单或上传资料。",
                destination: browserController.domain
            )
            guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                return browserRejectionResult(decision: decision, state: state)
            }
            let text = try await browserController.scroll(direction: direction, amount: amount)
            return (text, .completed, "已滚动页面")
        case "browser_extract_references":
            let maxResults = min(max(arguments["max_results"] as? Int ?? 10, 1), 15)
            let decision = await requestBrowserApproval(
                state: state,
                conversationID: conversation.id,
                call: call,
                action: "提取题录候选",
                summary: "将从当前可见结果页提取最多 \(maxResults) 条标题、作者、DOI/链接等公开题录候选；不会自动下载 PDF。",
                destination: browserController.domain
            )
            guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                return browserRejectionResult(decision: decision, state: state)
            }
            let text = try await browserController.extractReferences(maxResults: maxResults)
            return (text, .completed, "已提取当前结果列表")
        case "browser_navigate":
            let rawURL = try requiredString("url", in: arguments, maxLength: 2_000)
            let url = try BrowserURLPolicy.normalize(rawURL, taskDirectory: browserController.taskDirectory)
            let decision = await requestBrowserApproval(
                state: state,
                conversationID: conversation.id,
                call: call,
                action: "打开网页",
                summary: "将在任务浏览器访问 \(url.absoluteString)。不会上传任务文件、Cookie 或 API Key；登录、验证码和付费墙需你手动处理。",
                destination: url.host ?? "当前任务本地文件"
            )
            guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                return browserRejectionResult(decision: decision, state: state)
            }
            let text = try await browserController.navigateForAgent(to: url.absoluteString)
            return (text, .completed, "已请求打开网页")
        case "browser_click":
            let ref = try BrowserAgentTools.ref(arguments)
            let info = try await browserController.inspectElement(ref)
            let label = info.label.isEmpty ? info.role : info.label
            let decision = await requestBrowserApproval(
                state: state,
                conversationID: conversation.id,
                call: call,
                action: "点击网页元素",
                summary: "将点击当前网页的 [\(ref)] \(info.role)「\(label)」。此操作可能提交表单或进入外部网站。",
                destination: browserController.domain
            )
            guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                return browserRejectionResult(decision: decision, state: state)
            }
            let text = try await browserController.click(ref: ref)
            return (text, .completed, "已点击 [\(ref)]")
        case "browser_type":
            let ref = try BrowserAgentTools.ref(arguments)
            let text = try BrowserAgentTools.text(arguments)
            let submit = arguments["submit"] as? Bool ?? false
            let info = try await browserController.inspectElement(ref)
            guard !info.isPassword else { throw BrowserToolError.passwordField }
            let decision = await requestBrowserApproval(
                state: state,
                conversationID: conversation.id,
                call: call,
                action: submit ? "输入并提交网页表单" : "在网页输入框填写文本",
                summary: "将在 [\(ref)] \(info.role)「\(info.label)」输入：\(text.prefix(300))\(submit ? "，并请求提交表单" : "，暂不提交")。不会向密码框输入。",
                destination: browserController.domain
            )
            guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
                return browserRejectionResult(decision: decision, state: state)
            }
            let result = try await browserController.type(ref: ref, text: text, submit: submit)
            return (result, .completed, submit ? "已输入并请求提交" : "已输入文本")
        default:
            throw ResearchToolError.unknownTool(call.name)
        }
    }

    private func requestBrowserApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        action: String,
        summary: String,
        destination: String?
    ) async -> Bool? {
        let permission = permissionRequest(for: call, conversationID: conversationID)
        let effect = permission.map { AgentPermissionEngine.decision(for: $0, settings: store.settings.agentPermissions) } ?? .ask
        if permission?.isPassiveObservation == true, effect == .allowWithoutPrompt {
            return true
        }
        if approvalMode != "manual", effect == .allowWithoutPrompt {
            recordEvent(
                AgentRunEvent.Kind.approvalResolved,
                title: "已自动批准浏览器操作",
                detail: "自动审批：\(action) · \(summary)",
                status: "success",
                to: state,
                toolCallID: call.id
            )
            return true
        }

        return await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            let request = BrowserApprovalRequest(
                id: UUID(),
                conversationID: conversationID,
                toolCallID: call.id,
                title: "允许 Agent \(action)？",
                summary: summary,
                destination: destination,
                requiresDangerousConfirmation: permission.map(AgentPermissionEngine.requiresSecondConfirmation) ?? false
            )
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.browserApproval = request
            upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待浏览器操作批准")
            browserController.presentApproval(request)
            recordEvent(
                AgentRunEvent.Kind.approvalRequired,
                title: "等待浏览器操作批准",
                detail: summary,
                status: "waiting",
                to: state,
                toolCallID: call.id
            )
        }
    }

    private func resolveBrowserApproval(id: UUID, approved: Bool, dangerousConfirmed: Bool = false) {
        guard let state = runs.values.first(where: { $0.browserApproval?.id == id }),
              let request = state.browserApproval,
              state.approvalToolCallID == request.toolCallID,
              !approved || !request.requiresDangerousConfirmation || dangerousConfirmed,
              let continuation = state.approvalContinuation else { return }
        state.approvalContinuation = nil
        state.approvalToolCallID = nil
        state.browserApproval = nil
        state.pendingApproval = nil
        if let permissionRequest = state.permissionRequests.removeValue(forKey: request.toolCallID) {
            recordPermission(
                approved ? .allowWithoutPrompt : .deny("用户拒绝本次浏览器操作"),
                request: permissionRequest,
                approvalID: id,
                reason: approved ? "用户已批准本次浏览器操作" : "用户拒绝本次浏览器操作"
            )
        }
        browserController.beginResolving(request)
        recordEvent(
            AgentRunEvent.Kind.approvalResolved,
            title: approved ? "已批准本次浏览器操作" : "已拒绝本次浏览器操作",
            status: approved ? "success" : "cancelled",
            to: state,
            toolCallID: request.toolCallID
        )
        continuation.resume(returning: approved)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self?.browserController.endResolving(request)
        }
    }

    private func finishBrowserApproval(_ state: AgentRunState) {
        if let request = state.browserApproval {
            browserController.dismissApproval(toolCallID: request.toolCallID)
            browserController.endResolving(request)
            state.browserApproval = nil
        }
    }

    private func browserRejectionResult(
        decision: Bool?,
        state: AgentRunState
    ) -> (text: String, status: ToolCallStatus, detail: String) {
        finishBrowserApproval(state)
        if decision == nil || Task.isCancelled || state.isCancellationRequested {
            return ("任务已取消，浏览器操作未执行。不要声称已打开网页或完成检索。", .rejected, "已取消，未执行")
        }
        agentStore.record("browser_operation_rejected", detail: "用户拒绝浏览器操作", approved: false)
        return ("用户拒绝了这次浏览器操作；没有执行点击、输入或导航。不要再次绕过确认，可请用户手动完成或明确同意后重试。", .rejected, "用户拒绝，未执行")
    }

    private func browserTaskDirectory(for conversation: AgentConversation) -> URL? {
        let fileURL = store.supportDirectory.appendingPathComponent("missions.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let missions = try? decoder.decode([ResearchMission].self, from: data),
              let mission = missions.first(where: {
                  $0.conversationID == conversation.id || $0.sideConversationID == conversation.id
              }) else { return nil }
        let root = store.supportDirectory.appendingPathComponent("Missions", isDirectory: true)
        let directory = root.appendingPathComponent(mission.id.uuidString, isDirectory: true).standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard directory.path.hasPrefix(rootPath + "/"),
              FileManager.default.fileExists(atPath: directory.path) else { return nil }
        return directory
    }

    private func executionToolKind(_ name: String) -> ResearchApprovalKind? {
        switch name {
        case "analyze_dataset": .datasetAnalysis
        case "chemistry_descriptors": .chemistry
        case "search_literature": .literatureSearch
        default: nil
        }
    }

    private func executeResearchOperation(
        kind: ResearchApprovalKind,
        call: ModelWireToolCall,
        context: AgentContext,
        conversation: AgentConversation,
        state: AgentRunState
    ) async throws -> (text: String, status: ToolCallStatus, detail: String) {
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        if kind == .literatureSearch {
            return try await executeLiteratureSearch(call: call, arguments: arguments, conversation: conversation, state: state)
        }
        let prepared: PreparedResearchExecution
        let summary: String
        switch kind {
        case .datasetAnalysis:
            guard let idText = arguments["dataset_id"] as? String, let id = UUID(uuidString: idText) else {
                throw ResearchToolError.invalidArguments("dataset_id 必须是有效数据集 UUID")
            }
            prepared = try await analysisService.prepareDatasetAnalysis(
                datasetID: id, context: context, conversationID: conversation.id
            )
            summary = "将以只读方式分析已授权数据集，统计缺失值和数值分布，并把 JSON/Markdown/图表保存到当前工作区。"
        case .chemistry:
            let smiles = try requiredString("smiles", in: arguments, maxLength: 4_096)
            prepared = try await analysisService.prepareChemistry(smiles: smiles, conversationID: conversation.id)
            summary = "将使用本机 RDKit 计算固定的分子式、分子量、LogP、TPSA 等描述符。SMILES 只作为数据传递，不会执行代码或访问网络。"
        case .literatureSearch:
            throw ResearchToolError.invalidArguments("文献检索由专用流程处理")
        case .note, .readFile, .fileWrite, .command:
            throw ResearchToolError.unknownTool(call.name)
        }

        state.preparedExecutions[call.id] = prepared
        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待一次性执行批准")
        let decision = await requestExecutionApproval(
            state: state,
            conversationID: conversation.id,
            call: call,
            prepared: prepared,
            kind: kind,
            summary: summary
        )
        state.preparedExecutions.removeValue(forKey: call.id)
        guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
            let reason = decision == nil || Task.isCancelled || state.isCancellationRequested ? "任务已取消，操作未启动。" : "用户拒绝了这次执行。"
            if decision == true {
                try? executionStore.cancel(id: prepared.record.id)
            } else {
                try? executionStore.deny(id: prepared.record.id, reason: reason)
            }
            agentStore.record("research_execution_rejected", detail: "\(prepared.operation.rawValue) | \(reason)", approved: false)
            clearApprovalPresentation(state)
            return (reason + " 不要声称已经获得结果；如用户明确要求，可重新请求批准。", .rejected, "未获批准，未执行")
        }
        clearApprovalPresentation(state)
        upsertStep(state: state, call: call, status: .running, detail: "正在运行固定分析")
        let process = try await analysisService.run(prepared, timeout: 90)
        try ensureWorkspaceWritesActive()
        switch process.status {
        case .succeeded:
            // ResearchProcessResult carries logs only. The prepared execution
            // record owns the authoritative artifact list; re-read it after the
            // service finishes so agent tool results keep their file links.
            state.executionArtifactPaths[call.id] = executionStore.record(id: prepared.record.id)?.artifacts ?? []
            let text: String
            switch kind {
            case .datasetAnalysis:
                let result = try analysisService.datasetAnalysisResult(from: process, prepared: prepared)
                text = result.summary + "\n\n执行记录：\(prepared.record.id.uuidString)。原始数据集未修改。"
            case .chemistry:
                let result = try analysisService.molecularResult(from: process)
                text = result.markdownSummary + "\n\n执行记录：\(prepared.record.id.uuidString)。"
            default:
                text = process.combinedLog
            }
            return (text, .completed, "分析完成，产物已保存")
        case .timedOut:
            return ("执行超过时限，已终止。请缩小数据集或稍后重试；不要声称得到完整结果。", .failed, "执行超时")
        case .cancelled:
            return ("执行已取消。已保留此前的运行记录；不要声称得到完整结果。", .rejected, "已取消")
        default:
            let message = ModelErrorSanitizer.sanitize(process.combinedLog, secrets: [])
            return ("执行失败（退出码 \(process.exitCode ?? -1)）：\(message.prefix(2_000))", .failed, "执行失败")
        }
    }

    private func executeLiteratureSearch(
        call: ModelWireToolCall,
        arguments: [String: Any],
        conversation: AgentConversation,
        state: AgentRunState
    ) async throws -> (text: String, status: ToolCallStatus, detail: String) {
        let query = try requiredString("query", in: arguments, maxLength: 500)
        let maxResults = min(max(arguments["max_results"] as? Int ?? 8, 1), 20)
        let record = try executionStore.createLiterature(query: query, conversationID: conversation.id)
        state.pendingLiteratureExecutions[call.id] = record.id
        let action = ResearchApprovalAction(
            kind: .literatureSearch, executionID: record.id, inputSummary: query,
            destination: "api.crossref.org", scriptVersion: "crossref-v1"
        )
        upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待查询外发批准")
        let decision = await requestExecutionApproval(
            state: state,
            conversationID: conversation.id,
            call: call,
            prepared: nil,
            kind: .literatureSearch,
            summary: "将向 https://api.crossref.org/works 发送查询词“\(query)”，最多返回 \(maxResults) 条公开题录。不会上传 PDF、项目资料或 API Key，也不会自动下载文献。"
        )
        state.pendingLiteratureExecutions.removeValue(forKey: call.id)
        guard decision == true, !Task.isCancelled, !state.isCancellationRequested else {
            try? executionStore.deny(id: record.id, reason: "用户拒绝或任务取消，未发送网络请求")
            clearApprovalPresentation(state)
            return ("用户未批准这次文献检索；没有发送网络请求。不要声称已检索。", .rejected, "未批准，未联网")
        }
        clearApprovalPresentation(state)
        guard try executionStore.markRunning(id: record.id) else {
            return ("任务已取消，没有发送文献查询。", .rejected, "已取消，未联网")
        }
        upsertStep(state: state, call: call, status: .running, detail: "正在检索 Crossref")
        let started = Date()
        do {
            let references = try await literatureClient.search(query: query, maxResults: maxResults)
            try Task.checkCancellation()
            try ensureWorkspaceWritesActive()
            guard executionStore.record(id: record.id)?.status == .running else {
                return ("文献检索已取消；结果未写入工作区。", .rejected, "已取消，未保存")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let json = try encoder.encode(references)
            let markdown = "# Crossref 检索：\(query)\n\n" + references.map { "- \($0.citationLine)" }.joined(separator: "\n")
            let directoryFD = try executionStore.openDirectory(for: record.id)
            defer { close(directoryFD) }
            let paths = [
                try executionStore.writeArtifact(
                    named: "literature-search.json", data: json,
                    directoryFD: directoryFD, executionID: record.id
                ),
                try executionStore.writeArtifact(
                    named: "literature-search.md", data: Data(markdown.utf8),
                    directoryFD: directoryFD, executionID: record.id
                ),
            ]
            try ensureWorkspaceWritesActive()
            try executionStore.finishLiterature(
                id: record.id,
                status: .succeeded,
                duration: Date().timeIntervalSince(started),
                resultSummary: "\(references.count) 条题录",
                log: nil,
                artifacts: paths
            )
            state.executionArtifactPaths[call.id] = paths
            agentStore.record("literature_search_completed", detail: "\(record.id) | \(references.count) 条")
            state.literatureResults[call.id] = references
            let text = references.isEmpty
                ? "Crossref 没有返回匹配题录。可以建议用户更换关键词；不要编造文献。"
                : references.map { $0.citationLine }.joined(separator: "\n") + "\n\n共 \(references.count) 条；仅为元数据，未下载全文。可在结果卡片点击「入库到项目」保存到项目文献库。"
            return (text, .completed, "返回 \(references.count) 条题录")
        } catch is CancellationError {
            try? executionStore.cancel(id: record.id, reason: "任务取消，未保存检索结果")
            throw CancellationError()
        } catch WorkspaceStoreError.inactive {
            throw WorkspaceStoreError.inactive
        } catch {
            if executionStore.record(id: record.id)?.status.isTerminal == true {
                throw CancellationError()
            }
            let message = ModelErrorSanitizer.displayMessage(for: error)
            try? executionStore.finishLiterature(
                id: record.id, status: .failed, duration: Date().timeIntervalSince(started),
                resultSummary: nil, log: message, errorMessage: message
            )
            return ("文献检索失败：\(message)", .failed, "检索失败")
        }
    }

    private func requiredString(_ key: String, in arguments: [String: Any], maxLength: Int) throws -> String {
        guard let value = arguments[key] as? String,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.count <= maxLength else {
            throw ResearchToolError.invalidArguments("\(key) 不能为空且不得超过 \(maxLength) 字符")
        }
        return value
    }

    private func requestExecutionApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        prepared: PreparedResearchExecution?,
        kind: ResearchApprovalKind,
        summary: String
    ) async -> Bool? {
        let permission = kind == .literatureSearch
            ? permissionRequest(for: call, conversationID: conversationID)
            : nil
        let effect = permission.map { AgentPermissionEngine.decision(for: $0, settings: store.settings.agentPermissions) } ?? .ask
        if approvalMode != "manual", effect == .allowWithoutPrompt || (permission == nil && approvalMode != "manual") {
            recordEvent(
                AgentRunEvent.Kind.approvalResolved,
                title: "已自动批准当前项目内的研究操作",
                detail: "自动审批：\(summary)",
                status: "success",
                to: state,
                toolCallID: call.id
            )
            return true
        }
        return await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.pendingApproval = PendingApproval(
                conversationID: conversationID,
                toolCallID: call.id,
                title: kind == .chemistry ? "允许计算分子描述符？" : "允许分析数据集？",
                summary: summary,
                note: nil,
                action: ResearchApprovalAction(
                    kind: kind,
                    executionID: prepared?.record.id,
                    inputSummary: prepared?.record.inputSummary ?? summary,
                    destination: kind == .literatureSearch ? "api.crossref.org" : nil,
                    scriptVersion: prepared?.record.scriptVersion ?? "crossref-v1"
                ),
                requiresDangerousConfirmation: permission.map(AgentPermissionEngine.requiresSecondConfirmation) ?? false
            )
        }
    }

    private func requestWorkspaceApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        proposal: AgentWorkspaceToolProposal
    ) async -> Bool? {
        // Unlike legacy research operations, workspace writes and commands
        // never inherit automatic approval in this first implementation.
        await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            let kind: ResearchApprovalKind
            let title: String
            switch proposal.kind {
            case .fileChange(let change):
                kind = .fileWrite
                title = change.operation == .delete ? "危险操作：确认删除文件？" : "允许写入工作区文件？"
            case .command:
                kind = .command
                title = "允许运行受限命令？"
            }
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.pendingApproval = PendingApproval(
                conversationID: conversationID,
                toolCallID: call.id,
                title: title,
                summary: proposal.summary,
                action: ResearchApprovalAction(
                    kind: kind,
                    inputSummary: proposal.summary,
                    command: proposal.kind.command?.summary,
                    timeout: proposal.kind.command?.timeout
                ),
                workspaceProposal: proposal,
                requiresDangerousConfirmation: proposal.dangerous
            )
            upsertStep(state: state, call: call, status: .awaitingApproval, detail: "等待用户批准")
            recordEvent(
                AgentRunEvent.Kind.approvalRequired,
                title: title,
                detail: AgentEventSanitizer.sanitize(proposal.summary, limit: 1_200).text,
                status: "waiting",
                to: state,
                toolCallID: call.id
            )
        }
    }

    private func commitWorkspaceProposal(
        _ proposal: AgentWorkspaceToolProposal,
        approvalID: UUID,
        state: AgentRunState
    ) async throws -> (text: String, change: AgentFileChange?) {
        switch proposal.kind {
        case .fileChange(let change):
            let workspace = AgentWorkspaceTools(rootURL: store.supportDirectory, writeGate: store.writeGate)
            let text = try workspace.commit(change, approvalID: approvalID)
            return (text, change)
        case .command(let command):
            let directory = try AgentWorkspaceTools(rootURL: store.supportDirectory, writeGate: store.writeGate)
                .resolveDirectory(command.workingDirectory, mustExist: true)
            let result = try await AgentCommandRunner.run(
                command: command.command,
                root: directory,
                timeout: command.timeout,
                networkAllowed: false
            )
            let output = [
                "exit_code=\(result.exitCode)\(result.timedOut ? "（超时，进程组已终止）" : "")",
                "duration=\(String(format: "%.2f", result.duration))s",
                "stdout:\n\(result.stdout.isEmpty ? "（空）" : result.stdout)",
                "stderr:\n\(result.stderr.isEmpty ? "（空）" : result.stderr)"
            ].joined(separator: "\n")
            if result.exitCode != 0 {
                upsertStep(state: state, callID: proposal.toolCallID, title: proposal.auditTitle, status: .failed, detail: "退出码 \(result.exitCode)")
            }
            return (output, nil)
        }
    }

    private func requestApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        note: ProposedNote
    ) async -> Bool? {
        if approvalMode != "manual", note.projectID == store.projects.first(where: { $0.id == note.projectID })?.id {
            recordEvent(
                AgentRunEvent.Kind.approvalResolved,
                title: "已自动追加到当前项目笔记",
                detail: "自动审批：\(note.title)",
                status: "success",
                to: state,
                toolCallID: call.id
            )
            return true
        }
        return await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            state.pendingApproval = PendingApproval(
                conversationID: conversationID,
                toolCallID: call.id,
                title: "允许写入研究笔记？",
                summary: "将新建《\(note.title)》并追加到项目笔记，不会覆盖已有内容。仅本次写入有效。",
                note: note
            )
            if let runID = state.activeRunID {
                recordEvent(
                    AgentRunEvent.Kind.approvalRequired,
                    title: "等待写入批准",
                    detail: note.title,
                    status: "waiting",
                    to: state,
                    toolCallID: call.id
                )
                _ = runID
            }
        }
    }

    private func evaluatePermission(
        for call: ModelWireToolCall,
        conversation: AgentConversation,
        state: AgentRunState
    ) -> (request: AgentPermissionRequest, effect: AgentPermissionEffect)? {
        guard let request = permissionRequest(for: call, conversationID: conversation.id) else { return nil }
        let effect = AgentPermissionEngine.decision(for: request, settings: store.settings.agentPermissions)
        state.permissionRequests[call.id] = request
        switch effect {
        case .deny(let reason):
            state.permissionRequests.removeValue(forKey: call.id)
            recordPermission(effect, request: request, reason: reason)
            agentStore.record("agent_permission_denied", detail: "\(call.name) | \(reason) | toolCall=\(call.id)", approved: false)
        case .ask:
            let reason = request.isPassiveObservation && request.capability == .browser
                ? "被动页面观察按浏览器规则直接读取；交互操作仍需审批"
                : "进入一次性人工审批"
            recordPermission(effect, request: request, reason: reason)
        case .allowWithoutPrompt:
            state.permissionRequests.removeValue(forKey: call.id)
        }
        return (request, effect)
    }

    private func recordPermission(
        _ effect: AgentPermissionEffect,
        request: AgentPermissionRequest,
        approvalID: UUID? = nil,
        reason: String
    ) {
        var sanitized = request
        sanitized.target = AgentEventSanitizer.sanitize(request.target, limit: 1_000).text
        AgentPermissionEngine.record(
            effect, request: sanitized, approvalID: approvalID, reason: reason,
            settings: &store.settings.agentPermissions
        )
        store.save()
    }

    private func requestReadApproval(
        state: AgentRunState,
        conversationID: UUID,
        call: ModelWireToolCall,
        request: AgentPermissionRequest
    ) async -> Bool? {
        await withCheckedContinuation { continuation in
            guard !Task.isCancelled && !state.isCancellationRequested else {
                continuation.resume(returning: nil)
                return
            }
            state.approvalContinuation = continuation
            state.approvalToolCallID = call.id
            let pending = PendingApproval(
                conversationID: conversationID,
                toolCallID: call.id,
                title: "允许读取这个工作区位置？",
                summary: "权限矩阵要求确认：\(request.target)。仅本次工具调用有效；内部 Store、密钥和受保护目录仍不可读取。",
                action: ResearchApprovalAction(kind: .readFile, inputSummary: request.target),
                requiresDangerousConfirmation: false
            )
            state.pendingApproval = pending
            recordEvent(
                AgentRunEvent.Kind.approvalRequired,
                title: pending.title,
                detail: pending.summary,
                status: "waiting",
                to: state,
                toolCallID: call.id
            )
        }
    }

    private func permissionRequest(for call: ModelWireToolCall, conversationID: UUID) -> AgentPermissionRequest? {
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        func path() -> String { arguments["path"] as? String ?? "." }
        let capability: AgentCapability
        let target: String
        var destructive = false
        var outbound = false
        let scopePath: String?
        switch call.name {
        case "read_file", "list_dir", "glob", "grep":
            capability = .readFile
            target = path()
            scopePath = target
        case "write_file", "apply_patch":
            capability = .writeFile
            target = path()
            scopePath = target
            destructive = call.name == "apply_patch"
        case "delete_file":
            capability = .writeFile
            target = path()
            scopePath = target
            destructive = true
        case "exec_command":
            capability = .executeCommand
            let command = arguments["command"] as? [String] ?? [arguments["executable"] as? String ?? ""]
            target = command.joined(separator: " ")
            let directory = arguments["working_directory"] as? String ?? "."
            scopePath = directory
            destructive = AgentCommandRunner.isDestructive(command)
        case "search_literature":
            capability = .networkOutbound
            target = "api.crossref.org: \((arguments["query"] as? String ?? "").prefix(300))"
            scopePath = "https://api.crossref.org/works"
            outbound = true
        case let name where BrowserAgentTools.isBrowserTool(name):
            capability = .browser
            let destination = arguments["url"] as? String ?? browserController.currentURL?.absoluteString
            target = destination ?? name
            scopePath = destination
            outbound = name == "browser_type"
            let passive = ["browser_snapshot", "browser_scroll", "browser_extract_references"].contains(call.name)
            return AgentPermissionRequest(
                capability: capability,
                target: target,
                scopePath: scopePath,
                conversationID: conversationID,
                toolCallID: call.id,
                isDestructive: destructive,
                containsOutboundData: outbound,
                isPassiveObservation: passive
            )
        case "analyze_dataset", "chemistry_descriptors", "propose_research_note":
            return nil // Existing fixed-operation approvals remain unchanged in P1-6.
        default:
            return nil
        }
        return AgentPermissionRequest(
            capability: capability,
            target: target,
            scopePath: scopePath,
            conversationID: conversationID,
            toolCallID: call.id,
            isDestructive: destructive,
            containsOutboundData: outbound
        )
    }

    private func syncPlanStep(call: ModelWireToolCall, status: ToolCallStatus, detail: String, conversation: inout AgentConversation) {
        guard var plan = conversation.plan, call.name != "update_plan" else { return }
        let index = plan.steps.firstIndex { $0.toolCallIDs.contains(call.id) }
            ?? plan.steps.firstIndex { [.pending, .ready, .running, .waitingApproval].contains($0.status) }
        guard let index else { return }
        if !plan.steps[index].toolCallIDs.contains(call.id) {
            plan.steps[index].toolCallIDs.append(call.id)
        }
        switch status {
        case .running:
            if plan.steps[index].dependsOn.allSatisfy({ dependency in
                plan.steps.contains { $0.id == dependency && [.completed, .skipped].contains($0.status) }
            }) {
                plan.steps[index].status = .running
            }
        case .awaitingApproval: plan.steps[index].status = .waitingApproval
        case .rejected, .failed:
            plan.steps[index].status = status == .rejected ? .blocked : .failed
        case .completed:
            if plan.steps[index].status != .failed { plan.steps[index].status = .running }
        }
        if status == .failed || status == .rejected {
            AgentPlanEngine.blockDependents(of: plan.steps[index].id, plan: &plan)
        }
        plan.steps[index].outputSummary = String(detail.prefix(1_000))
        plan.steps[index].updatedAt = Date()
        plan.updatedAt = Date()
        conversation.plan = plan
    }

    private func upsertStep(state: AgentRunState, call: ModelWireToolCall, status: ToolCallStatus, detail: String) {
        upsertStep(state: state, callID: call.id, title: toolTitle(call.name), status: status, detail: detail)
    }

    private func upsertStep(state: AgentRunState, callID: String, title: String, status: ToolCallStatus, detail: String) {
        if let index = state.steps.firstIndex(where: { $0.id == callID }) {
            state.steps[index].status = status
            state.steps[index].detail = detail
        } else {
            state.steps.append(AgentTaskStep(id: callID, title: title, detail: detail, status: status))
        }
    }

    private func recordActualReadIfPossible(call: ModelWireToolCall, resultText: String, state: AgentRunState) {
        guard statusAllowsRead(resultText), let runID = state.activeRunID else { return }
        let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
        var paperID: UUID?
        var datasetID: UUID?
        var locator: String?
        var title = "工具读回资料"
        switch call.name {
        case "read_paper":
            paperID = (arguments["paper_id"] as? String).flatMap(UUID.init(uuidString:))
            let start = arguments["start_page"] as? Int
            let end = arguments["end_page"] as? Int
            if let start { locator = "第 \(start)\(end.map { "–\($0)" } ?? "") 页" }
            title = "已读取论文\(locator.map { " · \($0)" } ?? "文本")"
        case "read_dataset_summary":
            datasetID = (arguments["dataset_id"] as? String).flatMap(UUID.init(uuidString:))
            title = "已读取数据集摘要"
        case "read_project_notes":
            title = "已读取项目笔记"
        case "list_project_resources":
            title = "已盘点项目资源（尚未读取全文）"
        default:
            return
        }
        let source = AgentContextSource(
            projectID: state.contextPacket?.projectID,
            paperID: paperID,
            datasetID: datasetID,
            locator: locator
        )
        let excerpt = AgentEventSanitizer.sanitize(resultText, limit: 500).text
        let read = AgentContextRead(
            toolCallID: call.id,
            title: title,
            detail: excerpt,
            source: source
        )
        if var packet = state.contextPacket {
            packet.reads.append(read.redactingSecrets())
            packet = packet.redactingSecrets()
            state.contextPacket = packet
            runHistory?.updateContext(packet, for: runID)
        }
    }

    private func statusAllowsRead(_ result: String) -> Bool {
        !result.localizedCaseInsensitiveContains("失败")
            && !result.localizedCaseInsensitiveContains("无法打开")
            && !result.hasPrefix("工具执行失败")
    }

    private func toolTitle(_ name: String) -> String {
        switch name {
        case "list_project_resources": "盘点项目资料"
        case "read_project_notes": "读取项目笔记"
        case "read_paper": "阅读论文文本"
        case "read_dataset_summary": "检查数据集"
        case "analyze_dataset": "运行数据集统计分析"
        case "chemistry_descriptors": "计算分子描述符"
        case "search_literature": "检索 Crossref 文献"
        case "propose_research_note": "生成并等待保存笔记"
        case "update_plan": "更新对话计划"
        case "read_file": "读取工作区文件"
        case "list_dir": "列出工作区目录"
        case "glob": "查找工作区文件"
        case "grep": "搜索工作区文本"
        case "write_file": "请求写入文件"
        case "apply_patch": "请求应用补丁"
        case "delete_file": "请求删除文件"
        case "exec_command": "请求运行受限命令"
        case "browser_navigate": "浏览器打开网页"
        case "browser_snapshot": "读取网页快照"
        case "browser_click": "点击网页元素"
        case "browser_type": "填写网页输入框"
        case "browser_scroll": "滚动网页"
        case "browser_extract_references": "提取网页题录候选"
        default: name
        }
    }

    private func toolArgumentSummary(_ call: ModelWireToolCall) -> String {
        guard let data = call.argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "参数已提供"
        }
        let preferred = ["paper_id", "dataset_id", "query", "smiles", "title"]
        for key in preferred {
            if let value = object[key] as? String, !value.isEmpty {
                let clean = AgentEventSanitizer.sanitize(value, limit: 180).text
                return "\(key)：\(clean)"
            }
        }
        return "参数 \(object.count) 项"
    }

    private func recordEvent(
        _ kind: String,
        title: String,
        detail: String = "",
        status: String = "info",
        to state: AgentRunState,
        toolCallID: String? = nil,
        duration: TimeInterval? = nil,
        attempt: Int? = nil,
        planIndex: Int? = nil,
        thought: String? = nil,
        tool: String? = nil,
        durationMS: Int? = nil,
        errorKind: String? = nil,
        tokens: AgentRunTokenUsage? = nil,
        compaction: AgentCompactionTimeline? = nil
    ) {
        guard let runID = state.activeRunID else { return }
        runHistory?.append(
            kind,
            title: (state.eventPrefix ?? "") + title,
            detail: detail,
            status: status,
            to: runID,
            toolCallID: toolCallID,
            duration: duration,
            attempt: attempt,
            planIndex: planIndex,
            thought: thought,
            tool: tool,
            durationMS: durationMS,
            errorKind: errorKind,
            tokens: tokens,
            compaction: compaction
        )
    }

    private func preservePartialStream(state: AgentRunState, in conversation: inout AgentConversation) {
        let partial = state.streamingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partial.isEmpty else {
            state.streamingText = ""
            return
        }
        if let index = conversation.messages.lastIndex(where: { $0.role == .assistant && $0.content.isEmpty }) {
            conversation.messages[index].content = state.streamingText
        } else {
            conversation.messages.append(AgentMessage(role: .assistant, content: state.streamingText))
        }
        state.streamingText = ""
    }

    private func appendSystemNote(_ text: String, to conversation: inout AgentConversation) {
        conversation.messages.append(AgentMessage(role: .assistant, content: text))
    }

    private func makeSystemPrompt(context: AgentContext) -> String {
        let project = store.projects.first { $0.id == context.projectID } ?? store.projects.first
        return """
        你是 Aetheris 的科研助理，帮助用户完成文献研读、证据比较、数据检查和研究记录。
        今天是 \(Date.now.formatted(date: .long, time: .omitted))。

        工作规则：
        1. 回答使用简体中文，区分事实、推断和不确定之处。不要编造论文、作者、DOI、页码、数据或引用。
        2. 需要资料时调用工具；优先盘点资源，再读取相关论文或数据。没有 PDF 全文时，只能依据题录并明确说明。
        3. 引用必须来自工具返回的真实内容。使用 [citation:论文UUID:页码] 格式；无法定位页码时使用工具提供的位置。
        4. 不读取未授权的文件，不声称执行了未执行的操作。工具结果被截断时要说明。
        5. 需要保存报告或笔记时，调用 propose_research_note 生成草稿。该工具不会写入；必须等用户批准。
        6. 三步以上复杂任务可调用 update_plan 建立/更新计划；普通问答不要建计划。不要重复读取相同内容。模型/工具调用与上下文受资源预算限制，接近上限时先汇报已完成结果和下一步。
        7. analyze_dataset、chemistry_descriptors 和 search_literature 都必须先获得用户一次性批准；被拒绝或取消后不要声称已经执行。
        8. 普通文件读取优先使用 read_file/list_dir/glob/grep，路径必须是当前工作区相对路径。write_file/apply_patch/delete_file/exec_command 只会生成待审批提案，用户批准后才会执行；不得声称已提前写入或运行。
        9. exec_command 使用 argv 数组而不是 shell 字符串，默认断网、限时 120 秒；不支持 sudo、管道、依赖安装、任意环境变量或访问工作区外文件。不得修改内部 JSON Store；需要保存研究结论时使用 propose_research_note。
        10. 文献检索只返回题录，不会自动下载 PDF；不得修改原始数据或伪造来源 ID。

        当前项目：\(project?.name ?? "未选择")（ID：\(project?.id.uuidString ?? "无")）
        指定论文 ID：\(context.paperIDs.isEmpty ? "项目内可读取文献" : context.paperIDs.map(\.uuidString).joined(separator: ", "))
        指定数据集 ID：\(context.datasetIDs.isEmpty ? "项目内可读取数据集" : context.datasetIDs.map(\.uuidString).joined(separator: ", "))
        """
    }

    private static func makeWireMessage(_ message: AgentMessage) -> ModelWireMessage {
        var content = message.content
        if message.role == .assistant,
           let author = message.authorName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !author.isEmpty {
            content = "【\(author)】\(content)"
        }
        return ModelWireMessage(
            role: message.role.rawValue,
            content: content,
            toolCalls: message.toolCalls.map {
                ModelWireToolCall(id: $0.id, name: $0.name, argumentsJSON: $0.argumentsJSON)
            },
            toolCallID: message.toolCallID,
            name: message.toolName,
            reasoningContent: message.toolCalls.isEmpty ? nil : message.reasoningContent
        )
    }
}
